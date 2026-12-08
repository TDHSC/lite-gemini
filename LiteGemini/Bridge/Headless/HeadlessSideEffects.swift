#if LG_HEADLESS_CLI
import Foundation

// MARK: - Side-effect commands

/// `branch`, `share`, `export_cloud`, `public_links`, `delete_*`, and `cleanup`. Everything these
/// create is written to the ledger before the command returns; everything they delete must be in
/// the ledger (or named by `--force-id`).
///
/// `share` and `export_cloud` call the transport directly instead of
/// `ChatSessionStore.createPublicShareLink` / `exportToCloud`: the store versions also overwrite the
/// owner's clipboard (`NSPasteboard.general`) and open the result in the default browser
/// (`NSWorkspace.shared.open`), which a focus-free test run must not do. The scope and Markdown
/// rules are copied from the store.
extension HeadlessCommandDispatcher {

    nonisolated enum SideEffectGate: Sendable {
        case history, publicLink, external

        var flag: String {
            switch self {
            case .history: return "--allow-history"
            case .publicLink: return "--allow-public"
            case .external: return "--allow-external"
            }
        }
    }

    func requireGate(_ gate: SideEffectGate, _ command: String) throws {
        let options = world.options
        let allowed: Bool
        switch gate {
        case .history: allowed = options.allowHistory
        case .publicLink: allowed = options.allowPublic
        case .external: allowed = options.allowExternal
        }
        guard allowed else {
            throw HeadlessError(
                .sideEffectNotAllowed,
                "'\(command)' needs \(gate.flag). Start the run with it to allow this side effect."
            )
        }
    }

    /// The live chat must be a saved conversation this run created.
    private func requireOwnedSavedChat(_ command: String) throws -> String {
        guard !session.isTemporaryChat else {
            throw HeadlessError(.invalidState, "'\(command)' needs a saved chat; this one is temporary.")
        }
        guard let id = session.conversationId, !id.isEmpty else {
            throw HeadlessError(.invalidState, "'\(command)' needs a saved conversation; send a prompt in a saved chat first.")
        }
        guard ledger.hasConversation(id) else {
            throw HeadlessError(
                .sideEffectNotAllowed,
                "'\(command)' would act on a saved conversation this run did not create (\(id))."
            )
        }
        return id
    }

    // MARK: branch

    func branch(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireGate(.history, "branch")
        try requireBooted()
        try requireTurns("branch")
        let sourceId = try requireOwnedSavedChat("branch")
        let turn = try resolveTurn(args.string("turn"))
        guard !session.isStreaming else {
            throw HeadlessError(.invalidState, "Wait for the active generation to finish before branching.")
        }
        session.lastErrorMessage = nil
        await session.branchFromTurn(turn)
        try throwIfSurfacedError()
        guard let newId = session.conversationId, !SideEffectLedger.sameConversation(newId, sourceId),
              ledger.hasConversation(newId) else {
            throw HeadlessError(.invalidState, "Branching did not produce a new conversation in the ledger.")
        }
        return .object([
            "sourceConversationId": .string(sourceId),
            "conversationId": .string(newId),
            "turnCount": .int(session.turns.count)
        ])
    }

    // MARK: share

    func share(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireGate(.publicLink, "share")
        try requireBooted()
        let scopeName = try args.requiredString("scope")
        guard scopeName == "turn" || scopeName == "chat" else {
            throw HeadlessError(.invalidArgs, "'scope' must be \"turn\" or \"chat\".")
        }
        try requireTurns("share")
        let conversationId = try requireOwnedSavedChat("share")
        guard !session.isStreaming else {
            throw HeadlessError(.invalidState, "Wait for the active generation to finish before sharing.")
        }

        let scope: ShareLinkScope
        let selectedDraftId: String?
        if scopeName == "turn" {
            let turn = try resolveTurn(args.string("turn"))
            guard let requestId = ChatSessionStore.serverRequestId(for: turn) else {
                throw HeadlessError(.invalidState, "The turn has no server request ID yet.")
            }
            let responseId = ChatSessionStore.serverDraftResponseId(for: turn)
            scope = .singleTurn(requestId: requestId, responseId: responseId)
            selectedDraftId = responseId ?? session.turns.last.flatMap(ChatSessionStore.serverDraftResponseId(for:))
        } else {
            scope = .entireConversation
            selectedDraftId = session.turns.last.flatMap(ChatSessionStore.serverDraftResponseId(for:))
        }

        let result = try await world.transport.createPublicShareLink(
            conversationId: conversationId,
            scope: scope,
            selectedDraftId: selectedDraftId
        )
        // No suspension point between the transport returning and the ledger write.
        let linkId = result.externalUrlId ?? result.url.lastPathComponent
        ledger.recordShareLink(externalUrlId: linkId, url: result.url.absoluteString, conversationId: conversationId)
        return .object([
            "scope": .string(scopeName),
            "url": .string(result.url.absoluteString),
            "externalUrlId": .string(linkId),
            "externalUrlIdFromUrl": .bool(result.externalUrlId == nil),
            "conversationId": .string(conversationId)
        ])
    }

    // MARK: export_cloud

    func exportCloud(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireGate(.external, "export_cloud")
        try requireBooted()
        let serviceName = try args.requiredString("service")
        let services: [String: CloudExportService] = [
            "docs": .docs, "gmail": .gmail, "colab": .colab, "sheets": .sheets
        ]
        guard let service = services[serviceName] else {
            throw HeadlessError(.invalidArgs, "'service' must be docs, gmail, colab, or sheets.")
        }
        try requireTurns("export_cloud")
        let turn: ChatTurn? = args.has("turn") ? try resolveTurn(args.string("turn")) : nil
        let title = resolvedExportTitle()
        let markdown: String
        if let turn {
            let cleaned = LmdxParser.stripToCleanMarkdown(turn.assistantMarkdown)
            markdown = cleaned.isEmpty ? turn.assistantMarkdown : cleaned
        } else {
            markdown = ConversationDocumentExporter.formatConversationMarkdown(
                title: title,
                conversationId: session.conversationId,
                turns: session.turns
            )
        }
        guard !markdown.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw HeadlessError(.invalidState, "There is no text to export.")
        }
        let url = try await world.transport.exportToCloudService(service: service, title: title, markdownText: markdown)
        ledger.recordCloudExport(service: serviceName, url: url.absoluteString, conversationId: session.conversationId)
        return .object([
            "service": .string(serviceName),
            "url": .string(url.absoluteString),
            "note": .string("Cloud exports cannot be deleted through Gemini; remove this one by hand.")
        ])
    }

    // MARK: public_links

    func publicLinks(_ args: HeadlessArgs) async throws -> SmokeJSON {
        try requireBooted()
        let limit = try args.int("limit") ?? 50
        guard limit > 0 else { throw HeadlessError(.invalidArgs, "'limit' must be positive.") }
        let links = try await world.transport.listPublicShareLinks(limit: limit)
        return .object([
            "count": .int(links.count),
            "items": .array(links.map { link in
                .object([
                    "externalUrlId": .string(link.externalUrlId),
                    "title": link.title.map { .string(SmokeJSON.redactString($0)) } ?? .null,
                    "createdAt": link.createdAt.map { .string($0.formatted(.iso8601)) } ?? .null,
                    "inLedger": .bool(ledger.hasShareLink(link.externalUrlId))
                ])
            })
        ])
    }

    // MARK: delete_*

    func deleteConversation(_ args: HeadlessArgs) async throws -> SmokeJSON {
        let id = try args.requiredString("conversationId")
        let inLedger = ledger.hasConversation(id)
        let forced = world.options.forceIds.contains(id)
        guard inLedger || forced else {
            throw HeadlessError(
                .notInLedger,
                "Conversation \(id) was not created by this run. Only ledger IDs can be deleted (or an exact --force-id)."
            )
        }
        try requireGate(.history, "delete_conversation")
        try requireBooted()
        try await world.transport.deleteConversation(id: id)
        if inLedger {
            ledger.mark(kind: .conversation, id: id, status: .deleted)
        } else {
            ledger.recordForcedDeletion(kind: .conversation, id: id)
        }
        return .object(["conversationId": .string(id), "forced": .bool(!inLedger)])
    }

    func deleteShareLink(_ args: HeadlessArgs) async throws -> SmokeJSON {
        let id = try args.requiredString("externalUrlId")
        let inLedger = ledger.hasShareLink(id)
        let forced = world.options.forceIds.contains(id)
        guard inLedger || forced else {
            throw HeadlessError(
                .notInLedger,
                "Share link \(id) was not created by this run. Only ledger IDs can be deleted (or an exact --force-id)."
            )
        }
        try requireGate(.publicLink, "delete_share_link")
        try requireBooted()
        try await world.transport.deletePublicShareLink(externalUrlId: id)
        if inLedger {
            ledger.mark(kind: .shareLink, id: id, status: .deleted)
        } else {
            ledger.recordForcedDeletion(kind: .shareLink, id: id)
        }
        return .object(["externalUrlId": .string(id), "forced": .bool(!inLedger)])
    }

    // MARK: cleanup

    struct CleanupReport {
        var deleted: [String] = []
        var failed: [(id: String, error: String)] = []
        var manual: [SideEffectLedger.Entry] = []

        func toJSON(ledgerPath: String) -> SmokeJSON {
            .object([
                "deleted": .array(deleted.map { .string($0) }),
                "failed": .array(failed.map { .object(["id": .string($0.id), "error": .string(SmokeJSON.redactString($0.error))]) }),
                "manualFollowUps": .array(manual.map {
                    .object(["service": $0.service.map { .string($0) } ?? .null, "url": $0.url.map { .string($0) } ?? .null])
                }),
                "ledger": .string(ledgerPath)
            ])
        }
    }

    func cleanupCommand() async throws -> SmokeJSON {
        let report = await cleanupAll(deadline: ContinuousClock.now.advanced(by: .seconds(240)))
        let json = report.toJSON(ledgerPath: ledger.path.path)
        guard report.failed.isEmpty else {
            let ids = report.failed.map(\.id).joined(separator: ", ")
            throw HeadlessError(.cleanupIncomplete, "Could not delete: \(ids). See the ledger at \(ledger.path.path).")
        }
        return json
    }

    /// Deletes every non-deleted ledger entry: share links first, then conversations newest first
    /// (branches before their parents), then verifies through `listPublicShareLinks` and the recent
    /// list. Never throws; failures stay in the ledger and in the report.
    func cleanupAll(deadline: ContinuousClock.Instant) async -> CleanupReport {
        var report = CleanupReport()
        report.manual = ledger.manualFollowUps
        guard ledger.hasPendingDeletions else { return report }

        if !isBooted {
            do {
                _ = try await execute(HeadlessRequest(id: .string("cleanup-boot"), cmd: "boot", args: HeadlessArgs()))
            } catch {
                let message = "Could not boot for cleanup: \((error as? HeadlessError)?.message ?? error.localizedDescription)"
                for entry in ledger.pendingShareLinks + ledger.pendingConversations {
                    ledger.mark(kind: entry.kind, id: entry.id, status: .failed, error: message)
                    report.failed.append((entry.id, message))
                }
                return report
            }
        }
        if session.isStreaming {
            await session.stop()
        }

        var deletedLinks: [String] = []
        for entry in ledger.pendingShareLinks {
            if ContinuousClock.now >= deadline {
                fail(&report, entry, "cleanup deadline reached")
                continue
            }
            do {
                try await world.transport.deletePublicShareLink(externalUrlId: entry.id)
                deletedLinks.append(entry.id)
            } catch {
                fail(&report, entry, "delete failed: \(error.localizedDescription)")
            }
        }

        var deletedConversations: [String] = []
        for entry in ledger.pendingConversations {
            if ContinuousClock.now >= deadline {
                fail(&report, entry, "cleanup deadline reached")
                continue
            }
            do {
                try await world.transport.deleteConversation(id: entry.id)
                deletedConversations.append(entry.id)
            } catch ChatTransportError.conversationNotFound {
                // The server never stored it (for example a send that ended with an empty reply) or it is
                // already gone. The recent-list check below still has to confirm it is not listed.
                deletedConversations.append(entry.id)
            } catch {
                fail(&report, entry, "delete failed: \(error.localizedDescription)")
            }
        }

        // Verification: the deleted IDs must be gone from the lists the owner would see.
        if !deletedLinks.isEmpty {
            do {
                let remaining = Set(try await world.transport.listPublicShareLinks(limit: 200).map(\.externalUrlId))
                for id in deletedLinks {
                    if remaining.contains(id) {
                        failVerify(&report, .shareLink, id, "still listed in public links after delete")
                    } else {
                        ledger.mark(kind: .shareLink, id: id, status: .deleted)
                        report.deleted.append(id)
                    }
                }
            } catch {
                for id in deletedLinks {
                    failVerify(&report, .shareLink, id, "deleted but public links could not be listed to verify: \(error.localizedDescription)")
                }
            }
        }
        if !deletedConversations.isEmpty {
            session.lastErrorMessage = nil
            await workspace.refreshRecentConversations()
            if let message = session.lastErrorMessage {
                for id in deletedConversations {
                    failVerify(&report, .conversation, id, "deleted but recent could not be listed to verify: \(message)")
                }
            } else {
                let listed = workspace.recentConversations.map(\.id)
                for id in deletedConversations {
                    if listed.contains(where: { SideEffectLedger.sameConversation($0, id) }) {
                        failVerify(&report, .conversation, id, "still listed in recent after delete")
                    } else {
                        ledger.mark(kind: .conversation, id: id, status: .deleted)
                        report.deleted.append(id)
                    }
                }
            }
        }
        return report
    }

    private func fail(_ report: inout CleanupReport, _ entry: SideEffectLedger.Entry, _ message: String) {
        ledger.mark(kind: entry.kind, id: entry.id, status: .failed, error: message)
        report.failed.append((entry.id, message))
    }

    private func failVerify(_ report: inout CleanupReport, _ kind: SideEffectLedger.Kind, _ id: String, _ message: String) {
        ledger.mark(kind: kind, id: id, status: .failed, error: message)
        report.failed.append((id, message))
    }
}
#endif
