#if LG_HEADLESS_CLI
import Foundation

// MARK: - HeadlessScenario

/// A scenario file (`tests/headless/*.json`): options plus a list of steps, each a command with
/// optional expectations. Validated up front so a typo fails before the first live command runs.
///
/// ```json
/// {"name": "...", "transport": "live", "requires": ["--allow-history"],
///  "steps": [{"cmd": "boot", "args": {"temporary": false}},
///            {"cmd": "send", "args": {"text": "[lg-test] ..."},
///             "expect": {"state.isTemporaryChat": false, "result.turn.markdownChars": {"gte": 1}}}]}
/// ```
nonisolated struct HeadlessScenario {

    struct Step {
        let index: Int
        let cmd: String
        let args: [String: Any]
        let name: String?
        let group: String?
        let expect: [String: Any]?
        let expectError: [String: Any]?
        let requires: [String]
        let delayMs: Int
        let continueOnFail: Bool
        let fullState: Bool

        var label: String {
            "\(index + 1). \(name ?? cmd)"
        }
    }

    struct LoadError: Error {
        let message: String
    }

    let name: String
    let path: String
    /// `live` or `demo` when the scenario only makes sense on one transport.
    let transport: String?
    let requires: [String]
    let steps: [Step]

    var groups: [String] {
        var seen = Set<String>()
        return steps.compactMap { $0.group }.filter { seen.insert($0).inserted }
    }

    static func load(path: String) throws -> HeadlessScenario {
        let data: Data
        do {
            data = try Data(contentsOf: URL(fileURLWithPath: path))
        } catch {
            throw LoadError(message: "Cannot read scenario \(path): \(error.localizedDescription)")
        }
        guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LoadError(message: "Scenario \(path) is not a JSON object.")
        }
        guard let name = object["name"] as? String, !name.isEmpty else {
            throw LoadError(message: "Scenario \(path) needs a non-empty \"name\".")
        }
        let transport = object["transport"] as? String
        if let transport, transport != "live", transport != "demo" {
            throw LoadError(message: "Scenario \(path): \"transport\" must be \"live\" or \"demo\".")
        }
        let requires = try requirements(object["requires"], where: "scenario \(path)")
        guard let rawSteps = object["steps"] as? [[String: Any]], !rawSteps.isEmpty else {
            throw LoadError(message: "Scenario \(path) needs a non-empty \"steps\" array of objects.")
        }
        var steps: [Step] = []
        for (index, raw) in rawSteps.enumerated() {
            let place = "scenario \(path), step \(index + 1)"
            guard let cmd = raw["cmd"] as? String, !cmd.isEmpty else {
                throw LoadError(message: "\(place) needs a \"cmd\" string.")
            }
            if let args = raw["args"], !(args is [String: Any]) {
                throw LoadError(message: "\(place): \"args\" must be an object.")
            }
            for key in ["expect", "expectError"] {
                if let value = raw[key], !(value is [String: Any]) {
                    throw LoadError(message: "\(place): \"\(key)\" must be an object.")
                }
            }
            let delay = (raw["delayMs"] as? Int) ?? (raw["waitBefore"] as? Int) ?? 0
            guard delay >= 0 else {
                throw LoadError(message: "\(place): \"delayMs\" must not be negative.")
            }
            steps.append(Step(
                index: index,
                cmd: cmd,
                args: raw["args"] as? [String: Any] ?? [:],
                name: raw["name"] as? String,
                group: raw["group"] as? String,
                expect: raw["expect"] as? [String: Any],
                expectError: raw["expectError"] as? [String: Any],
                requires: try requirements(raw["requires"], where: place),
                delayMs: delay,
                continueOnFail: (raw["continueOnFail"] as? Bool) ?? false,
                fullState: (raw["fullState"] as? Bool) ?? false
            ))
        }
        return HeadlessScenario(name: name, path: path, transport: transport, requires: requires, steps: steps)
    }

    private static func requirements(_ value: Any?, where place: String) throws -> [String] {
        guard let value else { return [] }
        guard let list = value as? [String] else {
            throw LoadError(message: "\(place): \"requires\" must be an array of flags.")
        }
        for flag in list where HeadlessOptions().satisfies(requirement: flag) == nil {
            throw LoadError(message: "\(place): unknown requirement '\(flag)'.")
        }
        return list
    }

    /// Reasons the whole scenario cannot run with these options (empty when it can).
    func unmetRequirements(for options: HeadlessOptions) -> [String] {
        var unmet = requires.filter { options.satisfies(requirement: $0) != true }
        if let transport, options.transport.rawValue != transport {
            unmet.append("--transport \(transport)")
        }
        return unmet
    }
}

// MARK: - HeadlessScenarioRunner

/// Executes a scenario step by step through the same dispatcher a session uses, evaluates the
/// expectations, and builds the report. It never touches the ledger itself: cleanup is the host's
/// job, so a scenario that fails half way still leaves nothing behind.
@MainActor
final class HeadlessScenarioRunner {

    enum Status: String {
        case pass = "PASS"
        case fail = "FAIL"
        case skip = "SKIP"
    }

    struct Record {
        let step: HeadlessScenario.Step
        let status: Status
        let durationMs: Int
        let detail: String?
        let response: SmokeJSON?
    }

    /// One command's outcome as the dispatcher produced it.
    struct Outcome {
        let result: SmokeJSON?
        let error: HeadlessError?
        let state: SmokeJSON
        let ms: Int
    }

    let scenario: HeadlessScenario
    private let options: HeadlessOptions
    private let startedAt = ContinuousClock.now
    private(set) var records: [Record] = []
    private(set) var abortReason: String?
    private var active: (step: HeadlessScenario.Step, startedAt: ContinuousClock.Instant)?
    private var sawFailure = false

    init(scenario: HeadlessScenario, options: HeadlessOptions) {
        self.scenario = scenario
        self.options = options
    }

    var failedCount: Int { records.filter { $0.status == .fail }.count }
    var passed: Bool { failedCount == 0 && abortReason == nil }

    private var prefix: String { options.logPrefix }

    // MARK: Run

    /// `perform` runs one request and returns its outcome (state projected after the command).
    func run(perform: (HeadlessRequest, Bool) async -> Outcome) async {
        HeadlessSupport.writeStderr("\(prefix) Scenario '\(scenario.name)' (\(scenario.steps.count) steps, transport=\(options.transport.rawValue))")
        for step in scenario.steps {
            if abortReason != nil { return }

            if let only = options.onlyGroups, !(step.group.map(only.contains) ?? false) {
                record(step, .skip, 0, "not selected by --only")
                continue
            }
            if sawFailure, !step.continueOnFail {
                record(step, .skip, 0, "skipped after an earlier failure")
                continue
            }
            let unmet = step.requires.filter { options.satisfies(requirement: $0) != true }
            if !unmet.isEmpty {
                record(step, .skip, 0, "requires \(unmet.joined(separator: ", "))")
                continue
            }

            if step.delayMs > 0 {
                try? await Task.sleep(for: .milliseconds(step.delayMs))
                if abortReason != nil { return }
            }

            let started = ContinuousClock.now
            active = (step, started)
            let request = HeadlessRequest(
                id: .string("s\(step.index + 1)"),
                cmd: step.cmd,
                args: HeadlessArgs(step.args)
            )
            let outcome = await perform(request, step.fullState)
            guard abortReason == nil else { return }
            active = nil
            let elapsed = HeadlessSupport.durationMilliseconds(ContinuousClock.now - started)

            let failure = Self.evaluate(step: step, outcome: outcome)
            let response = HeadlessWire.response(
                id: request.id, ms: outcome.ms, result: outcome.result, error: outcome.error, state: outcome.state
            )
            if let failure {
                sawFailure = true
                record(step, .fail, elapsed, failure, response: response)
            } else {
                record(step, .pass, elapsed, nil, response: Self.withoutState(response))
            }
        }
    }

    /// Marks the in-flight step failed and every unstarted step skipped, for the timeout and signal paths.
    func abort(reason: String) {
        guard abortReason == nil else { return }
        abortReason = reason
        if let active {
            let elapsed = HeadlessSupport.durationMilliseconds(ContinuousClock.now - active.startedAt)
            record(active.step, .fail, elapsed, reason)
            self.active = nil
        }
        let recorded = Set(records.map { $0.step.index })
        for step in scenario.steps where !recorded.contains(step.index) {
            record(step, .skip, 0, "not run: \(reason)")
        }
    }

    // MARK: Evaluation

    /// Returns a failure description, or `nil` when the step met its expectations.
    static func evaluate(step: HeadlessScenario.Step, outcome: Outcome) -> String? {
        let response = HeadlessWire.response(
            id: .null, ms: outcome.ms, result: outcome.result, error: outcome.error, state: outcome.state
        )
        let root = response.toFoundationObject()

        if let expectedError = step.expectError {
            guard let error = outcome.error else {
                return "expected the command to fail with \(describe(expectedError)), but it succeeded"
            }
            let predicate = Dictionary(uniqueKeysWithValues: expectedError.map { ("error.\($0.key)", $0.value) })
            if let mismatch = HeadlessMatcher.firstMismatch(predicate: predicate, against: root) {
                return "wrong error (\(error.kind.rawValue): \(SmokeJSON.redactString(error.message))): \(mismatch)"
            }
        } else if let error = outcome.error {
            return "command failed: \(error.kind.rawValue): \(SmokeJSON.redactString(error.message))"
        }

        if let expect = step.expect, let mismatch = HeadlessMatcher.firstMismatch(predicate: expect, against: root) {
            return mismatch
        }
        return nil
    }

    private static func describe(_ object: [String: Any]) -> String {
        guard let data = try? JSONSerialization.data(withJSONObject: object, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { return "an error" }
        return text
    }

    private static func withoutState(_ response: SmokeJSON) -> SmokeJSON {
        guard case .object(var fields) = response else { return response }
        fields["state"] = nil
        return .object(fields)
    }

    private func record(
        _ step: HeadlessScenario.Step,
        _ status: Status,
        _ durationMs: Int,
        _ detail: String?,
        response: SmokeJSON? = nil
    ) {
        records.append(Record(step: step, status: status, durationMs: durationMs, detail: detail, response: response))
        var line = "\(prefix) [\(status.rawValue)] \(step.label) (\(durationMs) ms)"
        if let detail { line += " - \(SmokeJSON.redactString(detail))" }
        HeadlessSupport.writeStderr(line)
    }

    // MARK: Report

    func summaryLine(cleanupOk: Bool) -> String {
        let passedCount = records.filter { $0.status == .pass }.count
        let skippedCount = records.filter { $0.status == .skip }.count
        let totalMs = HeadlessSupport.durationMilliseconds(ContinuousClock.now - startedAt)
        return "\(prefix) Summary: passed=\(passedCount) failed=\(failedCount) skipped=\(skippedCount) cleanup=\(cleanupOk ? "ok" : "INCOMPLETE") totalMs=\(totalMs)"
    }

    func reportJSON(authUser: Int?, cleanup: SmokeJSON?) -> SmokeJSON {
        let passedCount = records.filter { $0.status == .pass }.count
        let skippedCount = records.filter { $0.status == .skip }.count
        var report: [String: SmokeJSON] = [
            "schemaVersion": .int(1),
            "scenario": .string(scenario.name),
            "file": .string((scenario.path as NSString).lastPathComponent),
            "timestamp": .string(Date().formatted(.iso8601)),
            "transport": .string(options.transport.rawValue),
            "authUser": authUser.map { .int($0) } ?? .null,
            "passed": .bool(passed),
            "durationMs": .int(HeadlessSupport.durationMilliseconds(ContinuousClock.now - startedAt)),
            "summary": .object([
                "total": .int(records.count),
                "passed": .int(passedCount),
                "failed": .int(failedCount),
                "skipped": .int(skippedCount)
            ]),
            "steps": .array(records.map(Self.recordJSON))
        ]
        if let abortReason { report["aborted"] = .string(SmokeJSON.redactString(abortReason)) }
        if let cleanup { report["cleanup"] = cleanup }
        return .object(report)
    }

    private static func recordJSON(_ record: Record) -> SmokeJSON {
        var object: [String: SmokeJSON] = [
            "index": .int(record.step.index + 1),
            "name": .string(record.step.name ?? record.step.cmd),
            "cmd": .string(record.step.cmd),
            "status": .string(record.status.rawValue),
            "durationMs": .int(record.durationMs)
        ]
        if let group = record.step.group { object["group"] = .string(group) }
        if let detail = record.detail { object["detail"] = .string(SmokeJSON.redactString(detail)) }
        if let response = record.response { object["response"] = response }
        return .object(object)
    }

    /// Report for a scenario that was skipped as a whole (unmet requirements), written without booting.
    static func skippedReport(scenario: HeadlessScenario, options: HeadlessOptions, unmet: [String]) -> SmokeJSON {
        .object([
            "schemaVersion": .int(1),
            "scenario": .string(scenario.name),
            "file": .string((scenario.path as NSString).lastPathComponent),
            "timestamp": .string(Date().formatted(.iso8601)),
            "transport": .string(options.transport.rawValue),
            "passed": .bool(true),
            "scenarioSkipped": .string("requires \(unmet.joined(separator: ", "))"),
            "summary": .object([
                "total": .int(scenario.steps.count), "passed": .int(0), "failed": .int(0), "skipped": .int(scenario.steps.count)
            ]),
            "steps": .array([])
        ])
    }

    static func writeReport(_ report: SmokeJSON, to path: String) {
        let object = report.toFoundationObject()
        guard JSONSerialization.isValidJSONObject(object) else {
            HeadlessSupport.writeStderr("[HEADLESS] Failed to serialize the scenario report.")
            return
        }
        do {
            let data = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
            let url = URL(fileURLWithPath: path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: url, options: .atomic)
        } catch {
            HeadlessSupport.writeStderr("[HEADLESS] Failed to write the report to \(path): \(error.localizedDescription)")
        }
    }
}
#endif
