import Cocoa

/// Single show/hide path for the main window, shared by the close button, Cmd+W, Cmd+Q,
/// the global hotkeys and reopening the app.
/// With "Keep Running in Background" on, hiding also removes the Dock icon (accessory
/// activation policy); AppDelegate restores it whenever the app becomes active again.
class WindowVisibility {
    static let shared = WindowVisibility()

    /// Prevent repeated triggers during animation
    private(set) var isAnimating = false

    /// Animation duration (seconds), no more than 200ms
    private let animationDuration: TimeInterval = 0.15

    private init() {}

    /// All main application windows managed by `AppDelegate` (excluding floating Quick Mode panels or popups).
    var mainWindows: [NSWindow] {
        NSApp.windows.filter { $0.delegate is AppDelegate }
    }

    /// Whether at least one main window is currently ordered on screen, non-minimized, and not hidden.
    var isMainWindowVisible: Bool {
        !NSApp.isHidden && mainWindows.contains { $0.isVisible && !$0.isMiniaturized }
    }

    /// Whether the main window is currently visible and frontmost/active.
    var isShown: Bool {
        isMainWindowVisible && NSApp.isActive
    }

    /// Show the main window with a fade-in animation
    /// - Parameter completion: optional callback after activation completes
    func show(completion: (@MainActor () -> Void)? = nil) {
        let useAnimation = SettingsManager.shared.windowAnimation

        // Become a regular app before activating so the menu bar comes back with the window
        NSApp.setActivationPolicy(.regular)
        if NSApp.isHidden {
            NSApp.unhideWithoutActivation()
        }
        NSApp.activate(ignoringOtherApps: true)

        for window in mainWindows {
            let wasMiniaturized = window.isMiniaturized
            if wasMiniaturized {
                window.deminiaturize(nil)
            }
            let shouldFade = useAnimation && !wasMiniaturized
            if shouldFade {
                // Set fully transparent first, then fade in
                window.alphaValue = 0
            }
            window.makeKeyAndOrderFront(nil)
            window.orderFrontRegardless()
            NotificationCenter.default.post(name: .mainWindowDidShow, object: window)

            if shouldFade {
                isAnimating = true
                NSAnimationContext.runAnimationGroup({ context in
                    context.duration = animationDuration
                    context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                    window.animator().alphaValue = 1.0
                }, completionHandler: { [weak self] in
                    // AppKit calls the completion handler on the main thread
                    MainActor.assumeIsolated {
                        self?.isAnimating = false
                        if NSApp.isActive,
                           window.isVisible,
                           !window.isKeyWindow,
                           NSApp.keyWindow == nil,
                           NSApp.modalWindow == nil,
                           window.attachedSheet == nil {
                            window.makeKeyAndOrderFront(nil)
                        }
                        completion?()
                    }
                })
            } else {
                window.alphaValue = 1.0
                completion?()
            }
        }
    }

    /// Hide the main window with a fade-out animation instead of closing it, preserving the WebView.
    /// Explicitly orders out the main window before yielding app focus so summoning Quick Mode's
    /// non-activating floating panel never drags the main window back onto the screen.
    func hide() {
        guard !isAnimating else { return }
        let windows = mainWindows.filter { $0.isVisible }

        guard SettingsManager.shared.windowAnimation, !windows.isEmpty else {
            finishHiding(windows: mainWindows)
            return
        }

        isAnimating = true
        NSAnimationContext.runAnimationGroup({ context in
            context.duration = animationDuration
            context.timingFunction = CAMediaTimingFunction(name: .easeIn)
            for window in windows {
                window.animator().alphaValue = 0
            }
        }, completionHandler: { [weak self] in
            // AppKit calls the completion handler on the main thread
            MainActor.assumeIsolated {
                self?.finishHiding(windows: windows)
                // Restore alphaValue for the next show
                for window in windows {
                    window.alphaValue = 1.0
                }
                self?.isAnimating = false
            }
        })
    }

    // MARK: - Private Methods

    /// Order out the main window(s), yield foreground focus if no auxiliary or floating window is open,
    /// and drop the Dock icon when `keepRunningInBackground` is enabled and no other standard window remains.
    private func finishHiding(windows: [NSWindow]) {
        for window in windows {
            window.orderOut(nil)
        }

        let hasOtherVisibleInteractiveWindow = NSApp.windows.contains { window in
            !(window.delegate is AppDelegate)
                && window.canBecomeKey
                && window.isVisible
                && !((window as? NSPanel)?.isFloatingPanel ?? false)
        }
        guard !hasOtherVisibleInteractiveWindow else {
            return
        }

        let hasVisibleFloatingPanel = NSApp.windows.contains { window in
            !(window.delegate is AppDelegate)
                && window.isVisible
                && ((window as? NSPanel)?.isFloatingPanel ?? false)
        }
        if !hasVisibleFloatingPanel {
            NSApp.hide(nil)
        }
        if SettingsManager.shared.keepRunningInBackground {
            NSApp.setActivationPolicy(.accessory)
        }
    }
}
