import Cocoa
import Carbon

/// Global hotkey callback function conforming to @convention(c).
/// Nonisolated so it can be passed as a C function pointer; the actual work hops to the main actor.
nonisolated private func hotKeyHandler(nextHandler: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event = event else { return OSStatus(eventNotHandledErr) }

    var hotKeyID = EventHotKeyID()
    let status = GetEventParameter(
        event,
        EventParamName(kEventParamDirectObject),
        EventParamType(typeEventHotKeyID),
        nil,
        MemoryLayout<EventHotKeyID>.size,
        nil,
        &hotKeyID
    )

    guard status == noErr else { return status }

    DispatchQueue.main.async {
        guard let slot = HotKeySlot.from(carbonID: hotKeyID.id) else {
            return
        }
        HotKeyManager.shared.handleHotKey(for: slot)
    }
    return noErr
}

class HotKeyManager {
    static let shared = HotKeyManager()

    private nonisolated static let signature: OSType = OSType(0x53574654)

    private var registeredRefs: [EventHotKeyRef] = []
    /// Event handler only needs to be installed once
    private var handlerInstalled = false

    /// Handler invoked when a Quick Mode new-chat hotkey fires (`false` = normal, `true` = temporary).
    @MainActor var onQuickNewHotKey: (@MainActor (Bool) -> Void)?

    /// Handler invoked when the Recent Quick Chat global hotkey (`⌥⇧Space`) fires while Native UI is enabled.
    @MainActor var onQuickRecentHotKey: (@MainActor () -> Void)?

    private init() {}

    /// Register hotkeys on initial launch
    func register() {
        installHandlerIfNeeded()
        registerAllConfiguredHotKeys()
    }

    /// Re-register hotkeys (called when settings change)
    /// - Parameter enabled: when false, only unregister without re-registering (recording mode)
    func reRegister(enabled: Bool = true) {
        unregisterAllHotKeys()
        if enabled {
            registerAllConfiguredHotKeys()
        }
    }

    // MARK: - Private Methods

    /// Install Carbon event handler (only once)
    private func installHandlerIfNeeded() {
        guard !handlerInstalled else { return }

        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), hotKeyHandler, 1, &eventType, nil, nil)

        if status != noErr {
            print("Failed to install event handler: \(status)")
        } else {
            handlerInstalled = true
        }
    }

    private func registerAllConfiguredHotKeys() {
        let settings = SettingsManager.shared
        var seenCombos: Set<CustomHotKey> = []

        for slot in HotKeySlot.allCases {
            if slot.requiresNativeUI && !settings.enableNativeUI {
                continue
            }
            guard let hotKey = settings.hotKey(for: slot),
                  seenCombos.insert(hotKey).inserted else {
                continue
            }

            var ref: EventHotKeyRef?
            let hotKeyID = EventHotKeyID(signature: Self.signature, id: slot.carbonID)
            let status = RegisterEventHotKey(
                hotKey.keyCode,
                hotKey.modifiers,
                hotKeyID,
                GetApplicationEventTarget(),
                0,
                &ref
            )
            if status == noErr, let ref {
                registeredRefs.append(ref)
            } else {
                print("Failed to register \(slot.rawValue) hotkey (\(hotKey.displayName)): \(status)")
            }
        }
    }

    private func unregisterAllHotKeys() {
        for ref in registeredRefs {
            UnregisterEventHotKey(ref)
        }
        registeredRefs.removeAll()
    }

    // MARK: - HotKey Dispatch

    func handleHotKey(for slot: HotKeySlot) {
        switch slot {
        case .showHideWindow:
            onHotKeyPressed()
        case .newChat:
            onNewChatHotKeyPressed(temporary: false)
        case .newTemporaryChat:
            onNewChatHotKeyPressed(temporary: true)
        case .quickNewChat:
            onQuickNewHotKeyPressed(temporary: false)
        case .quickNewTemporaryChat:
            onQuickNewHotKeyPressed(temporary: true)
        case .quickRecentChat:
            onQuickRecentHotKeyPressed()
        }
    }

    func onHotKeyPressed() {
        let visibility = WindowVisibility.shared
        guard !visibility.isAnimating else { return }

        if visibility.isShown {
            visibility.hide()
        } else {
            visibility.show()
        }
    }

    /// Handle main-window new-chat hotkey (`temporary == false` for normal chat, `true` for temporary chat).
    func onNewChatHotKeyPressed(temporary: Bool) {
        let visibility = WindowVisibility.shared
        guard !visibility.isAnimating else { return }

        let userInfo: [AnyHashable: Any] = ["temporary": temporary]
        if visibility.isShown {
            NotificationCenter.default.post(name: .newChatRequested, object: nil, userInfo: userInfo)
        } else {
            visibility.show {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                    NotificationCenter.default.post(name: .newChatRequested, object: nil, userInfo: userInfo)
                }
            }
        }
    }

    /// Handle Quick Mode new-chat hotkey (`temporary == false` for normal, `true` for temporary) when Native UI is enabled.
    func onQuickNewHotKeyPressed(temporary: Bool) {
        guard SettingsManager.shared.enableNativeUI else { return }
        onQuickNewHotKey?(temporary)
    }

    /// Handle Quick Mode recent-chat hotkey (`⌥⇧Space`) when Native UI is enabled.
    func onQuickRecentHotKeyPressed() {
        guard SettingsManager.shared.enableNativeUI else { return }
        onQuickRecentHotKey?()
    }
}
