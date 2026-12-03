import Foundation

/// Owns one lazily created `ChatTransport` for a secondary chat surface (the `Btw` side panel,
/// Quick Mode) and releases it once that surface has stayed idle for a while.
///
/// Each production transport is a `GeminiSessionEngine` that keeps a full gemini.google.com page
/// alive in its own WebContent process (several hundred MB after a day of use). Surfaces that are
/// only summoned now and then should not pin that page for the rest of the app's lifetime, so
/// they hold their transport through this slot instead of a plain stored property.
///
/// The slot only manages *when* the transport exists. What a surface must reset when its page
/// goes away (bootstrap flags, sessions bound to the old transport) goes in `willRelease`, and
/// the owner of the hidden `WKWebView` host unmounts it from `onRelease`.
@MainActor
final class IdleReleasingTransportSlot {

    private let makeTransport: () -> any ChatTransport
    private let onRelease: ((any ChatTransport) -> Void)?
    private var releaseTask: Task<Void, Never>?

    /// The live transport, or `nil` before first use and after a release.
    private(set) var transport: (any ChatTransport)?

    /// Runs right before every release (scheduled or immediate) while `transport` is still set,
    /// so the surface can drop state that only makes sense on the page being released.
    var willRelease: (() -> Void)?

    /// Whether an idle release is currently scheduled.
    var hasScheduledRelease: Bool {
        releaseTask != nil
    }

    init(
        makeTransport: @escaping () -> any ChatTransport,
        onRelease: ((any ChatTransport) -> Void)? = nil
    ) {
        self.makeTransport = makeTransport
        self.onRelease = onRelease
    }

    isolated deinit {
        releaseTask?.cancel()
        if let transport {
            transport.onEvent = nil
            onRelease?(transport)
        }
    }

    /// Returns the live transport, creating it on first use (or first use after a release).
    /// `isNew` tells the caller to wire `onEvent` and bootstrap the fresh page.
    /// Any scheduled release is cancelled, since the surface is in use again.
    func acquire() -> (transport: any ChatTransport, isNew: Bool) {
        cancelScheduledRelease()
        if let transport {
            return (transport, false)
        }
        let created = makeTransport()
        transport = created
        return (created, true)
    }

    /// Releases the transport after `delay` unless `canRelease` says the surface is busy when the
    /// timer fires. Replaces any previously scheduled release. A `nil` delay means "never".
    func scheduleRelease(after delay: Duration?, when canRelease: @escaping () -> Bool = { true }) {
        cancelScheduledRelease()
        guard let delay, transport != nil else {
            return
        }
        releaseTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self else {
                return
            }
            self.releaseTask = nil
            guard canRelease() else {
                return
            }
            self.release()
        }
    }

    /// Cancels a pending idle release, if any.
    func cancelScheduledRelease() {
        releaseTask?.cancel()
        releaseTask = nil
    }

    /// Releases the transport now. With `stopStreamingFirst`, an in-flight stream is stopped on the
    /// old page before `onRelease` unmounts it, so Gemini is not left generating into a dead view.
    func release(stopStreamingFirst: Bool = false) {
        cancelScheduledRelease()
        guard let released = transport else {
            return
        }
        willRelease?()
        released.onEvent = nil
        transport = nil

        let onRelease = onRelease
        if stopStreamingFirst {
            Task { @MainActor in
                await released.stopStreaming()
                onRelease?(released)
            }
        } else {
            onRelease?(released)
        }
    }
}
