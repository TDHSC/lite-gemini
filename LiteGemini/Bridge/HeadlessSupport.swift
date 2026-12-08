import AppKit
import Darwin
import Foundation
import SwiftUI
import WebKit

// MARK: - HeadlessSupport

/// Helpers for the headless test CLI (`LG_HEADLESS_CLI`, including the `--live-smoke` alias): it runs the
/// real Gemini session engine without activating any window, touching the owner's `UserDefaults`,
/// or writing to the conversation cache. The file itself compiles in every build (`SmokeJSON` and
/// `BoundedContinuation` are plain value helpers); nothing here starts the CLI.
@MainActor
enum HeadlessSupport {

    // MARK: - Ephemeral WebKit & Offscreen Host

    /// Clones the cookies of `WKWebsiteDataStore.default()` into a fresh non-persistent store. The
    /// default store is only read, so the owner's session is untouched.
    static func makeEphemeralDataStoreCloningDefaultCookies() async -> (store: WKWebsiteDataStore, clonedCount: Int) {
        let defaultCookies = await WKWebsiteDataStore.default().httpCookieStore.allCookies()
        let ephemeralStore = WKWebsiteDataStore.nonPersistent()
        for cookie in defaultCookies {
            await ephemeralStore.httpCookieStore.setCookie(cookie)
        }
        return (ephemeralStore, defaultCookies.count)
    }

    static func makeOffscreenHostWindow(for webView: WKWebView) -> NSWindow {
        // Mount a 1x1 imperceptible click-through anchor on screen (`alphaValue = 0.01`, matching
        // `HiddenSessionWebViewHost`'s 1x1 container in Main Window and Quick Mode) so macOS
        // WindowServer keeps `occlusionState` unoccluded while `webView` retains its 1280x800 frame.
        let frame = NSRect(x: 2, y: 2, width: 1, height: 1)
        let window = NSWindow(
            contentRect: frame,
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.alphaValue = 0.01
        window.level = .floating
        window.ignoresMouseEvents = true
        window.hasShadow = false
        window.isExcludedFromWindowsMenu = true
        window.collectionBehavior = [.ignoresCycle, .transient, .canJoinAllSpaces]
        window.isOpaque = false
        window.backgroundColor = .clear

        let hostingView = NSHostingView(rootView: HiddenSessionWebViewHost(webView: webView))
        hostingView.frame = NSRect(origin: .zero, size: NSSize(width: 1, height: 1))
        hostingView.autoresizingMask = [.width, .height]
        window.contentView = hostingView

        window.orderFrontRegardless()
        window.layoutIfNeeded()
        hostingView.layoutSubtreeIfNeeded()
        return window
    }

    /// Reads the configured User-Agent strictly read-only without initializing `SettingsManager.shared`
    /// (whose initializer can perform legacy `UserDefaults` migrations). Pass a throwaway suite as
    /// `defaults` to ignore the owner's custom user agent entirely.
    static func resolveReadOnlyUserAgent(defaults: UserDefaults = .standard) -> String {
        let legacyUserAgents: Set<String> = [
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.3 Safari/605.1.15"
        ]
        if let stored = defaults.string(forKey: "customUserAgent"),
           !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           !legacyUserAgents.contains(stored) {
            return stored
        }
        let shortVersion = Bundle(path: "/Applications/Safari.app")?
            .infoDictionary?["CFBundleShortVersionString"] as? String
        let components = shortVersion?.split(separator: ".").prefix(2) ?? []
        let safariVersion = components.count == 2 ? components.joined(separator: ".") : "26.0"
        return "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safariVersion) Safari/605.1.15"
    }

    // MARK: - Failure Diagnostics

    /// Captures redacted engine and store diagnostics, bounded by `timeout`. `engine` is `nil` for
    /// mock transports.
    static func captureFailureDiagnostics(
        engine: GeminiSessionEngine?,
        store: ChatSessionStore,
        timeout: Duration = .seconds(5)
    ) async -> [String: SmokeJSON] {
        let engineDiagnostics: SmokeJSON
        if let engine {
            let waiter = BoundedContinuation<SmokeJSON>()
            engineDiagnostics = await waiter.wait(
                timeout: timeout,
                timeoutValue: .object(["error": .string("captureDiagnostics timed out")])
            ) { @MainActor in
                let raw = await engine.captureDiagnostics()
                return SmokeJSON.fromAny(raw)
            }
        } else {
            engineDiagnostics = .null
        }

        let storeDiagnostics: [String: SmokeJSON] = [
            "lastErrorMessage": store.lastErrorMessage.map { .string(SmokeJSON.redactString($0)) } ?? .null,
            "challengeBannerKind": store.challengeBanner.map { .string($0.kind.rawValue) } ?? .null,
            "challengeBannerMessage": store.challengeBanner.map { .string(SmokeJSON.redactString($0.message)) } ?? .null,
            "turnsCount": .int(store.turns.count),
            "isTemporaryChat": .bool(store.isTemporaryChat),
            "isStreaming": .bool(store.isStreaming),
            "draftIsEditing": .bool(store.draft.isEditing),
            "coalescedFlushCount": .int(store.coalescedFlushCount),
            "lastTurnAssistantCharCount": store.turns.last.map { .int($0.assistantMarkdown.count) } ?? .null
        ]

        return [
            "engine": engineDiagnostics,
            "store": .object(storeDiagnostics)
        ]
    }

    // MARK: - Output

    nonisolated static func durationMilliseconds(_ duration: Duration) -> Int {
        let (seconds, attoseconds) = duration.components
        let millisFromSeconds = seconds * 1_000
        let millisFromAtto = attoseconds / 1_000_000_000_000_000
        return max(0, Int(millisFromSeconds + millisFromAtto))
    }

    nonisolated static func writeStdout(_ line: String) {
        if let data = "\(line)\n".data(using: .utf8) {
            try? FileHandle.standardOutput.write(contentsOf: data)
        }
    }

    nonisolated static func writeStderr(_ line: String) {
        if let data = "\(line)\n".data(using: .utf8) {
            try? FileHandle.standardError.write(contentsOf: data)
        }
    }
}

// MARK: - BoundedContinuation

/// Runs an async operation and resumes with `timeoutValue` if it does not finish within `timeout`.
@MainActor
final class BoundedContinuation<Value: Sendable> {
    private var continuation: CheckedContinuation<Value, Never>?
    private var workTask: Task<Void, Never>?
    private var timeoutTask: Task<Void, Never>?

    func wait(
        timeout: Duration,
        timeoutValue: Value,
        operation: @escaping @MainActor () async -> Value
    ) async -> Value {
        await withCheckedContinuation { continuation in
            self.continuation = continuation
            self.workTask = Task { @MainActor [weak self] in
                let value = await operation()
                self?.finish(with: value)
            }
            self.timeoutTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: timeout)
                } catch {
                    return
                }
                self?.finish(with: timeoutValue)
            }
        }
    }

    private func finish(with value: Value) {
        guard let continuation else { return }
        self.continuation = nil
        workTask?.cancel()
        workTask = nil
        timeoutTask?.cancel()
        timeoutTask = nil
        continuation.resume(returning: value)
    }
}

// MARK: - SmokeJSON (Sendable Redacting JSON Tree)

/// Strict-concurrency-safe JSON representation that recursively redacts personal identifiers,
/// emails, cookies, and tokens before writing `--json-out` reports.
nonisolated enum SmokeJSON: Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([SmokeJSON])
    case object([String: SmokeJSON])

    private static let boolNumberType: AnyClass = type(of: NSNumber(value: true))
    private static let maxDepth = 24
    private static let maxStringLength = 2000

    private static let emailPattern = try! NSRegularExpression(
        pattern: #"[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}"#,
        options: []
    )

    private static let sensitiveQueryPattern = try! NSRegularExpression(
        pattern: #"([?&](?:at|token|xsrf|key|email|sid|auth)=)[^&\s"'<>]+"#,
        options: [.caseInsensitive]
    )

    private static let sensitiveExactKeys: Set<String> = [
        "email",
        "useremail",
        "displayname",
        "shortname",
        "fullname",
        "avatarurl",
        "cookie",
        "cookies",
        "xsrf",
        "xsrftoken",
        "token",
        "authorization",
        "gaiaid",
        "gaiauserid",
        "obfuscatedid",
        "snlm0e",
        "opep7c",
        "s06grb",
        "fdrfje",
        "userprompt",
        "assistantmarkdown",
        "thinkingtext",
        "prompt",
        "body"
    ]

    private static let sensitiveKeySubstrings: [String] = [
        "email",
        "cookie",
        "xsrf",
        "authorization",
        "password",
        "secret",
        "displayname"
    ]

    static func fromAny(_ raw: Any, depth: Int = 0) -> SmokeJSON {
        guard depth <= maxDepth else {
            return .string("[MAX_DEPTH]")
        }
        let mirror = Mirror(reflecting: raw)
        if mirror.displayStyle == .optional {
            guard let child = mirror.children.first else {
                return .null
            }
            return fromAny(child.value, depth: depth + 1)
        }
        if raw is NSNull {
            return .null
        }
        if let string = raw as? String {
            return .string(redactString(string))
        }
        if let url = raw as? URL {
            return .string(redactString(url.absoluteString))
        }
        if let date = raw as? Date {
            return .string(date.formatted(.iso8601))
        }
        if let number = raw as? NSNumber {
            if type(of: number) == boolNumberType {
                return .bool(number.boolValue)
            }
            let typeChar = UInt8(bitPattern: number.objCType.pointee)
            if typeChar == UInt8(ascii: "f") || typeChar == UInt8(ascii: "d") {
                let value = number.doubleValue
                guard value.isFinite else {
                    return .null
                }
                if value.rounded(.towardZero) == value, let exactInt = Int(exactly: value) {
                    return .int(exactInt)
                }
                return .double(value)
            }
            if let exactInt = Int(exactly: number.int64Value) {
                return .int(exactInt)
            }
            let fallback = number.doubleValue
            return fallback.isFinite ? .double(fallback) : .null
        }
        if let array = raw as? [Any] {
            return .array(array.map { fromAny($0, depth: depth + 1) })
        }
        if let dict = raw as? [String: Any] {
            var sanitized: [String: SmokeJSON] = [:]
            sanitized.reserveCapacity(dict.count)
            for (key, value) in dict {
                if shouldRedactKey(key, value: value) {
                    sanitized[key] = .string("[REDACTED]")
                } else {
                    sanitized[key] = fromAny(value, depth: depth + 1)
                }
            }
            return .object(sanitized)
        }
        return .string(redactString(String(describing: raw)))
    }

    static func redactString(_ raw: String) -> String {
        var result = raw
        let emailRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = emailPattern.stringByReplacingMatches(
            in: result,
            options: [],
            range: emailRange,
            withTemplate: "[REDACTED_EMAIL]"
        )
        let queryRange = NSRange(result.startIndex..<result.endIndex, in: result)
        result = sensitiveQueryPattern.stringByReplacingMatches(
            in: result,
            options: [],
            range: queryRange,
            withTemplate: "$1[REDACTED]"
        )
        if result.count > maxStringLength {
            result = String(result.prefix(maxStringLength)) + "…[truncated]"
        }
        return result
    }

    func toFoundationObject() -> Any {
        switch self {
        case .null:
            return NSNull()
        case .bool(let value):
            return value
        case .int(let value):
            return value
        case .double(let value):
            return value.isFinite ? value : NSNull()
        case .string(let value):
            return value
        case .array(let items):
            return items.map { $0.toFoundationObject() }
        case .object(let map):
            var result: [String: Any] = [:]
            result.reserveCapacity(map.count)
            for (key, value) in map {
                result[key] = value.toFoundationObject()
            }
            return result
        }
    }

    private static func shouldRedactKey(_ key: String, value: Any) -> Bool {
        let lower = key.lowercased()
        if sensitiveExactKeys.contains(lower) {
            return true
        }
        guard sensitiveKeySubstrings.contains(where: { lower.contains($0) }) else {
            return false
        }
        if let number = value as? NSNumber {
            if type(of: number) == boolNumberType {
                return false
            }
            if lower.hasSuffix("count") || lower.hasPrefix("has") || lower.hasPrefix("is") {
                return false
            }
        }
        return true
    }
}
