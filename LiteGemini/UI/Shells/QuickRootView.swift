import SwiftUI

// MARK: - QuickRootView

/// Top-level SwiftUI container hosted inside `QuickFloatingPanel`.
///
/// Preserves a constant SwiftUI structural path for `surface(isExpanded)` across
/// `.barOnly → .expanded` expansion so AppKit's `NSTextView` composer is never unmounted
/// or unfocused on first prompt submission (`§2.3.2 #3`).
struct QuickRootView<Surface: View>: View {

    /// Corner radius applied to Quick Mode's `.expanded` Liquid Glass mini-window.
    static var expandedCornerRadius: CGFloat { LiquidGlassMetrics.quickExpandedCornerRadius }

    @ObservedObject var controller: QuickWorkspaceController
    @ObservedObject var presentation: QuickPanelPresentation
    let onClose: () -> Void
    let onMinimize: () -> Void
    let onZoom: () -> Void
    let onSignIn: () -> Void
    let onSwitchToWebMode: () -> Void
    let onVerifyChallenge: ((ChallengeBannerState) -> Void)?
    let onBarHeightChanged: ((CGFloat) -> Void)?
    @ViewBuilder let surface: (_ isExpanded: Bool) -> Surface

    init(
        controller: QuickWorkspaceController,
        presentation: QuickPanelPresentation,
        onClose: (() -> Void)? = nil,
        onMinimize: @escaping () -> Void = {},
        onZoom: @escaping () -> Void = {},
        onSignIn: @escaping () -> Void = {},
        onSwitchToWebMode: @escaping () -> Void = {},
        onVerifyChallenge: ((ChallengeBannerState) -> Void)? = nil,
        onBarHeightChanged: ((CGFloat) -> Void)? = nil,
        @ViewBuilder surface: @escaping (_ isExpanded: Bool) -> Surface
    ) {
        self._controller = ObservedObject(wrappedValue: controller)
        self._presentation = ObservedObject(wrappedValue: presentation)
        self.onClose = onClose ?? {
            Task { @MainActor in
                await controller.closeQuickWindow()
            }
        }
        self.onMinimize = onMinimize
        self.onZoom = onZoom
        self.onSignIn = onSignIn
        self.onSwitchToWebMode = onSwitchToWebMode
        self.onVerifyChallenge = onVerifyChallenge
        self.onBarHeightChanged = onBarHeightChanged
        self.surface = surface
    }

    /// Follows `presentation`, not `controller.phase`, so the layout changes in step with the panel.
    private var isExpanded: Bool {
        presentation.isExpanded
    }

    var body: some View {
        ZStack(alignment: .bottom) {
            if controller.authState == .signedOut {
                signedOutGate
            } else {
                activeSurfaceContainer
            }
        }
        .frame(maxWidth: .infinity, maxHeight: isExpanded || controller.authState == .signedOut ? .infinity : nil, alignment: .bottom)
        .background(Color.clear)
        // The panel reveals the phase change itself (QuickPanelController). The first send also flips
        // `isStreaming`, whose `.animation` in the composer would otherwise turn the composer's move
        // from the bar into the mini-window into a slide across the window.
        .transaction(value: isExpanded) { transaction in
            transaction.animation = nil
            transaction.disablesAnimations = true
        }
        .environment(\.controlActiveState, .key)
    }

    // MARK: - Active Surface

    private var activeSurfaceContainer: some View {
        let expandedShape = RoundedRectangle(cornerRadius: Self.expandedCornerRadius, style: .continuous)

        return surface(isExpanded)
            .environment(
                \.quickModeChallengeHandlers,
                QuickModeChallengeHandlers(
                    onVerifyChallenge: { banner in
                        if let onVerifyChallenge {
                            onVerifyChallenge(banner)
                        } else {
                            onSignIn()
                        }
                    },
                    onSwitchToWebMode: onSwitchToWebMode
                )
            )
            .frame(maxWidth: .infinity, maxHeight: isExpanded ? .infinity : nil, alignment: .bottom)
            .padding(isExpanded ? 0 : QuickPanelLayout.barShadowInset)
            .background {
                if isExpanded {
                    WindowBackdropView()
                        .clipShape(expandedShape)
                } else {
                    QuickBarShadow()
                        .padding(QuickPanelLayout.barShadowInset)
                }
            }
            .overlay {
                if isExpanded {
                    SpecularGlassRim(shape: expandedShape)
                }
            }
            .clipShape(
                RoundedRectangle(
                    cornerRadius: isExpanded ? Self.expandedCornerRadius : 0,
                    style: .continuous
                )
            )
            .background(
                GeometryReader { geometry in
                    Color.clear
                        .preference(key: QuickBarIntrinsicHeightPreferenceKey.self, value: geometry.size.height)
                }
            )
            .onPreferenceChange(QuickBarIntrinsicHeightPreferenceKey.self) { height in
                guard !isExpanded, let height, height > 0 else {
                    return
                }
                onBarHeightChanged?(height)
            }
    }

    // MARK: - Signed-Out Gate

    private var signedOutGate: some View {
        let expandedShape = RoundedRectangle(cornerRadius: Self.expandedCornerRadius, style: .continuous)

        return VStack(spacing: 0) {
            QuickMiniTopBarView(
                onClose: onClose,
                onMinimize: onMinimize,
                onZoom: onZoom,
                onNewQuickChat: {},
                showsNewQuickChatButton: false
            )

            Spacer(minLength: 4)

            NativeWelcomeView(
                onSignIn: onSignIn,
                onSwitchToWebMode: onSwitchToWebMode
            )

            Spacer(minLength: 16)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            WindowBackdropView()
                .clipShape(expandedShape)
        }
        .overlay {
            SpecularGlassRim(shape: expandedShape)
        }
        .clipShape(expandedShape)
    }
}

// MARK: - QuickBarShadow

/// Drop shadow under the `.barOnly` composer pill, drawn by SwiftUI inside the panel's transparent
/// margin (`QuickPanelLayout.barShadowInset`).
///
/// The bar can't use the window shadow: the window server traces it from the content's alpha, which
/// includes the glass's own faint shadow, so it drew a misshapen dark ring. This one follows the
/// pill's rounded shape and fades out before the window edge, so it never ends in a hard edge. The
/// pill's interior is cut out of it, so the translucent glass isn't darkened from behind.
private struct QuickBarShadow: View {

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let isDark = colorScheme == .dark
        let shape = RoundedRectangle(cornerRadius: LiquidGlassMetrics.composerOuterCornerRadius, style: .continuous)

        // Radius 14 / y 6 reaches ~27pt below the pill, inside the 32pt margin.
        shape
            .fill(Color.black)
            .shadow(color: .black.opacity(isDark ? 0.5 : 0.16), radius: 14, x: 0, y: 6)
            .shadow(color: .black.opacity(isDark ? 0.35 : 0.1), radius: 2, x: 0, y: 1)
            .mask {
                PillCutout(cornerRadius: LiquidGlassMetrics.composerOuterCornerRadius)
                    .fill(style: FillStyle(eoFill: true))
            }
            .allowsHitTesting(false)
    }
}

/// Everything around a rounded rectangle, out to `margin` beyond it, for masking out the pill's
/// interior. The hole is 0.5pt larger than the pill so no fill shows under the glass's rim.
nonisolated private struct PillCutout: Shape {

    let cornerRadius: CGFloat
    var margin: CGFloat = QuickPanelLayout.barShadowInset

    func path(in rect: CGRect) -> Path {
        var path = Path(rect.insetBy(dx: -margin, dy: -margin))
        path.addRoundedRect(
            in: rect.insetBy(dx: -0.5, dy: -0.5),
            cornerSize: CGSize(width: cornerRadius + 0.5, height: cornerRadius + 0.5),
            style: .continuous
        )
        return path
    }
}

// MARK: - QuickWorkspaceController + SwiftUI Binding

extension QuickWorkspaceController {

    /// Two-way SwiftUI `Binding<Bool>` driving Quick Mode's persisted `Temp` switch inside
    /// `ModelPickerPopover` (`§2.3.2 #5`).
    var temporaryChatBinding: Binding<Bool> {
        Binding(
            get: { [weak self] in
                self?.isTemporaryChatPreference ?? false
            },
            set: { [weak self] newValue in
                guard let controller = self else {
                    return
                }
                controller.persistTemporaryChatPreferenceImmediately(newValue)
                Task { @MainActor [weak controller] in
                    await controller?.setQuickModeTemporaryChat(newValue)
                }
            }
        )
    }
}

// MARK: - QuickBarIntrinsicHeightPreferenceKey

private nonisolated struct QuickBarIntrinsicHeightPreferenceKey: PreferenceKey {
    static let defaultValue: CGFloat? = nil

    static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) {
        if let next = nextValue() {
            value = next
        }
    }
}

#Preview {
    let controller = QuickWorkspaceController(transportFactory: { NoopChatTransport() })
    QuickRootView(controller: controller, presentation: QuickPanelPresentation(isExpanded: false)) { isExpanded in
        VStack(spacing: 0) {
            if isExpanded {
                QuickMiniTopBarView(
                    onClose: {},
                    onMinimize: {},
                    onZoom: {},
                    onNewQuickChat: {}
                )
                Spacer()
            }
            Text("Ask anything…")
                .font(.system(size: 13.5))
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.horizontal, 16)
                .frame(height: 52)
                .glassCapsule()
                .padding(QuickPanelLayout.barShadowInset)
        }
    }
    .frame(width: QuickPanelLayout.barPanelWidth)
}
