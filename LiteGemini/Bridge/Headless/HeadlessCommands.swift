#if LG_HEADLESS_CLI
import Combine
import Foundation
import WebKit

// MARK: - HeadlessCommandDispatcher

/// Maps protocol commands onto the store methods the UI calls. Raw transport calls appear only
/// where no store method exists (`tts` goes through `ChatSessionStore.synthesizeSpeechChunk`,
/// `export` through `ConversationDocumentExporter`'s pure formatters because the store methods open
/// save panels).
@MainActor
final class HeadlessCommandDispatcher {

    /// Commands that may run while a long streaming command is still in flight (for example
    /// `stop` during a `"wait": "none"` send). Everything else queues behind it.
    static let interleavableCommands: Set<String> = ["state", "stop", "wait", "diagnose", "models"]

    let world: HeadlessWorld
    let projector: HeadlessStateProjector

    /// Receives event lines (`{"event": "delta", ...}`) emitted while a command runs.
    var emitEvent: (SmokeJSON) -> Void = { _ in }

    private(set) var isBooted = false
    /// Everything this run created on the account. Commands that change a saved chat only act on
    /// conversations recorded here, never on the owner's existing conversations.
    let ledger: SideEffectLedger

    var session: ChatSessionStore { world.session }
    var workspace: MainWorkspaceStore { world.workspace }

    init(world: HeadlessWorld, ledger: SideEffectLedger) {
        self.world = world
        self.ledger = ledger
        self.projector = HeadlessStateProjector(world: world)
        HeadlessStateProjector.chatActionAvailabilityHook = { world in
            Self.encodeAvailability(world.session.actionAvailability(surface: world.uiSurface))
        }
        // A branch creates a saved conversation on the account the moment the transport returns its
        // ID. Record it before the store navigates there, so even a failed navigation leaves a trace.
        let original = session.onBranchedConversationCreated
        session.onBranchedConversationCreated = { [weak self] newConversationId in
            if let self {
                self.ledger.recordConversation(newConversationId, parentId: self.session.conversationId, source: "branch")
            }
            await original?(newConversationId)
        }
    }

    private static func encodeAvailability(_ availability: ChatActionAvailability) -> SmokeJSON {
        guard let data = try? JSONEncoder().encode(availability),
              let object = try? JSONSerialization.jsonObject(with: data) else {
            return .null
        }
        return SmokeJSON.fromAny(object)
    }

    private func applySurface(_ args: HeadlessArgs) throws {
        guard args.has("surface") || args.has("compactWidth") else { return }
        var surface = world.uiSurface
        if let name = try args.string("surface") {
            switch name {
            case "main": surface = .main
            case "quick": surface = .quick
            default: throw HeadlessError(.invalidArgs, "'surface' must be \"main\" or \"quick\".")
            }
        }
        if let compact = try args.bool("compactWidth") {
            surface.isCompactWidth = compact
        }
        world.uiSurface = surface
    }

    // MARK: Dispatch

    func execute(_ request: HeadlessRequest) async throws -> SmokeJSON {
        let args = request.args
        switch request.cmd {
        case "boot": return try await boot(args)
        case "state":
            try applySurface(args)
            return .object([:])  // the response's `state` field is the payload
        case "new_chat": return try await newChat(args)
        case "set_temporary": return try await setTemporary(args)
        case "models": return try models()
        case "select_model": return try await selectModel(args)
        case "send": return try await send(request)
        case "stop": return await stop()
        case "regenerate": return try await regenerate(request)
        case "edit": return try await edit(request)
        case "edit_begin": return try editBegin()
        case "edit_cancel": return try await editCancel()
        case "inspect_turn": return try inspectTurn(args)
        case "wire_dump": return try wireDump(args)
        case "js": return try await javaScript(args)
        case "recent": return try await recent(args)
        case "open": return try await open(args)
        case "search": return try await search(args)
        case "wait": return try await waitCommand(args)
        case "diagnose": return try await diagnose()
        case "tts": return try await tts(args)
        case "export": return try await export(args)
        case "render": return try await render(args)
        case "branch": return try await branch(args)
        case "share": return try await share(args)
        case "export_cloud": return try await exportCloud(args)
        case "public_links": return try await publicLinks(args)
        case "delete_conversation": return try await deleteConversation(args)
        case "delete_share_link": return try await deleteShareLink(args)
        case "cleanup": return try await cleanupCommand()
        default:
            throw HeadlessError(.unknownCommand, "Unknown command '\(request.cmd)'. Run with --headless --help for the list.")
        }
    }

    /// Whether the response for `request` should carry the full projection (`state {full: true}`).
    func wantsFullState(_ request: HeadlessRequest) -> Bool {
        request.cmd == "state" && ((try? request.args.bool("full")) ?? false) == true
    }

    // MARK: Session setup

    private func boot(_ args: HeadlessArgs) async throws -> SmokeJSON {
        let temporary = try args.bool("temporary") ?? true
        let authUser = try args.int("authUser") ?? world.options.authUser ?? ledger.recoveredAuthUser ?? world.defaultAuthUser
        try applySurface(args)

        world.temporaryDefault.value = temporary
        session.lastErrorMessage = nil
        await workspace.loadInitialState(authUser: authUser)

        switch workspace.authState {
        case .signedIn:
            break
        case .signedOut:
            throw HeadlessError(.notSignedIn, "Not signed into Google in Lite Gemini. Sign in once in Lite Gemini.app and re-run.")
        case .unknown:
            throw HeadlessError(.notSignedIn, "Auth state unresolved. Sign in once in Lite Gemini.app and re-run.")
        }
        try throwIfSurfacedError()

        if session.isTemporaryChat != temporary {
            await session.setTemporaryChat(temporary)
            try throwIfSurfacedError()
        }
        guard session.isTemporaryChat == temporary else {
            throw HeadlessError(.invalidState, "Could not put the store into temporary=\(temporary) mode.")
        }
        // `loadHome` can assume temporary chat before the toggle renders; confirm in the page so no
        // prompt can land in saved history while the store believes it is temporary.
        try await world.verifyTemporaryMode(expected: temporary, reason: "headlessBoot", correct: true)

        isBooted = true
        let domTemporary = await world.engine?.temporaryChatController.readState()
        ledger.setAuthUser(workspace.activeAuthUserIndex)
        return .object([
            "transport": .string(world.options.transport.rawValue),
            "authUser": workspace.activeAuthUserIndex.map { .int($0) } ?? .null,
            "cookiesCloned": .int(world.clonedCookieCount),
            "temporary": .bool(session.isTemporaryChat),
            "domTemporaryChat": domTemporary.map { .bool($0) } ?? .null,
            "modelCount": .int(session.availableModels.count),
            "selectedModelId": session.selectedModelId.map { .string($0) } ?? .null,
            "recentCount": .int(workspace.recentConversations.count),
            "runDirectory": .string(world.runDirectory.path),
            "ledger": .string(ledger.path.path)
        ])
    }

    private func newChat(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let temporary = try args.bool("temporary") ?? session.isTemporaryChat
        session.lastErrorMessage = nil
        await workspace.startNewChat(temporary: temporary)
        try throwIfSurfacedError()
        try await world.verifyTemporaryMode(expected: temporary, reason: "headlessNewChat", correct: true)
        return .object(["temporary": .bool(session.isTemporaryChat)])
    }

    private func setTemporary(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        guard let on = try args.bool("on") else {
            throw HeadlessError(.invalidArgs, "Missing required argument 'on'.")
        }
        session.lastErrorMessage = nil
        await session.setTemporaryChat(on)
        try throwIfSurfacedError()
        try await world.verifyTemporaryMode(expected: on, reason: "headlessSetTemporary", correct: true)
        return .object(["temporary": .bool(session.isTemporaryChat)])
    }

    private func models() throws -> SmokeJSON {
        .object([
            "selectedModelId": session.selectedModelId.map { .string($0) } ?? .null,
            "models": .array(session.availableModels.map(projector.projectModel))
        ])
    }

    private func selectModel(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let id = try args.requiredString("id")
        session.lastErrorMessage = nil
        await session.selectModel(id: id)
        try throwIfSurfacedError()
        return .object(["selectedModelId": session.selectedModelId.map { .string($0) } ?? .null])
    }

    // MARK: Generation

    private func send(_ request: HeadlessRequest) async throws -> SmokeJSON {
        let text = try request.args.requiredString("text")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HeadlessError(.invalidArgs, "'text' must not be empty.")
        }
        try await requireSideEffectAllowed("send")
        guard !session.draft.isEditing else {
            throw HeadlessError(.invalidState, "An edit is pending; run edit_cancel first, or use edit.")
        }
        return try await runGeneration(request, expectsNewTurn: true) { [session] in
            session.draft.text = text
            await session.send()
        }
    }

    private func regenerate(_ request: HeadlessRequest) async throws -> SmokeJSON {
        try requireTurns("regenerate")
        try await requireSideEffectAllowed("regenerate")
        let args = request.args
        let variantName = try args.string("variant") ?? RegenerateVariant.tryAgain.rawValue
        guard let variant = RegenerateVariant(rawValue: variantName) else {
            let valid = RegenerateVariant.allCases.map(\.rawValue).joined(separator: ", ")
            throw HeadlessError(.invalidArgs, "Unknown variant '\(variantName)'. Valid: \(valid)")
        }
        let model = try args.string("model")
        return try await runGeneration(request, expectsNewTurn: false) { [session] in
            await session.regenerateLatestTurn(variant: variant, modelId: model)
        }
    }

    private func edit(_ request: HeadlessRequest) async throws -> SmokeJSON {
        try requireTurns("edit")
        try await requireSideEffectAllowed("edit")
        let newText = try request.args.string("text")
        // `edit_begin` may already have entered edit mode (the smoke suite's cancel-then-resubmit flow).
        if !session.draft.isEditing {
            guard session.canEditLastTurn else {
                throw HeadlessError(.invalidState, "The last turn cannot be edited right now (streaming or no turns).")
            }
            session.beginEditingLastTurn()
            guard session.draft.isEditing else {
                throw HeadlessError(.invalidState, "beginEditingLastTurn did not enter edit mode.")
            }
        }
        return try await runGeneration(request, expectsNewTurn: false) { [session] in
            if let newText {
                session.draft.text = newText
            }
            await session.send()
        }
    }

    /// Enters edit mode for the last turn without sending (the first half of `edit`).
    private func editBegin() throws -> SmokeJSON {
        try requireTurns("edit_begin")
        guard session.canEditLastTurn else {
            throw HeadlessError(.invalidState, "The last turn cannot be edited right now (streaming or no turns).")
        }
        session.beginEditingLastTurn()
        return .object(["isEditing": .bool(session.draft.isEditing)])
    }

    private func editCancel() async throws -> SmokeJSON {
        try requireBooted()
        let wasEditing = session.draft.isEditing
        session.cancelEditing()
        // `cancelEditing` tells the transport from a detached task; give it the same settle time the
        // smoke suite uses.
        try? await Task.sleep(for: .milliseconds(250))
        return .object(["wasEditing": .bool(wasEditing), "isEditing": .bool(session.draft.isEditing)])
    }

    private func stop() async -> SmokeJSON {
        let wasStreaming = session.isStreaming
        await session.stop()
        return .object(["wasStreaming": .bool(wasStreaming)])
    }

    /// Mutable flags shared with the Combine sinks and the watchdog task.
    private final class GenerationProbe {
        var sawActivity = false
        var timedOut = false
        var lastEvent: [Int] = []
    }

    private func runGeneration(
        _ request: HeadlessRequest,
        expectsNewTurn: Bool,
        start: @escaping @MainActor () async -> Void
    ) async throws -> SmokeJSON {
        let args = request.args
        let wait = try args.string("wait") ?? "final"
        guard wait == "final" || wait == "none" else {
            throw HeadlessError(.invalidArgs, "'wait' must be \"final\" or \"none\".")
        }
        let timeoutMs = try args.int("timeoutMs") ?? 120_000
        guard timeoutMs > 0 else {
            throw HeadlessError(.invalidArgs, "'timeoutMs' must be positive.")
        }
        let verbose = (try args.bool("verbose") ?? false) && world.options.showText

        let turnsBefore = session.turns.count
        let conversationIdBefore = session.conversationId
        let flushesBefore = session.coalescedFlushCount
        let probe = GenerationProbe()
        var subscriptions = Set<AnyCancellable>()

        session.$streamingState
            .sink { state in
                if state.isActive { probe.sawActivity = true }
            }
            .store(in: &subscriptions)

        if wait == "none" {
            // `@Published` delivers the new value before the property changes, so use the delivered
            // `turns`, not `session.turns`, to describe the update.
            session.$turns
                .dropFirst()
                .sink { [weak self] turns in
                    guard let self, let last = turns.last else { return }
                    let markdown = last.assistantMarkdown
                    let signature = [markdown.count, last.thinkingText?.count ?? 0, turns.count]
                    guard probe.lastEvent != signature else { return }
                    probe.lastEvent = signature
                    var event: [String: SmokeJSON] = [
                        "event": .string("delta"),
                        "id": request.id,
                        "turn": .int(turns.count - 1),
                        "markdownChars": .int(markdown.count),
                        "thinkingChars": .int(last.thinkingText?.count ?? 0),
                        "isThinkingComplete": .bool(last.isThinkingComplete),
                        "isFinal": .bool(last.metadata.responseId != nil && !(self.session.isStreaming))
                    ]
                    if verbose {
                        event["text"] = .string(SmokeJSON.redactString(markdown))
                    }
                    self.emitEvent(.object(event))
                }
                .store(in: &subscriptions)
        }

        // Record a newly created saved conversation the moment the store learns its ID (the value
        // is delivered before the property changes, so read `isTemporaryChat` here, not after).
        if conversationIdBefore == nil {
            session.$conversationId
                .sink { [weak self] id in
                    guard let self, let id, !self.session.isTemporaryChat else { return }
                    self.ledger.recordConversation(id, source: "send")
                }
                .store(in: &subscriptions)
        }

        let work = Task { @MainActor in await start() }
        let watchdog = Task { @MainActor [session] in
            do {
                try await Task.sleep(for: .milliseconds(timeoutMs))
            } catch {
                return
            }
            probe.timedOut = true
            await session.stop()
        }
        await work.value
        watchdog.cancel()
        subscriptions.removeAll()

        // Fallback for a conversation ID that arrived without the sink seeing a non-temporary store.
        if !session.isTemporaryChat, conversationIdBefore == nil, let created = session.conversationId {
            ledger.recordConversation(created, source: "send")
        }

        if probe.timedOut {
            throw HeadlessError(.timeout, "Generation did not finish within \(timeoutMs) ms and was stopped.")
        }
        try throwIfSurfacedError()
        guard probe.sawActivity else {
            throw HeadlessError(.invalidState, "The store ignored the command (no generation started).")
        }
        if expectsNewTurn, session.turns.count == turnsBefore {
            throw HeadlessError(.cancelled, "Generation was stopped before a reply arrived; the optimistic turn was rolled back.")
        }
        if expectsNewTurn, session.turns.count != turnsBefore + 1 {
            throw HeadlessError(.invalidState, "Expected exactly one new turn (before=\(turnsBefore), after=\(session.turns.count)).")
        }
        guard let last = session.turns.last else {
            throw HeadlessError(.invalidState, "No turn after generation.")
        }
        let hasContent = !last.assistantMarkdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || last.hasArtifacts
            || last.assistantParts.contains { if case .inlineImage = $0 { return true } else { return false } }
        guard hasContent else {
            throw HeadlessError(.session, "Generation finished with an empty reply.")
        }

        var result: [String: SmokeJSON] = [
            "turnCount": .int(session.turns.count),
            "deltaFlushes": .int(session.coalescedFlushCount - flushesBefore),
            "conversationId": session.conversationId.map { .string($0) } ?? .null,
            "turn": projector.projectTurn(last)
        ]
        result["isTemporaryChat"] = .bool(session.isTemporaryChat)
        return .object(result)
    }

    // MARK: Conversations

    private func recent(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let limit = try args.int("limit") ?? 20
        let wasTemporary = session.isTemporaryChat
        session.lastErrorMessage = nil
        await workspace.refreshRecentConversations()
        try throwIfSurfacedError()
        let items = workspace.recentConversations
        var result: [String: SmokeJSON] = [
            "count": .int(items.count),
            "items": .array(items.prefix(max(0, limit)).map(projector.projectSummary))
        ]
        if wasTemporary {
            // The engine refreshes the recent list by reloading the page, which ends a temporary chat
            // in the page; the store flag follows a moment later (observed 2026-12-07). Check `state`
            // afterwards, and run `recent` before the chat you want to keep temporary.
            result["note"] = .string("recent reloads the page; temporary mode may drop shortly after this returns.")
        }
        return .object(result)
    }

    private func open(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let id = try args.requiredString("conversationId")
        session.lastErrorMessage = nil
        await workspace.selectConversation(id: id)
        try throwIfSurfacedError()
        return .object([
            "conversationId": session.conversationId.map { .string($0) } ?? .null,
            "title": .string(SmokeJSON.redactString(session.title)),
            "turnCount": .int(session.turns.count),
            "isTemporaryChat": .bool(session.isTemporaryChat)
        ])
    }

    private func search(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let query = try args.requiredString("query")
        let limit = try args.int("limit") ?? 20
        let timeoutMs = try args.int("timeoutMs") ?? 20_000

        // Setting `searchQuery` is exactly what typing in the command palette does; clear it first
        // so repeating the same query still re-runs the search.
        workspace.searchQuery = ""
        workspace.searchQuery = query
        let localItems = workspace.searchResults

        let deadline = ContinuousClock.now.advanced(by: .milliseconds(timeoutMs))
        while workspace.isSearchingCloud, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(50))
        }
        if workspace.isSearchingCloud {
            throw HeadlessError(.timeout, "Cloud search did not finish within \(timeoutMs) ms.")
        }
        let items = workspace.searchResults
        return .object([
            "query": .string(SmokeJSON.redactString(query)),
            "localCount": .int(localItems.count),
            "count": .int(items.count),
            "cloudCount": .int(items.filter(\.isCloudMatch).count),
            "items": .array(items.prefix(max(0, limit)).map(HeadlessStateProjector.projectSearchItem))
        ])
    }

    // MARK: Observation

    private func waitCommand(_ args: HeadlessArgs) async throws -> SmokeJSON {
        guard let predicate = try args.object("until"), !predicate.isEmpty else {
            throw HeadlessError(.invalidArgs, "Missing required argument 'until' (object of dotted state paths to expected values).")
        }
        let timeoutMs = try args.int("timeoutMs") ?? 30_000
        let started = ContinuousClock.now
        let deadline = started.advanced(by: .milliseconds(timeoutMs))
        var lastMismatch = ""
        while true {
            let snapshot = projector.project(full: true).toFoundationObject()
            // Accept both `turnCount` and `state.turnCount` spellings.
            let normalized = Dictionary(uniqueKeysWithValues: predicate.map { key, value in
                (key.hasPrefix("state.") ? String(key.dropFirst("state.".count)) : key, value)
            })
            guard let mismatch = HeadlessMatcher.firstMismatch(predicate: normalized, against: snapshot) else {
                return .object(["waitedMs": .int(HeadlessSupport.durationMilliseconds(ContinuousClock.now - started))])
            }
            lastMismatch = mismatch
            if ContinuousClock.now >= deadline { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        throw HeadlessError(.timeout, "Condition not met within \(timeoutMs) ms; last mismatch: \(lastMismatch)")
    }

    private func diagnose() async throws -> SmokeJSON {
        var payload = await HeadlessSupport.captureFailureDiagnostics(engine: world.engine, store: session)
        if let engine = world.engine {
            let url = engine.webView.url
            payload["page"] = .object([
                "host": url?.host.map { .string($0) } ?? .null,
                "path": url?.path.isEmpty == false ? .string(url?.path ?? "") : .null,
                "isLoading": .bool(engine.webView.isLoading)
            ])
            let domTemporary = await engine.temporaryChatController.readState()
            payload["domTemporaryChat"] = domTemporary.map { .bool($0) } ?? .null
        }
        payload["cookiesCloned"] = .int(world.clonedCookieCount)
        return .object(payload)
    }

    // MARK: Speech and export

    private func tts(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let turn = try resolveTurn(args.string("turn"))
        let speakable = TurnSpeechController.sanitizeMarkdownForSpeech(turn.assistantMarkdown)
        let chunks = TurnSpeechController.chunkTextForTTS(speakable)
        guard let firstChunk = chunks.first else {
            throw HeadlessError(.invalidState, "The turn has no speakable text.")
        }
        let locale = try args.string("locale")
            ?? TurnSpeechController.detectSpeechLocale(text: firstChunk, hint: nil)

        // Synthesize only; nothing here plays audio.
        guard let data = await session.synthesizeSpeechChunk(text: firstChunk, locale: locale), !data.isEmpty else {
            throw HeadlessError(.session, "Text-to-speech returned no audio (transport returned nil or empty data).")
        }
        let header = Self.mp3HeaderKind(data)
        return .object([
            "bytes": .int(data.count),
            "locale": .string(locale),
            "chunkChars": .int(firstChunk.count),
            "chunkCount": .int(chunks.count),
            "mp3Header": .string(header),
            "mp3HeaderValid": .bool(header != "unknown")
        ])
    }

    /// `id3` for an ID3v2 tag, `mpeg_frame_sync` for a raw MPEG audio frame, else `unknown`.
    nonisolated static func mp3HeaderKind(_ data: Data) -> String {
        let bytes = [UInt8](data.prefix(3))
        if bytes.count == 3, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33 {
            return "id3"
        }
        if bytes.count >= 2, bytes[0] == 0xFF, bytes[1] & 0xE0 == 0xE0 {
            return "mpeg_frame_sync"
        }
        return "unknown"
    }

    private func export(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let service = try args.requiredString("service")
        guard service == "markdown" || service == "pdf" else {
            throw HeadlessError(.invalidArgs, "'service' must be markdown or pdf.")
        }
        guard !session.turns.isEmpty else {
            throw HeadlessError(.invalidState, "There are no turns to export.")
        }
        let turn: ChatTurn? = args.has("turn") ? try resolveTurn(args.string("turn")) : nil
        let exportTitle = resolvedExportTitle()
        let turns = turn.map { [$0] } ?? session.turns
        let conversationId = turn == nil ? session.conversationId : nil

        let fileExtension = service == "pdf" ? "pdf" : "md"
        let filename = ConversationDocumentExporter.sanitizedFilename(
            from: "export-\(session.conversationId ?? "unsaved")",
            fallback: "export",
            fileExtension: fileExtension
        )
        let target = world.runDirectory.appendingPathComponent(filename)

        do {
            if service == "pdf" {
                let data = try await ConversationDocumentExporter.renderPDFData(
                    title: exportTitle,
                    conversationId: conversationId,
                    turns: turns
                )
                try data.write(to: target, options: .atomic)
            } else {
                let markdown = turn.map {
                    ConversationDocumentExporter.formatTurnMarkdown(title: exportTitle, turn: $0)
                } ?? ConversationDocumentExporter.formatConversationMarkdown(
                    title: exportTitle,
                    conversationId: conversationId,
                    turns: turns
                )
                try markdown.write(to: target, atomically: true, encoding: .utf8)
            }
        } catch {
            throw HeadlessError(.io, "Export failed: \(error.localizedDescription)")
        }

        let size = (try? FileManager.default.attributesOfItem(atPath: target.path)[.size] as? Int) ?? 0
        var result: [String: SmokeJSON] = [
            "service": .string(service),
            "path": .string(target.path),
            "bytes": .int(size)
        ]
        if service == "pdf" {
            let header = (try? FileHandle(forReadingFrom: target).read(upToCount: 5)) ?? Data()
            result["pdfHeaderValid"] = .bool(String(data: header, encoding: .utf8) == "%PDF-")
        }
        return .object(result)
    }

    func resolvedExportTitle() -> String {
        let trimmed = session.title.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmed.isEmpty { return trimmed }
        if let prompt = session.turns.first?.userPrompt {
            let line = prompt.components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .first { !$0.isEmpty } ?? ""
            if !line.isEmpty { return String(line.prefix(80)) }
        }
        return "Gemini Chat"
    }

    // MARK: Guards

    func requireBooted() throws {
        guard isBooted else {
            throw HeadlessError(.invalidState, "Run 'boot' first.")
        }
    }

    func requireTurns(_ command: String) throws {
        try requireBooted()
        guard !session.turns.isEmpty else {
            throw HeadlessError(.invalidState, "'\(command)' needs at least one turn; send a prompt first.")
        }
    }

    func resolveTurn(_ spec: String?) throws -> ChatTurn {
        guard !session.turns.isEmpty else {
            throw HeadlessError(.invalidState, "There are no turns.")
        }
        let value = spec ?? "last"
        if value == "last" {
            return session.turns[session.turns.count - 1]
        }
        guard let index = Int(value), session.turns.indices.contains(index) else {
            throw HeadlessError(.invalidArgs, "'turn' must be \"last\" or an index in 0..<\(session.turns.count).")
        }
        return session.turns[index]
    }

    /// Side-effect gate for commands that create or change conversation history. In a temporary chat
    /// the page is re-checked so the store flag cannot drift from the page unnoticed.
    private func requireSideEffectAllowed(_ command: String) async throws {
        try requireBooted()
        if session.isTemporaryChat {
            do {
                try await world.verifyTemporaryMode(expected: true, reason: "headlessPreSend", correct: false)
            } catch {
                throw HeadlessError(
                    .sideEffectNotAllowed,
                    "The store says temporary chat but the page does not; refusing '\(command)' so nothing lands in saved history."
                )
            }
            return
        }
        guard world.options.allowHistory else {
            throw HeadlessError(
                .sideEffectNotAllowed,
                "'\(command)' in a saved chat creates or changes conversation history. Start the run with --allow-history, or use a temporary chat."
            )
        }
        if let id = session.conversationId, !ledger.hasConversation(id) {
            throw HeadlessError(
                .sideEffectNotAllowed,
                "'\(command)' would change a saved conversation this run did not create (\(id)). Only chats created by this run can be changed."
            )
        }
    }

    func throwIfSurfacedError() throws {
        if let banner = session.challengeBanner {
            throw HeadlessError(.challenge, banner.message)
        }
        if let message = session.lastErrorMessage {
            throw HeadlessError(.session, message)
        }
    }
}
#endif
