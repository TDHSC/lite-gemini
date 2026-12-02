import AppKit
import SwiftUI
import Carbon

/// Sleek capsule hotkey recorder with individual keycap badges (Raycast / CleanShot style).
/// Click the capsule to record a new shortcut; validates against duplicate global shortcuts
/// and displays an inline conflict message without overwriting existing assignments.
struct HotKeyRecorderView: View {
    let label: String
    let slot: HotKeySlot
    @Binding var hotKey: CustomHotKey?
    let defaultHotKey: CustomHotKey?

    @State private var isRecording = false
    @State private var isHovering = false
    @State private var eventMonitor: Any?
    @State private var conflictMessage: String?
    @State private var conflictResetTask: Task<Void, Never>?

    init(
        label: String,
        slot: HotKeySlot,
        hotKey: Binding<CustomHotKey?>,
        defaultHotKey: CustomHotKey?
    ) {
        self.label = label
        self.slot = slot
        self._hotKey = hotKey
        self.defaultHotKey = defaultHotKey
    }

    init(
        label: String,
        slot: HotKeySlot,
        hotKey: Binding<CustomHotKey?>
    ) {
        self.init(label: label, slot: slot, hotKey: hotKey, defaultHotKey: slot.defaultHotKey)
    }

    /// Discrete keycap tokens for the current hotkey (e.g. ["⌘", "⇧", "N"])
    private var keyTokens: [String] {
        hotKey?.keyTokens ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 8) {
                Text(LocalizedStringKey(label))

                Spacer()

                // Reset button (only visible when a non-nil default exists and value differs)
                if !isRecording, let defaultHotKey, hotKey != defaultHotKey {
                    Button {
                        applyCandidateHotKey(defaultHotKey)
                    } label: {
                        Image(systemName: "arrow.counterclockwise")
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(.secondary)
                            .frame(width: 22, height: 22)
                            .background(
                                Circle()
                                    .fill(Color.primary.opacity(0.06))
                            )
                    }
                    .buttonStyle(.plain)
                    .help(String(localized: "Reset to Default"))
                }

                // Interactive recorder pill
                HStack(spacing: 5) {
                    if isRecording {
                        Circle()
                            .fill(Color.primary.opacity(0.75))
                            .frame(width: 5, height: 5)
                        Text(String(localized: "Press a key combination…"))
                            .font(.system(size: 11.5, weight: .medium))
                            .foregroundStyle(.primary)
                            .padding(.horizontal, 2)
                    } else if !keyTokens.isEmpty {
                        HStack(spacing: 3) {
                            ForEach(Array(keyTokens.enumerated()), id: \.offset) { _, token in
                                Text(token)
                                    .font(.system(size: 11.5, weight: .medium, design: .rounded))
                                    .foregroundStyle(.primary.opacity(0.88))
                                    .frame(minWidth: 19, minHeight: 19)
                                    .padding(.horizontal, token.count > 1 ? 5 : 2)
                                    .background(
                                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                            .fill(Color.primary.opacity(0.08))
                                    )
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 4.5, style: .continuous)
                                            .strokeBorder(Color.primary.opacity(0.12), lineWidth: 0.5)
                                    )
                            }
                        }

                        // Inline clear button
                        Button {
                            clearConflictNotice()
                            hotKey = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.system(size: 8.5, weight: .bold))
                                .foregroundStyle(.secondary)
                                .frame(width: 16, height: 16)
                                .background(
                                    Circle()
                                        .fill(Color.primary.opacity(0.06))
                                )
                        }
                        .buttonStyle(.plain)
                        .padding(.leading, 2)
                        .help(String(localized: "Clear"))
                    } else {
                        Text(String(localized: "Record"))
                            .font(.system(size: 11.5, weight: .regular))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                    }
                }
                .padding(.horizontal, 7)
                .padding(.vertical, 4)
                .frame(minHeight: 28)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color.primary.opacity(isRecording ? 0.09 : (isHovering ? 0.06 : 0.035)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(
                            conflictMessage != nil
                                ? Color.orange.opacity(0.72)
                                : Color.primary.opacity(isRecording ? 0.45 : (isHovering ? 0.22 : 0.12)),
                            lineWidth: isRecording || conflictMessage != nil ? 1.2 : 0.8
                        )
                )
                .contentShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .onTapGesture {
                    if isRecording {
                        stopRecording()
                    } else {
                        startRecording()
                    }
                }
                .onHover { hovering in
                    isHovering = hovering
                }
            }

            if let conflictMessage {
                Text(conflictMessage)
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .transition(.opacity)
            }
        }
        .onDisappear {
            conflictResetTask?.cancel()
            conflictResetTask = nil
            stopRecording()
        }
    }

    // MARK: - Recording & Validation

    private func startRecording() {
        clearConflictNotice()
        HotKeyManager.shared.reRegister(enabled: false)

        isRecording = true
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown]) { event in
            handleKeyEvent(event)
            return nil
        }
    }

    private func stopRecording() {
        guard isRecording || eventMonitor != nil else { return }
        isRecording = false
        if let monitor = eventMonitor {
            NSEvent.removeMonitor(monitor)
            eventMonitor = nil
        }
        HotKeyManager.shared.reRegister(enabled: true)
    }

    private func handleKeyEvent(_ event: NSEvent) {
        if event.keyCode == UInt16(kVK_Escape) {
            stopRecording()
            return
        }

        let carbonModifiers = cocoaToCarbonModifiers(event.modifierFlags)
        guard carbonModifiers != 0 else { return }

        let newHotKey = CustomHotKey(
            keyCode: UInt32(event.keyCode),
            modifiers: carbonModifiers
        )
        guard newHotKey.isValid else { return }

        stopRecording()
        applyCandidateHotKey(newHotKey)
    }

    private func applyCandidateHotKey(_ candidate: CustomHotKey) {
        if candidate == hotKey {
            clearConflictNotice()
            return
        }

        if let conflicting = SettingsManager.shared.conflictingSlot(for: candidate, excluding: slot) {
            NSSound.beep()
            showConflictNotice(
                String(
                    format: String(localized: "Shortcut %@ is already used by \"%@\"."),
                    candidate.displayName,
                    conflicting.localizedTitle
                )
            )
            return
        }

        clearConflictNotice()
        hotKey = candidate
    }

    private func showConflictNotice(_ message: String) {
        conflictResetTask?.cancel()
        withAnimation(.easeInOut(duration: 0.15)) {
            conflictMessage = message
        }
        conflictResetTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(3.5))
            guard !Task.isCancelled else { return }
            withAnimation(.easeInOut(duration: 0.18)) {
                conflictMessage = nil
            }
        }
    }

    private func clearConflictNotice() {
        conflictResetTask?.cancel()
        conflictResetTask = nil
        conflictMessage = nil
    }

    private func cocoaToCarbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
        var carbon: UInt32 = 0
        if flags.contains(.control) { carbon |= UInt32(controlKey) }
        if flags.contains(.option)  { carbon |= UInt32(optionKey) }
        if flags.contains(.shift)   { carbon |= UInt32(shiftKey) }
        if flags.contains(.command) { carbon |= UInt32(cmdKey) }
        return carbon
    }
}
