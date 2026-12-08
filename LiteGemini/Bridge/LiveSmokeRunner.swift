#if LG_HEADLESS_CLI
import Darwin
import Foundation

// MARK: - LiveSmokeRunner

/// `--live-smoke` (or `LITE_GEMINI_LIVE_SMOKE=1`) as a thin alias for the headless CLI: it runs
/// `tests/headless/temporary-chat-suite.json` through the scenario runner, with `--allow-js` on
/// because the suite's last step inspects the page for leftover inline edit mode.
///
/// The 7-step suite used to be hard-coded here and shipped in every build. It now lives in the
/// scenario file, and this alias, like the rest of the test capability, compiles only with
/// `-D LG_HEADLESS_CLI`, so Release builds contain neither `--live-smoke` nor `--headless`.
///
/// Mapping of the old options: `--auth-user` and `--timeout` are unchanged, `--json-out` becomes the
/// scenario `--report`, and `--only` selects the suite's step groups by name.
@MainActor
enum LiveSmokeRunner {

    nonisolated static let scenarioFileName = "temporary-chat-suite.json"
    nonisolated static let defaultTimeoutSeconds: Double = 150

    nonisolated struct Options: Equatable, Sendable {
        var authUser: Int?
        var timeoutSeconds: Double = LiveSmokeRunner.defaultTimeoutSeconds
        var jsonOutPath: String?
        var onlySteps: [String] = []
        var showHelp = false
    }

    nonisolated enum ParseError: Error, Equatable, Sendable {
        case invalidArgument(String)

        var message: String {
            switch self {
            case .invalidArgument(let detail): return detail
            }
        }
    }

    // MARK: Launch interception

    nonisolated static func shouldInterceptLaunch(arguments: [String], environment: [String: String]) -> Bool {
        arguments.contains("--live-smoke") || environment["LITE_GEMINI_LIVE_SMOKE"] == "1"
    }

    nonisolated static func parseOptions(arguments: [String]) -> Result<Options, ParseError> {
        var options = Options()
        var index = 1
        while index < arguments.count {
            var arg = arguments[index]
            var inline: String?
            if arg.hasPrefix("--"), let equals = arg.firstIndex(of: "=") {
                inline = String(arg[arg.index(after: equals)...])
                arg = String(arg[..<equals])
            }

            switch arg {
            case "--live-smoke":
                break
            case "--help", "-h":
                options.showHelp = true
            case let flag where flag.hasPrefix("-psn_"):
                break
            case "-NSDocumentRevisionsDebugMode", "-AppleLanguages":
                index += 1
            case "--auth-user", "--timeout", "--json-out", "--only":
                let value: String
                if let inline {
                    value = inline
                } else {
                    guard index + 1 < arguments.count else {
                        return .failure(.invalidArgument("Missing value for \(arg)."))
                    }
                    index += 1
                    value = arguments[index]
                }
                guard !value.isEmpty else {
                    return .failure(.invalidArgument("Missing value for \(arg)."))
                }
                switch arg {
                case "--auth-user":
                    guard let parsed = Int(value), parsed >= 0 else {
                        return .failure(.invalidArgument("Invalid --auth-user value '\(value)' (expected non-negative integer)."))
                    }
                    options.authUser = parsed
                case "--timeout":
                    guard let parsed = Double(value), parsed.isFinite, parsed > 0 else {
                        return .failure(.invalidArgument("Invalid --timeout value '\(value)' (expected positive number of seconds)."))
                    }
                    options.timeoutSeconds = parsed
                case "--json-out":
                    options.jsonOutPath = value
                default:
                    options.onlySteps += value.split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                        .filter { !$0.isEmpty }
                }
            default:
                return .failure(.invalidArgument("Unrecognized argument '\(arg)'. Run with --live-smoke --help for usage."))
            }
            index += 1
        }
        return .success(options)
    }

    // MARK: Scenario lookup

    /// The suite lives in the repository, not in the app bundle. Look next to the working directory
    /// first, then at the source tree this binary was compiled from (`#filePath`), which is what
    /// `scripts/run_live_smoke.sh` and the Debug CI job use.
    static func locateScenario(
        environment: [String: String] = ProcessInfo.processInfo.environment,
        sourceFile: String = #filePath
    ) -> String? {
        var candidates: [String] = []
        if let directory = environment["LG_HEADLESS_SCENARIO_DIR"], !directory.isEmpty {
            candidates.append((directory as NSString).appendingPathComponent(scenarioFileName))
        }
        candidates.append(FileManager.default.currentDirectoryPath + "/tests/headless/" + scenarioFileName)
        // <root>/LiteGemini/Bridge/LiveSmokeRunner.swift -> <root>
        let root = (((sourceFile as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent as NSString).deletingLastPathComponent
        candidates.append(root + "/tests/headless/" + scenarioFileName)
        return candidates.first { FileManager.default.isReadableFile(atPath: $0) }
    }

    // MARK: Entry point

    static func runAndExit(arguments: [String], environment: [String: String]) -> Never {
        let options: Options
        switch parseOptions(arguments: arguments) {
        case .success(let parsed):
            options = parsed
        case .failure(let error):
            HeadlessSupport.writeStderr("[LIVE SMOKE] Argument error: \(error.message)")
            HeadlessSupport.writeStderr(usageText())
            Darwin.exit(2)
        }
        if options.showHelp {
            HeadlessSupport.writeStdout(usageText())
            Darwin.exit(0)
        }
        guard let scenarioPath = locateScenario(environment: environment) else {
            HeadlessSupport.writeStderr("[LIVE SMOKE] Cannot find tests/headless/\(scenarioFileName). Run from the repository root or set LG_HEADLESS_SCENARIO_DIR.")
            Darwin.exit(2)
        }

        var headless = HeadlessOptions()
        headless.authUser = options.authUser
        headless.timeoutSeconds = options.timeoutSeconds
        headless.scenarioPath = scenarioPath
        headless.reportPath = options.jsonOutPath
        headless.onlyGroups = options.onlySteps.isEmpty ? nil : Set(options.onlySteps)
        headless.allowJS = true
        headless.logPrefix = "[LIVE SMOKE]"
        HeadlessCLI.run(options: headless)
    }

    // MARK: Help

    static func usageText() -> String {
        var steps = "(unavailable: tests/headless/\(scenarioFileName) not found)"
        if let path = locateScenario(), let scenario = try? HeadlessScenario.load(path: path) {
            steps = scenario.groups.joined(separator: ", ")
        }
        return """
        Usage: "Lite Gemini" --live-smoke [options]        (LG_HEADLESS_CLI builds only; use scripts/run_live_smoke.sh)

        Alias for: --headless --scenario tests/headless/\(scenarioFileName) --allow-js

        Options:
          --auth-user <N>          Override Google multi-login authuser index (default: last active)
          --timeout <seconds>      Overall suite timeout in seconds (default: \(Int(defaultTimeoutSeconds)))
          --json-out <path>        Write the redacted JSON scenario report to <path> (--report)
          --only <step1,step2>     Run only the specified step groups
          --help, -h               Show this help text

        Step groups:
          \(steps)
        """
    }
}
#endif
