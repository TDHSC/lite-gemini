import SwiftUI
import Combine
import Carbon
import ServiceManagement

/// Custom global hotkey, stores Carbon keyCode and modifiers
nonisolated struct CustomHotKey: Codable, Equatable, Hashable, Sendable {
    /// Carbon virtual key code
    var keyCode: UInt32
    /// Carbon modifier mask (controlKey / optionKey / cmdKey / shiftKey)
    var modifiers: UInt32

    /// Default hotkey: Ctrl + `
    static let defaultHotKey = CustomHotKey(
        keyCode: UInt32(kVK_ANSI_Grave),
        modifiers: UInt32(controlKey)
    )

    /// Default new-chat hotkey: Cmd + Shift + N
    static let newChatDefaultHotKey = CustomHotKey(
        keyCode: UInt32(kVK_ANSI_N),
        modifiers: UInt32(cmdKey | shiftKey)
    )

    /// Default Quick Mode new-chat hotkey: Option + Space (`⌥Space`)
    static let quickNewDefaultHotKey = CustomHotKey(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(optionKey)
    )

    /// Default Quick Mode recent-chat hotkey: Option + Shift + Space (`⌥⇧Space`)
    static let quickRecentDefaultHotKey = CustomHotKey(
        keyCode: UInt32(kVK_Space),
        modifiers: UInt32(optionKey | shiftKey)
    )

    /// Validation: requires at least one modifier key + a valid virtual key code (`kVK_ANSI_A == 0` is valid!)
    var isValid: Bool {
        return modifiers != 0 && keyCode <= 0x7F
    }

    /// Discrete keycap tokens for this shortcut (e.g. `["⌘", "⇧", "N"]`).
    var keyTokens: [String] {
        var tokens: [String] = []
        if modifiers & UInt32(controlKey) != 0 { tokens.append("⌃") }
        if modifiers & UInt32(optionKey) != 0  { tokens.append("⌥") }
        if modifiers & UInt32(shiftKey) != 0   { tokens.append("⇧") }
        if modifiers & UInt32(cmdKey) != 0     { tokens.append("⌘") }
        tokens.append(Self.keyName(for: keyCode))
        return tokens
    }

    /// Convert keyCode + modifiers to a human-readable string, e.g. "⌃`"
    var displayName: String {
        keyTokens.joined()
    }

    /// Map Carbon keyCode to a human-readable key name
    static func keyName(for keyCode: UInt32) -> String {
        switch Int(keyCode) {
        case kVK_ANSI_A: return "A"
        case kVK_ANSI_B: return "B"
        case kVK_ANSI_C: return "C"
        case kVK_ANSI_D: return "D"
        case kVK_ANSI_E: return "E"
        case kVK_ANSI_F: return "F"
        case kVK_ANSI_G: return "G"
        case kVK_ANSI_H: return "H"
        case kVK_ANSI_I: return "I"
        case kVK_ANSI_J: return "J"
        case kVK_ANSI_K: return "K"
        case kVK_ANSI_L: return "L"
        case kVK_ANSI_M: return "M"
        case kVK_ANSI_N: return "N"
        case kVK_ANSI_O: return "O"
        case kVK_ANSI_P: return "P"
        case kVK_ANSI_Q: return "Q"
        case kVK_ANSI_R: return "R"
        case kVK_ANSI_S: return "S"
        case kVK_ANSI_T: return "T"
        case kVK_ANSI_U: return "U"
        case kVK_ANSI_V: return "V"
        case kVK_ANSI_W: return "W"
        case kVK_ANSI_X: return "X"
        case kVK_ANSI_Y: return "Y"
        case kVK_ANSI_Z: return "Z"
        case kVK_ANSI_0: return "0"
        case kVK_ANSI_1: return "1"
        case kVK_ANSI_2: return "2"
        case kVK_ANSI_3: return "3"
        case kVK_ANSI_4: return "4"
        case kVK_ANSI_5: return "5"
        case kVK_ANSI_6: return "6"
        case kVK_ANSI_7: return "7"
        case kVK_ANSI_8: return "8"
        case kVK_ANSI_9: return "9"
        case kVK_ANSI_Grave: return "`"
        case kVK_ANSI_Minus: return "-"
        case kVK_ANSI_Equal: return "="
        case kVK_ANSI_LeftBracket: return "["
        case kVK_ANSI_RightBracket: return "]"
        case kVK_ANSI_Backslash: return "\\"
        case kVK_ANSI_Semicolon: return ";"
        case kVK_ANSI_Quote: return "'"
        case kVK_ANSI_Comma: return ","
        case kVK_ANSI_Period: return "."
        case kVK_ANSI_Slash: return "/"
        case kVK_Space: return "Space"
        case kVK_Return: return "↩"
        case kVK_Tab: return "⇥"
        case kVK_Delete: return "⌫"
        case kVK_Escape: return "⎋"
        case kVK_F1: return "F1"
        case kVK_F2: return "F2"
        case kVK_F3: return "F3"
        case kVK_F4: return "F4"
        case kVK_F5: return "F5"
        case kVK_F6: return "F6"
        case kVK_F7: return "F7"
        case kVK_F8: return "F8"
        case kVK_F9: return "F9"
        case kVK_F10: return "F10"
        case kVK_F11: return "F11"
        case kVK_F12: return "F12"
        case kVK_UpArrow: return "↑"
        case kVK_DownArrow: return "↓"
        case kVK_LeftArrow: return "←"
        case kVK_RightArrow: return "→"
        case kVK_Home: return "↖"
        case kVK_End: return "↘"
        case kVK_PageUp: return "⇞"
        case kVK_PageDown: return "⇟"
        case kVK_ForwardDelete: return "⌦"
        default: return "Key(\(keyCode))"
        }
    }

    /// Migrate legacy HotKeyPreset rawValue to CustomHotKey
    static func fromLegacyPreset(_ rawValue: String) -> CustomHotKey? {
        switch rawValue {
        case "ctrl_grave":   return CustomHotKey(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(controlKey))
        case "ctrl_space":   return CustomHotKey(keyCode: UInt32(kVK_Space),      modifiers: UInt32(controlKey))
        case "option_grave": return CustomHotKey(keyCode: UInt32(kVK_ANSI_Grave), modifiers: UInt32(optionKey))
        case "option_space": return CustomHotKey(keyCode: UInt32(kVK_Space),      modifiers: UInt32(optionKey))
        case "cmd_shift_g":  return CustomHotKey(keyCode: UInt32(kVK_ANSI_G),     modifiers: UInt32(cmdKey | shiftKey))
        default: return nil
        }
    }
}

/// App language options
enum AppLanguage: String, CaseIterable, Identifiable {
    case system  = "system"   // Follow system language
    case en      = "en"       // English
    case zhHans  = "zh-Hans"  // Simplified Chinese

    var id: String { rawValue }

    /// Display name (always shown in the target language for clarity)
    var displayName: String {
        switch self {
        case .system: return String(localized: "System Default")
        case .en:     return "English"
        case .zhHans: return "简体中文"
        }
    }
}

/// Background timeout preset options
enum BackgroundTimeoutPreset: String, CaseIterable, Identifiable {
    case never        = "never"          // Never timeout
    case tenMinutes   = "10min"          // 10 minutes
    case thirtyMinutes = "30min"         // 30 minutes
    case sixtyMinutes = "60min"          // 60 minutes

    var id: String { rawValue }

    /// Display name
    var displayName: String {
        switch self {
        case .never:         return String(localized: "Never")
        case .tenMinutes:    return String(localized: "10 minutes")
        case .thirtyMinutes: return String(localized: "30 minutes")
        case .sixtyMinutes:  return String(localized: "60 minutes")
        }
    }

    /// Timeout in seconds; returns nil for never
    var seconds: TimeInterval? {
        switch self {
        case .never:         return nil
        case .tenMinutes:    return 600
        case .thirtyMinutes: return 1800
        case .sixtyMinutes:  return 3600
        }
    }
}

/// Active interface presentation mode when `enableNativeUI` is enabled
nonisolated enum InterfaceMode: String, CaseIterable, Codable, Sendable, Identifiable {
    case native
    case web

    var id: String { rawValue }
}

/// Identifies each global shortcut slot along with its persistence key, default shortcut,
/// Carbon hotkey ID, and UI-mode requirement.
nonisolated enum HotKeySlot: String, CaseIterable, Identifiable, Sendable {
    case showHideWindow
    case newChat
    case newTemporaryChat
    case quickNewChat
    case quickNewTemporaryChat
    case quickRecentChat

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .showHideWindow:
            return String(localized: "Show/Hide Window")
        case .newChat:
            return String(localized: "New Chat")
        case .newTemporaryChat:
            return String(localized: "New Temporary Chat")
        case .quickNewChat:
            return String(localized: "New Quick Chat")
        case .quickNewTemporaryChat:
            return String(localized: "New Temporary Quick Chat")
        case .quickRecentChat:
            return String(localized: "Recent Quick Chat")
        }
    }

    var storageKey: String {
        switch self {
        case .showHideWindow:
            return "customHotKey"
        case .newChat:
            return "newChatHotKey"
        case .newTemporaryChat:
            return "newTemporaryChatHotKey"
        case .quickNewChat:
            return "quickNewHotKey"
        case .quickNewTemporaryChat:
            return "quickNewTemporaryHotKey"
        case .quickRecentChat:
            return "quickRecentHotKey"
        }
    }

    var defaultHotKey: CustomHotKey? {
        switch self {
        case .showHideWindow:
            return .defaultHotKey
        case .newChat:
            return .newChatDefaultHotKey
        case .newTemporaryChat:
            return nil
        case .quickNewChat:
            return .quickNewDefaultHotKey
        case .quickNewTemporaryChat:
            return nil
        case .quickRecentChat:
            return .quickRecentDefaultHotKey
        }
    }

    var carbonID: UInt32 {
        switch self {
        case .showHideWindow:
            return 1
        case .newChat:
            return 2
        case .quickNewChat:
            return 3
        case .quickRecentChat:
            return 4
        case .newTemporaryChat:
            return 5
        case .quickNewTemporaryChat:
            return 6
        }
    }

    var requiresNativeUI: Bool {
        switch self {
        case .showHideWindow, .newChat, .newTemporaryChat:
            return false
        case .quickNewChat, .quickNewTemporaryChat, .quickRecentChat:
            return true
        }
    }

    /// Priority order used when deduplicating colliding shortcuts on launch.
    static let bootDeduplicationOrder: [HotKeySlot] = [
        .showHideWindow,
        .quickNewChat,
        .quickRecentChat,
        .newChat,
        .quickNewTemporaryChat,
        .newTemporaryChat,
    ]

    static func from(carbonID: UInt32) -> HotKeySlot? {
        allCases.first { $0.carbonID == carbonID }
    }
}

/// App settings manager using UserDefaults + @Published for persistence and reactive binding.
/// All configurable parameters are centrally managed and referenced by other modules.
class SettingsManager: ObservableObject {

    static let shared = SettingsManager()

    // MARK: - Defaults

    private enum Defaults {
        static let backgroundTimeout = BackgroundTimeoutPreset.tenMinutes
        static let userAgent = SettingsManager.safariUserAgent()
        /// Former hard-coded defaults; a stored value equal to one of these was never customized
        static let legacyUserAgents: Set<String> = [
            "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.3 Safari/605.1.15"
        ]
        static let launchAtLogin = false
        static let alwaysOnTop = false
        static let windowAnimation = true
        static let defaultTemporaryChat = false
        static let quickModeTemporaryChat = false
        static let enableNativeUI = true
        static let interfaceMode = InterfaceMode.native
    }

    // MARK: - Storage Keys

    private enum Keys {
        static let backgroundTimeout = "backgroundTimeout"
        static let userAgent = "customUserAgent"
        static let launchAtLogin = "launchAtLogin"
        static let alwaysOnTop = "alwaysOnTop"
        static let legacyHotKeyPreset = "hotKeyPreset"
        static let language = "appLanguage"
        static let windowAnimation = "windowAnimation"
        static let defaultTemporaryChat = "defaultTemporaryChat"
        static let quickModeTemporaryChat = "quickModeTemporaryChat"
        static let keepRunningInBackground = "keepRunningInBackground"
        static let enableNativeUI = "enableNativeUI"
        static let interfaceMode = "interfaceMode"
    }

    // MARK: - Configurable Properties

    /// Background timeout preset
    @Published var backgroundTimeout: BackgroundTimeoutPreset {
        didSet { UserDefaults.standard.set(backgroundTimeout.rawValue, forKey: Keys.backgroundTimeout) }
    }

    /// User-Agent string; only persisted when it differs from the default,
    /// so the default keeps tracking the installed Safari version
    @Published var userAgent: String {
        didSet {
            if userAgent == Defaults.userAgent {
                UserDefaults.standard.removeObject(forKey: Keys.userAgent)
            } else {
                UserDefaults.standard.set(userAgent, forKey: Keys.userAgent)
            }
        }
    }

    /// Launch at login
    @Published var launchAtLogin: Bool {
        didSet {
            UserDefaults.standard.set(launchAtLogin, forKey: Keys.launchAtLogin)
            updateLaunchAtLogin()
        }
    }

    /// Always on top
    @Published var alwaysOnTop: Bool {
        didSet {
            UserDefaults.standard.set(alwaysOnTop, forKey: Keys.alwaysOnTop)
            updateWindowLevel()
        }
    }

    /// Custom global hotkey (nil means disabled)
    @Published var customHotKey: CustomHotKey? {
        didSet { didUpdateHotKey(customHotKey, for: .showHideWindow) }
    }

    /// New normal (non-temporary) chat global hotkey (nil means disabled)
    @Published var newChatHotKey: CustomHotKey? {
        didSet { didUpdateHotKey(newChatHotKey, for: .newChat) }
    }

    /// New temporary chat global hotkey (default `nil`; nil means disabled)
    @Published var newTemporaryChatHotKey: CustomHotKey? {
        didSet { didUpdateHotKey(newTemporaryChatHotKey, for: .newTemporaryChat) }
    }

    /// Quick Mode new normal (non-temporary) chat global hotkey (default `⌥Space`; nil means disabled)
    @Published var quickNewHotKey: CustomHotKey? {
        didSet { didUpdateHotKey(quickNewHotKey, for: .quickNewChat) }
    }

    /// Quick Mode new temporary chat global hotkey (default `nil`; nil means disabled)
    @Published var quickNewTemporaryHotKey: CustomHotKey? {
        didSet { didUpdateHotKey(quickNewTemporaryHotKey, for: .quickNewTemporaryChat) }
    }

    /// Quick Mode recent-chat global hotkey (default `⌥⇧Space`; nil means disabled)
    @Published var quickRecentHotKey: CustomHotKey? {
        didSet { didUpdateHotKey(quickRecentHotKey, for: .quickRecentChat) }
    }

    /// App language override
    @Published var language: AppLanguage {
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: Keys.language)
            applyLanguage()
        }
    }

    /// Toggle for window show/hide transition animation
    @Published var windowAnimation: Bool {
        didSet { UserDefaults.standard.set(windowAnimation, forKey: Keys.windowAnimation) }
    }

    /// New chats start as temporary chats
    @Published var defaultTemporaryChat: Bool {
        didSet { UserDefaults.standard.set(defaultTemporaryChat, forKey: Keys.defaultTemporaryChat) }
    }

    /// Persisted Quick Mode temporary-chat switch remembered across sessions and launches
    @Published var quickModeTemporaryChat: Bool {
        didSet { UserDefaults.standard.set(quickModeTemporaryChat, forKey: Keys.quickModeTemporaryChat) }
    }

    /// Closing the window or pressing Cmd+Q hides the app and its Dock icon instead of quitting
    @Published var keepRunningInBackground: Bool {
        didSet { UserDefaults.standard.set(keepRunningInBackground, forKey: Keys.keepRunningInBackground) }
    }

    /// Experimental feature flag enabling the v2 native Liquid Glass interface
    @Published var enableNativeUI: Bool {
        didSet {
            UserDefaults.standard.set(enableNativeUI, forKey: Keys.enableNativeUI)
            HotKeyManager.shared.reRegister()
        }
    }

    /// Active interface presentation mode when `enableNativeUI` is enabled
    @Published var interfaceMode: InterfaceMode {
        didSet { UserDefaults.standard.set(interfaceMode.rawValue, forKey: Keys.interfaceMode) }
    }

    // MARK: - Computed Properties

    /// Whether the app should currently present the native Liquid Glass interface
    var isNativeUIActive: Bool {
        enableNativeUI && interfaceMode == .native
    }

    /// Default User-Agent value
    var defaultUserAgent: String {
        Defaults.userAgent
    }

    // MARK: - Initialization

    private init() {
        let defaults = UserDefaults.standard

        // Read background timeout preset
        if let timeoutRaw = defaults.string(forKey: Keys.backgroundTimeout),
           let timeout = BackgroundTimeoutPreset(rawValue: timeoutRaw) {
            self.backgroundTimeout = timeout
        } else {
            self.backgroundTimeout = Defaults.backgroundTimeout
        }

        if let storedUserAgent = defaults.string(forKey: Keys.userAgent),
           !Defaults.legacyUserAgents.contains(storedUserAgent) {
            self.userAgent = storedUserAgent
        } else {
            defaults.removeObject(forKey: Keys.userAgent)
            self.userAgent = Defaults.userAgent
        }
        self.launchAtLogin = defaults.bool(forKey: Keys.launchAtLogin)
        self.alwaysOnTop = defaults.bool(forKey: Keys.alwaysOnTop)
        self.keepRunningInBackground = defaults.bool(forKey: Keys.keepRunningInBackground)

        // Load all shortcut slots into a local map first so startup deduplication never triggers
        // `@Published didSet` -> `HotKeyManager.shared.reRegister()` -> `SettingsManager.shared` re-entrancy!
        var loadedHotKeys: [HotKeySlot: CustomHotKey] = [:]
        for slot in HotKeySlot.allCases {
            if let hotKey = Self.loadHotKey(for: slot, from: defaults) {
                loadedHotKeys[slot] = hotKey
            }
        }

        // Heal legacy v1 `newChatHotKey == ⌥Space` colliding with v2's `quickNewHotKey == ⌥Space`.
        if let newHK = loadedHotKeys[.newChat],
           let quickHK = loadedHotKeys[.quickNewChat],
           newHK == quickHK {
            let fallback = HotKeySlot.newChat.defaultHotKey
            let usedByOthers = Set(loadedHotKeys.filter { $0.key != .newChat }.values)
            let resolved = fallback.flatMap { usedByOthers.contains($0) ? nil : $0 }
            loadedHotKeys[.newChat] = resolved
            Self.persistHotKey(resolved, for: .newChat, in: defaults)
        }

        // Deduplicate any remaining collisions across all slots on boot.
        var seenBootHotKeys: Set<CustomHotKey> = []
        for slot in HotKeySlot.bootDeduplicationOrder {
            guard let hk = loadedHotKeys[slot] else { continue }
            if !seenBootHotKeys.insert(hk).inserted {
                loadedHotKeys[slot] = nil
                Self.persistHotKey(nil, for: slot, in: defaults)
            }
        }

        self.customHotKey = loadedHotKeys[.showHideWindow]
        self.newChatHotKey = loadedHotKeys[.newChat]
        self.newTemporaryChatHotKey = loadedHotKeys[.newTemporaryChat]
        self.quickNewHotKey = loadedHotKeys[.quickNewChat]
        self.quickNewTemporaryHotKey = loadedHotKeys[.quickNewTemporaryChat]
        self.quickRecentHotKey = loadedHotKeys[.quickRecentChat]

        if let langRaw = defaults.string(forKey: Keys.language),
           let lang = AppLanguage(rawValue: langRaw) {
            self.language = lang
        } else {
            self.language = .system
        }

        self.windowAnimation = Self.loadBool(from: defaults, key: Keys.windowAnimation, defaultValue: Defaults.windowAnimation)
        self.defaultTemporaryChat = Self.loadBool(from: defaults, key: Keys.defaultTemporaryChat, defaultValue: Defaults.defaultTemporaryChat)
        self.quickModeTemporaryChat = Self.loadBool(from: defaults, key: Keys.quickModeTemporaryChat, defaultValue: Defaults.quickModeTemporaryChat)
        self.enableNativeUI = Self.loadBool(from: defaults, key: Keys.enableNativeUI, defaultValue: Defaults.enableNativeUI)

        if let modeRaw = defaults.string(forKey: Keys.interfaceMode),
           let mode = InterfaceMode(rawValue: modeRaw) {
            self.interfaceMode = mode
        } else {
            self.interfaceMode = Defaults.interfaceMode
        }
    }

    // MARK: - HotKey Conflict Detection & Persistence Helpers

    /// Returns the currently configured shortcut for `slot`.
    func hotKey(for slot: HotKeySlot) -> CustomHotKey? {
        self[keyPath: Self.hotKeyKeyPath(for: slot)]
    }

    /// Returns the first other `HotKeySlot` that already uses `candidate`, or `nil` if unique.
    func conflictingSlot(for candidate: CustomHotKey, excluding slot: HotKeySlot) -> HotKeySlot? {
        HotKeySlot.allCases.first { other in
            other != slot && hotKey(for: other) == candidate
        }
    }

    private func didUpdateHotKey(_ hotKey: CustomHotKey?, for slot: HotKeySlot) {
        Self.persistHotKey(hotKey, for: slot)
        HotKeyManager.shared.reRegister()
    }

    private static func hotKeyKeyPath(for slot: HotKeySlot) -> ReferenceWritableKeyPath<SettingsManager, CustomHotKey?> {
        switch slot {
        case .showHideWindow:
            return \.customHotKey
        case .newChat:
            return \.newChatHotKey
        case .newTemporaryChat:
            return \.newTemporaryChatHotKey
        case .quickNewChat:
            return \.quickNewHotKey
        case .quickNewTemporaryChat:
            return \.quickNewTemporaryHotKey
        case .quickRecentChat:
            return \.quickRecentHotKey
        }
    }

    private static func loadBool(
        from defaults: UserDefaults,
        key: String,
        defaultValue: Bool
    ) -> Bool {
        defaults.object(forKey: key) != nil ? defaults.bool(forKey: key) : defaultValue
    }

    private static func loadHotKey(
        for slot: HotKeySlot,
        from defaults: UserDefaults
    ) -> CustomHotKey? {
        if let data = defaults.data(forKey: slot.storageKey) {
            if data.isEmpty {
                return nil
            }
            return (try? JSONDecoder().decode(CustomHotKey.self, from: data)) ?? slot.defaultHotKey
        }
        if slot == .showHideWindow,
           let legacyRaw = defaults.string(forKey: Keys.legacyHotKeyPreset),
           let migrated = CustomHotKey.fromLegacyPreset(legacyRaw) {
            persistHotKey(migrated, for: slot, in: defaults)
            defaults.removeObject(forKey: Keys.legacyHotKeyPreset)
            return migrated
        }
        return slot.defaultHotKey
    }

    private static func persistHotKey(
        _ hotKey: CustomHotKey?,
        for slot: HotKeySlot,
        in defaults: UserDefaults = .standard
    ) {
        if let hotKey {
            if let data = try? JSONEncoder().encode(hotKey) {
                defaults.set(data, forKey: slot.storageKey)
            }
        } else {
            // Store empty Data to mark "cleared", distinct from "never set".
            defaults.set(Data(), forKey: slot.storageKey)
        }
    }

    // MARK: - Private Methods

    /// Build a Safari User-Agent for the installed Safari version.
    /// WebKit freezes every token except "Version/", which carries Safari's major.minor version.
    private static func safariUserAgent() -> String {
        "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/\(safariVersion()) Safari/605.1.15"
    }

    /// Major.minor version of the installed Safari, which ships the system WebKit used by WKWebView
    private static func safariVersion() -> String {
        let shortVersion = Bundle(path: "/Applications/Safari.app")?
            .infoDictionary?["CFBundleShortVersionString"] as? String
        let components = shortVersion?.split(separator: ".").prefix(2) ?? []
        guard components.count == 2 else {
            // Safari is always installed on macOS; fall back to a current release just in case
            return "26.0"
        }
        return components.joined(separator: ".")
    }

    /// Update launch-at-login state
    private func updateLaunchAtLogin() {
        do {
            if launchAtLogin {
                try SMAppService.mainApp.register()
            } else {
                try SMAppService.mainApp.unregister()
            }
        } catch {
            print("Failed to update launch-at-login: \(error.localizedDescription)")
        }
    }

    /// Update window level (skip floating NSPanels such as Quick Mode which stay floating)
    func updateWindowLevel() {
        DispatchQueue.main.async {
            for window in NSApp.windows where window.canBecomeKey && !((window as? NSPanel)?.isFloatingPanel ?? false) {
                window.level = self.alwaysOnTop ? .floating : .normal
            }
        }
    }

    /// Apply selected language by overriding AppleLanguages
    private func applyLanguage() {
        if language == .system {
            UserDefaults.standard.removeObject(forKey: "AppleLanguages")
        } else {
            UserDefaults.standard.set([language.rawValue], forKey: "AppleLanguages")
        }
    }
}
