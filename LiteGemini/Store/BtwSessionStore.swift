import Foundation
import Observation
import os

// MARK: - BtwSessionStore

/// Isolated `@MainActor` state machine for the `Btw` ephemeral side-question panel.
///
/// Lazily spins up a dedicated temporary-chat `ChatTransport` on first question so main-window
/// conversations and in-flight streams are never navigated or mutated.
@MainActor
@Observable
final class BtwSessionStore {

    // MARK: - Nested Types

    /// Single user-question + assistant-response exchange inside the `Btw` side thread.
    nonisolated struct Entry: Identifiable, Equatable, Sendable {
        let id: UUID
        let userQuestion: String
        let quotes: [BtwQuoteItem]
        var assistantMarkdown: String
        var isStreaming: Bool
        var errorMessage: String?

        init(
            id: UUID = UUID(),
            userQuestion: String,
            quotes: [BtwQuoteItem] = [],
            assistantMarkdown: String = "",
            isStreaming: Bool = false,
            errorMessage: String? = nil
        ) {
            self.id = id
            self.userQuestion = userQuestion
            self.quotes = quotes
            self.assistantMarkdown = assistantMarkdown
            self.isStreaming = isStreaming
            self.errorMessage = errorMessage
        }
    }

    // MARK: - Constants

    static let maxStagedQuotes: Int = QuotedPassage.maxStagedCount
    static let defaultIdleTeardownInterval: Duration = .seconds(300)
    static let defaultStreamStartTimeout: Duration = .seconds(25)
    static let defaultStreamCoalesceInterval: Duration = ChatSessionStore.defaultStreamCoalesceInterval

    private static let logger = Logger(subsystem: "io.github.tdhsc.LiteGemini", category: "BtwSessionStore")

    private struct TurnDraftSnapshot {
        let inputText: String
        let stagedQuotes: [BtwQuoteItem]
    }

    private struct ActiveTurnContext {
        let generation: UInt64
        let entryId: UUID
        let draftSnapshot: TurnDraftSnapshot
        var receivedFirstDelta: Bool = false
        var pendingMarkdown: String?
    }

    private struct ActiveSummaryContext {
        let generation: UInt64
        var receivedFirstDelta: Bool = false
        var didTimeout: Bool = false
        var latestMarkdown: String = ""
    }

    // MARK: - Observable State

    var isPresented: Bool = false
    var entries: [Entry] = []
    var stagedQuotes: [BtwQuoteItem] = []
    var inputText: String = ""
    var isGenerating: Bool = false
    var isSummarizing: Bool = false
    var lastErrorMessage: String? = nil
    var challengeBanner: ChallengeBannerState? = nil
    var focusTrigger: Int = 0

    // MARK: - Computed Properties

    var hasEntries: Bool {
        !entries.isEmpty
    }

    var canSubmitInput: Bool {
        !isGenerating
            && !isSummarizing
            && !inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var canSendToMainChat: Bool {
        !isGenerating
            && !isSummarizing
            && entries.contains {
                !$0.assistantMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            }
    }

    // MARK: - Transport & Lifecycle Dependencies

    @ObservationIgnored private let makeEphemeralTransport: () -> any ChatTransport
    @ObservationIgnored private let onTearDownTransport: ((any ChatTransport) -> Void)?
    @ObservationIgnored private let authUserIndexProvider: (() -> Int?)?
    @ObservationIgnored private let modelIdProvider: (() -> String?)?
    @ObservationIgnored private let idleTeardownInterval: Duration
    @ObservationIgnored private let streamStartTimeout: Duration
    @ObservationIgnored private let streamCoalesceInterval: Duration

    @ObservationIgnored private var ephemeralTransport: (any ChatTransport)?
    @ObservationIgnored private var isTransportBootstrapped: Bool = false
    @ObservationIgnored private var hasPackedContextOnCurrentTransport: Bool = false
    @ObservationIgnored private var activeGeneration: UInt64 = 0
    @ObservationIgnored private var activeTurnContext: ActiveTurnContext?
    @ObservationIgnored private var activeSummaryContext: ActiveSummaryContext?
    @ObservationIgnored private var activeStreamTask: Task<Void, Never>?
    @ObservationIgnored private var activeSummarizeTask: Task<String, Error>?
    @ObservationIgnored private var activeTimeoutTask: Task<Void, Never>?
    @ObservationIgnored private var activeCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var idleTeardownTask: Task<Void, Never>?
    @ObservationIgnored private(set) var coalescedFlushCount: Int = 0

    // MARK: - Initialization

    init(
        makeEphemeralTransport: @escaping () -> any ChatTransport,
        onTearDownTransport: ((any ChatTransport) -> Void)? = nil,
        authUserIndexProvider: (() -> Int?)? = nil,
        modelIdProvider: (() -> String?)? = nil,
        idleTeardownInterval: Duration = BtwSessionStore.defaultIdleTeardownInterval,
        streamStartTimeout: Duration = BtwSessionStore.defaultStreamStartTimeout,
        streamCoalesceInterval: Duration = BtwSessionStore.defaultStreamCoalesceInterval
    ) {
        self.makeEphemeralTransport = makeEphemeralTransport
        self.onTearDownTransport = onTearDownTransport
        self.authUserIndexProvider = authUserIndexProvider
        self.modelIdProvider = modelIdProvider
        self.idleTeardownInterval = idleTeardownInterval
        self.streamStartTimeout = streamStartTimeout
        self.streamCoalesceInterval = streamCoalesceInterval
    }

    isolated deinit {
        activeStreamTask?.cancel()
        activeSummarizeTask?.cancel()
        activeTimeoutTask?.cancel()
        activeCoalesceTask?.cancel()
        idleTeardownTask?.cancel()
        if let transport = ephemeralTransport {
            transport.onEvent = nil
            ephemeralTransport = nil
            onTearDownTransport?(transport)
        }
    }

    // MARK: - Public Actions

    /// Presents the `Btw` panel, optionally staging a highlighted quote and/or immediately
    /// dispatching an initial side question (e.g. from `/btw <question>`).
    func open(
        with quote: BtwQuoteItem? = nil,
        initialQuestion: String? = nil,
        mainTurns: [ChatTurn]
    ) {
        idleTeardownTask?.cancel()
        idleTeardownTask = nil

        isPresented = true
        focusTrigger &+= 1
        lastErrorMessage = nil
        challengeBanner = nil

        if let quote {
            stageQuote(quote)
        }

        if let initialQuestion {
            let trimmed = initialQuestion.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                inputText = trimmed
                if !isGenerating && !isSummarizing {
                    sendCurrentInput(mainTurns: mainTurns)
                }
            }
        }
    }

    /// Stages a quoted passage for the next `Btw` turn, deduplicating identical `(turnId, quotedText)`
    /// entries and enforcing the 5-quote cap.
    @discardableResult
    func stageQuote(_ quote: BtwQuoteItem) -> Bool {
        QuotedPassage.appendUnique(quote, to: &stagedQuotes, maxCount: Self.maxStagedQuotes)
    }

    /// Removes a staged quote chip by identifier.
    func removeStagedQuote(id: UUID) {
        stagedQuotes.removeAll { $0.id == id }
    }

    /// Dispatches `inputText` (and any `stagedQuotes`) on the isolated temporary-chat transport,
    /// packing up to 10 turns / 16,000 chars of read-only main chat context on the first turn.
    func sendCurrentInput(mainTurns: [ChatTurn]) {
        guard !isGenerating, !isSummarizing else {
            return
        }

        let rawInput = inputText
        let trimmedQuestion = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedQuestion.isEmpty else {
            return
        }

        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        cancelActiveStreamTasks()

        let quotesForTurn = stagedQuotes
        let draftSnapshot = TurnDraftSnapshot(
            inputText: rawInput,
            stagedQuotes: quotesForTurn
        )
        stagedQuotes = []
        inputText = ""
        lastErrorMessage = nil
        challengeBanner = nil

        let entryId = UUID()
        let entry = Entry(
            id: entryId,
            userQuestion: trimmedQuestion,
            quotes: quotesForTurn,
            assistantMarkdown: "",
            isStreaming: true,
            errorMessage: nil
        )
        entries.append(entry)
        isGenerating = true

        activeGeneration &+= 1
        let generation = activeGeneration
        activeTurnContext = ActiveTurnContext(
            generation: generation,
            entryId: entryId,
            draftSnapshot: draftSnapshot
        )
        let isFirstTurn = !hasPackedContextOnCurrentTransport

        activeStreamTask = Task { @MainActor [weak self] in
            guard let self else {
                return
            }
            await self.performSendTurn(
                entryId: entryId,
                question: trimmedQuestion,
                quotes: quotesForTurn,
                isFirstTurn: isFirstTurn,
                mainTurns: mainTurns,
                generation: generation
            )
        }
    }

    /// Stops any active `Btw` stream or summarization without clearing prior turns.
    func stopGenerating() {
        guard isGenerating || isSummarizing else {
            return
        }

        let context = activeTurnContext
        activeGeneration &+= 1
        cancelActiveStreamTasks()
        activeTurnContext = nil
        activeSummaryContext = nil
        isGenerating = false
        isSummarizing = false

        if let context {
            if !context.receivedFirstDelta {
                rollbackPreDeltaTurn(context)
            } else {
                flushAndFinishEntry(context, errorMessage: nil)
            }
        } else {
            for idx in entries.indices where entries[idx].isStreaming {
                entries[idx].isStreaming = false
            }
        }

        if let transport = ephemeralTransport {
            Task { @MainActor in
                await transport.stopStreaming()
            }
        }
    }

    /// Requests a 2–5 bullet summary of the `Btw` side thread from the isolated ephemeral session
    /// and returns `"Notes from Btw:\n..."` ready to insert into the main composer.
    func summarizeForMainChat() async -> String? {
        guard !isGenerating, !isSummarizing, canSendToMainChat else {
            return nil
        }

        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        isSummarizing = true
        lastErrorMessage = nil
        challengeBanner = nil

        activeGeneration &+= 1
        let generation = activeGeneration
        activeSummaryContext = ActiveSummaryContext(generation: generation)

        defer {
            if activeSummaryContext?.generation == generation {
                activeTimeoutTask?.cancel()
                activeTimeoutTask = nil
                activeSummarizeTask?.cancel()
                activeSummarizeTask = nil
                activeSummaryContext = nil
                isSummarizing = false
            }
        }

        do {
            let transport = try await ensureEphemeralTransportReady(generation: generation)
            guard activeGeneration == generation, !Task.isCancelled else {
                return nil
            }

            let prompt = BtwPromptBuilder.buildSummarizePrompt()
            let stream = transport.sendPrompt(
                text: prompt,
                attachments: [],
                modelId: modelIdProvider?(),
                isTemporaryChat: true
            )

            scheduleSummarizeStartTimeout(generation: generation, transport: transport)

            let summarizeTask = Task<String, Error> { @MainActor [weak self] in
                var latestMarkdown = ""
                for try await delta in stream {
                    guard let self, self.activeGeneration == generation, !Task.isCancelled else {
                        await transport.stopStreaming()
                        throw ChatTransportError.cancelled
                    }
                    if self.activeSummaryContext?.generation == generation,
                       self.activeSummaryContext?.receivedFirstDelta == false {
                        self.activeSummaryContext?.receivedFirstDelta = true
                        self.activeTimeoutTask?.cancel()
                        self.activeTimeoutTask = nil
                    }
                    if !delta.markdownSnapshot.isEmpty {
                        latestMarkdown = delta.markdownSnapshot
                        if self.activeSummaryContext?.generation == generation {
                            self.activeSummaryContext?.latestMarkdown = delta.markdownSnapshot
                        }
                    }
                }
                return latestMarkdown
            }
            activeSummarizeTask = summarizeTask

            let latestMarkdown = try await summarizeTask.value

            if activeSummaryContext?.generation == generation,
               activeSummaryContext?.didTimeout == true {
                lastErrorMessage = String(localized: "Gemini did not respond in time.")
                return nil
            }

            guard activeGeneration == generation, !Task.isCancelled else {
                return nil
            }

            let formatted = BtwPromptBuilder.formatNotesForMainChat(latestMarkdown)
            if formatted.isEmpty {
                lastErrorMessage = String(localized: "Unable to summarize this side thread.")
                return nil
            }
            return formatted
        } catch {
            if activeSummaryContext?.generation == generation,
               activeSummaryContext?.didTimeout == true {
                lastErrorMessage = String(localized: "Gemini did not respond in time.")
                return nil
            }
            guard activeGeneration == generation else {
                return nil
            }
            if activeSummaryContext?.generation == generation,
               activeSummaryContext?.receivedFirstDelta == true,
               Self.isRawAbortError(error) {
                let recovered = BtwPromptBuilder.formatNotesForMainChat(activeSummaryContext?.latestMarkdown ?? "")
                return recovered.isEmpty ? nil : recovered
            }
            switch ChatTransportError.classify(error) {
            case .ignored:
                return nil
            case .signedOut:
                lastErrorMessage = ChatTransportError.notSignedIn.errorDescription
                return nil
            case .challenge(let banner):
                challengeBanner = banner
                lastErrorMessage = banner.message
                return nil
            case .message(let message):
                lastErrorMessage = message
                return nil
            }
        }
    }

    /// Resets all `Btw` conversation entries, staged quotes, input text, and tears down the
    /// ephemeral transport so subsequent questions begin with a clean temporary session.
    func clear() {
        let wasActive = isGenerating || isSummarizing
        activeGeneration &+= 1
        cancelActiveStreamTasks()
        idleTeardownTask?.cancel()
        idleTeardownTask = nil
        activeTurnContext = nil
        activeSummaryContext = nil

        entries = []
        stagedQuotes = []
        inputText = ""
        isGenerating = false
        isSummarizing = false
        lastErrorMessage = nil
        challengeBanner = nil

        tearDownEphemeralTransport(stopStreamingFirst: wasActive)
    }

    /// Hides the `Btw` panel, stops any in-flight stream, and schedules ephemeral transport teardown
    /// (immediately if no thread exists, or after the idle timeout otherwise).
    func close() {
        isPresented = false

        let wasActive = isGenerating || isSummarizing
        if wasActive {
            let turnContext = activeTurnContext
            activeGeneration &+= 1
            cancelActiveStreamTasks()
            activeTurnContext = nil
            activeSummaryContext = nil
            isGenerating = false
            isSummarizing = false

            if let turnContext {
                if !turnContext.receivedFirstDelta {
                    rollbackPreDeltaTurn(turnContext)
                } else {
                    flushAndFinishEntry(turnContext, errorMessage: nil)
                }
            } else {
                for idx in entries.indices where entries[idx].isStreaming {
                    entries[idx].isStreaming = false
                }
            }
        } else {
            cancelActiveStreamTasks()
        }

        idleTeardownTask?.cancel()
        idleTeardownTask = nil

        if entries.isEmpty {
            tearDownEphemeralTransport(stopStreamingFirst: wasActive)
            return
        }

        if wasActive, let transport = ephemeralTransport {
            Task { @MainActor in
                await transport.stopStreaming()
            }
        }

        let interval = idleTeardownInterval
        idleTeardownTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: interval)
            } catch {
                return
            }
            guard let self, !self.isPresented, !self.isGenerating, !self.isSummarizing else {
                return
            }
            self.tearDownEphemeralTransport()
        }
    }

    // MARK: - Private Execution Helpers

    private func performSendTurn(
        entryId: UUID,
        question: String,
        quotes: [BtwQuoteItem],
        isFirstTurn: Bool,
        mainTurns: [ChatTurn],
        generation: UInt64
    ) async {
        do {
            let transport = try await ensureEphemeralTransportReady(generation: generation)
            guard activeGeneration == generation, !Task.isCancelled else {
                return
            }

            let focusedTurnId = quotes.first(where: { $0.turnId != nil })?.turnId
            let background = isFirstTurn
                ? BtwPromptBuilder.packMainChatBackground(turns: mainTurns, focusedTurnId: focusedTurnId)
                : ""
            let payload = BtwPromptBuilder.buildPromptPayload(
                userQuestion: question,
                quotes: quotes,
                isFirstTurn: isFirstTurn,
                mainChatBackground: background
            )

            let stream = transport.sendPrompt(
                text: payload,
                attachments: [],
                modelId: modelIdProvider?(),
                isTemporaryChat: true
            )

            scheduleStreamStartTimeout(
                entryId: entryId,
                generation: generation,
                transport: transport
            )

            for try await delta in stream {
                guard activeGeneration == generation, !Task.isCancelled else {
                    await transport.stopStreaming()
                    return
                }

                let isFirstDelta = !(activeTurnContext?.receivedFirstDelta ?? false)
                if isFirstDelta {
                    activeTurnContext?.receivedFirstDelta = true
                    activeTimeoutTask?.cancel()
                    activeTimeoutTask = nil
                }

                if !delta.markdownSnapshot.isEmpty {
                    enqueueStreamingMarkdown(
                        delta.markdownSnapshot,
                        for: entryId,
                        generation: generation,
                        flushImmediately: isFirstDelta || delta.isFinal || streamCoalesceInterval == .zero
                    )
                }
            }

            activeTimeoutTask?.cancel()
            activeTimeoutTask = nil
            activeCoalesceTask?.cancel()
            activeCoalesceTask = nil

            guard activeGeneration == generation, !Task.isCancelled else {
                return
            }

            let context = activeTurnContext
            activeTurnContext = nil
            isGenerating = false
            activeStreamTask = nil

            guard let context, context.receivedFirstDelta else {
                if let context {
                    rollbackPreDeltaTurn(context)
                }
                lastErrorMessage = String(localized: "Gemini returned an empty response.")
                return
            }

            flushAndFinishEntry(context, errorMessage: nil)
            hasPackedContextOnCurrentTransport = true

            if let finalEntry = entries.first(where: { $0.id == entryId }),
               finalEntry.assistantMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                let message = String(localized: "Gemini returned an empty response.")
                updateEntry(id: entryId) { entry in
                    entry.errorMessage = message
                }
                lastErrorMessage = message
            }
        } catch {
            guard activeGeneration == generation else {
                return
            }
            activeTimeoutTask?.cancel()
            activeTimeoutTask = nil
            activeCoalesceTask?.cancel()
            activeCoalesceTask = nil

            let context = activeTurnContext
            activeTurnContext = nil
            isGenerating = false
            activeStreamTask = nil

            if let context, context.receivedFirstDelta, Self.isRawAbortError(error) {
                flushAndFinishEntry(context, errorMessage: nil)
                if let finalEntry = entries.first(where: { $0.id == context.entryId }),
                   !finalEntry.assistantMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    hasPackedContextOnCurrentTransport = true
                }
                return
            }

            switch ChatTransportError.classify(error) {
            case .ignored:
                if let context {
                    if !context.receivedFirstDelta {
                        rollbackPreDeltaTurn(context)
                    } else {
                        flushAndFinishEntry(context, errorMessage: nil)
                    }
                }

            case .signedOut:
                let message = ChatTransportError.notSignedIn.errorDescription
                finishFailedTurn(context: context, message: message)

            case .challenge(let banner):
                challengeBanner = banner
                finishFailedTurn(context: context, message: banner.message)

            case .message(let message):
                finishFailedTurn(context: context, message: message)
            }
        }
    }

    private func handleTransportEvent(_ event: ChatTransportEvent) {
        switch event {
        case .challengeEncountered(let banner):
            haltActiveOperationsForChallenge(banner)
        case .challengeCleared:
            if let existing = challengeBanner, lastErrorMessage == existing.message {
                lastErrorMessage = nil
            }
            challengeBanner = nil
        case .authStateChanged,
             .recentConversationsUpdated,
             .conversationSynced,
             .artifactsEnriched,
             .conversationNotFound,
             .modelsUpdated,
             .temporaryChatStateChanged:
            break
        }
    }

    private func haltActiveOperationsForChallenge(_ banner: ChallengeBannerState) {
        let wasActive = isGenerating || isSummarizing
        if wasActive {
            let turnContext = activeTurnContext
            activeGeneration &+= 1
            cancelActiveStreamTasks()
            activeTurnContext = nil
            activeSummaryContext = nil
            isGenerating = false
            isSummarizing = false

            if let turnContext {
                if !turnContext.receivedFirstDelta {
                    rollbackPreDeltaTurn(turnContext)
                } else {
                    flushAndFinishEntry(turnContext, errorMessage: banner.message)
                }
            }

            if let transport = ephemeralTransport {
                Task { @MainActor in
                    await transport.stopStreaming()
                }
            }
        }

        challengeBanner = banner
        lastErrorMessage = banner.message
    }

    private func ensureEphemeralTransportReady(generation: UInt64) async throws -> any ChatTransport {
        if let existing = ephemeralTransport, isTransportBootstrapped {
            return existing
        }

        let transport: any ChatTransport
        if let existing = ephemeralTransport {
            transport = existing
        } else {
            let created = makeEphemeralTransport()
            created.onEvent = { [weak self] event in
                self?.handleTransportEvent(event)
            }
            ephemeralTransport = created
            transport = created
        }

        do {
            let homeResult = try await transport.loadHome(
                authUser: authUserIndexProvider?(),
                temporaryChat: true
            )
            guard activeGeneration == generation, !Task.isCancelled else {
                throw ChatTransportError.cancelled
            }

            if homeResult.isTemporaryChat {
                try? await transport.setTemporaryChat(true)
            } else {
                try await transport.setTemporaryChat(true)
            }

            guard activeGeneration == generation, !Task.isCancelled else {
                throw ChatTransportError.cancelled
            }

            isTransportBootstrapped = true
            return transport
        } catch {
            Self.logger.error("Failed to bootstrap Btw ephemeral transport: \(error.localizedDescription, privacy: .public)")
            if ephemeralTransport === transport {
                tearDownEphemeralTransport()
            }
            throw error
        }
    }

    private func scheduleStreamStartTimeout(
        entryId: UUID,
        generation: UInt64,
        transport: any ChatTransport
    ) {
        activeTimeoutTask?.cancel()
        let timeout = streamStartTimeout
        activeTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self,
                  self.activeGeneration == generation,
                  self.isGenerating,
                  let context = self.activeTurnContext,
                  context.generation == generation,
                  context.entryId == entryId,
                  !context.receivedFirstDelta else {
                return
            }
            Self.logger.error("Btw stream start timed out before first delta; restoring draft")
            self.activeGeneration &+= 1
            self.cancelActiveStreamTasks()
            self.activeTurnContext = nil
            self.rollbackPreDeltaTurn(context)

            self.lastErrorMessage = ChatTransportError.streamStartTimeout.errorDescription
                ?? String(localized: "Gemini did not respond in time.")
            self.isGenerating = false

            await transport.stopStreaming()
        }
    }

    private func scheduleSummarizeStartTimeout(
        generation: UInt64,
        transport: any ChatTransport
    ) {
        activeTimeoutTask?.cancel()
        let timeout = streamStartTimeout
        activeTimeoutTask = Task { @MainActor [weak self] in
            do {
                try await Task.sleep(for: timeout)
            } catch {
                return
            }
            guard let self,
                  self.activeGeneration == generation,
                  self.isSummarizing,
                  let summary = self.activeSummaryContext,
                  summary.generation == generation,
                  !summary.receivedFirstDelta else {
                return
            }
            Self.logger.error("Btw summarize stream timed out before first delta")
            self.activeSummaryContext?.didTimeout = true
            self.activeTimeoutTask = nil
            self.activeSummarizeTask?.cancel()
            await transport.stopStreaming()
        }
    }

    private func enqueueStreamingMarkdown(
        _ markdown: String,
        for entryId: UUID,
        generation: UInt64,
        flushImmediately: Bool
    ) {
        guard activeTurnContext?.generation == generation else {
            return
        }
        activeTurnContext?.pendingMarkdown = markdown

        if flushImmediately {
            activeCoalesceTask?.cancel()
            activeCoalesceTask = nil
            flushPendingMarkdown(for: entryId, generation: generation)
        } else if activeCoalesceTask == nil {
            let interval = streamCoalesceInterval
            activeCoalesceTask = Task { @MainActor [weak self] in
                do {
                    try await Task.sleep(for: interval)
                } catch {
                    return
                }
                guard let self, self.activeGeneration == generation else {
                    return
                }
                self.activeCoalesceTask = nil
                self.flushPendingMarkdown(for: entryId, generation: generation)
            }
        }
    }

    private func flushPendingMarkdown(for entryId: UUID, generation: UInt64) {
        guard activeTurnContext?.generation == generation,
              let markdown = activeTurnContext?.pendingMarkdown else {
            return
        }
        activeTurnContext?.pendingMarkdown = nil
        updateEntry(id: entryId) { entry in
            entry.assistantMarkdown = markdown
        }
        coalescedFlushCount += 1
    }

    private func finishFailedTurn(context: ActiveTurnContext?, message: String?) {
        if let context {
            if !context.receivedFirstDelta {
                rollbackPreDeltaTurn(context)
            } else {
                flushAndFinishEntry(context, errorMessage: message)
            }
        }
        if let message {
            lastErrorMessage = message
        }
    }

    private func flushAndFinishEntry(_ context: ActiveTurnContext, errorMessage: String?) {
        var didFlush = false
        updateEntry(id: context.entryId) { entry in
            if let pending = context.pendingMarkdown {
                entry.assistantMarkdown = pending
                didFlush = true
            }
            entry.isStreaming = false
            if let errorMessage {
                entry.errorMessage = errorMessage
            }
        }
        if didFlush {
            coalescedFlushCount += 1
        }
    }

    private func rollbackPreDeltaTurn(_ context: ActiveTurnContext) {
        entries.removeAll { $0.id == context.entryId }
        if inputText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            inputText = context.draftSnapshot.inputText
        }
        if !context.draftSnapshot.stagedQuotes.isEmpty {
            if stagedQuotes.isEmpty {
                stagedQuotes = context.draftSnapshot.stagedQuotes
            } else {
                var restored = context.draftSnapshot.stagedQuotes
                for quote in stagedQuotes {
                    QuotedPassage.appendUnique(quote, to: &restored, maxCount: Self.maxStagedQuotes)
                }
                stagedQuotes = restored
            }
        }
    }

    private func cancelActiveStreamTasks() {
        activeStreamTask?.cancel()
        activeStreamTask = nil
        activeSummarizeTask?.cancel()
        activeSummarizeTask = nil
        activeTimeoutTask?.cancel()
        activeTimeoutTask = nil
        activeCoalesceTask?.cancel()
        activeCoalesceTask = nil
    }

    private func tearDownEphemeralTransport(stopStreamingFirst: Bool = false) {
        isTransportBootstrapped = false
        hasPackedContextOnCurrentTransport = false
        guard let transport = ephemeralTransport else {
            return
        }
        transport.onEvent = nil
        ephemeralTransport = nil
        let teardown = onTearDownTransport
        if stopStreamingFirst {
            Task { @MainActor in
                await transport.stopStreaming()
                teardown?(transport)
            }
        } else {
            teardown?(transport)
        }
    }

    private func updateEntry(id: UUID, mutate: (inout Entry) -> Void) {
        guard let index = entries.firstIndex(where: { $0.id == id }) else {
            return
        }
        mutate(&entries[index])
    }

    private nonisolated static func isRawAbortError(_ error: any Error) -> Bool {
        if case ChatTransportError.networkError(let message) = error {
            return isRawAbortMessage(message)
        }
        return isRawAbortMessage(error.localizedDescription)
    }

    private nonisolated static func isRawAbortMessage(_ rawMessage: String) -> Bool {
        let trimmed = rawMessage.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.caseInsensitiveCompare("abort") == .orderedSame
            || trimmed.localizedCaseInsensitiveContains("aborterror")
    }
}
