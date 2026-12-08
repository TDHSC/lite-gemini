#if LG_HEADLESS_CLI
import Darwin
import Foundation

// MARK: - SideEffectLedger

/// Durable record of everything a headless run created on the account, written to
/// `/tmp/lg-headless/<run>/ledger.json` (mode 0600) before the creating command returns. The file
/// is rewritten after every change, so a crash or SIGKILL leaves the latest state on disk and
/// `lg-headless.sh cleanup --ledger <path>` can finish the job.
///
/// Entry kinds:
/// - `conversation`: a saved conversation created by a send or a branch (`parentId` set for branches),
/// - `share_link`: a public link (`id` is the `externalUrlId`, `conversationId` the shared chat),
/// - `cloud_export`: a Docs/Gmail/Colab/Sheets object; Gemini cannot delete these, so they stay
///   `manual` and are listed as follow-ups.
final class SideEffectLedger {

    enum Kind: String, Codable {
        case conversation
        case shareLink = "share_link"
        case cloudExport = "cloud_export"
    }

    enum Status: String, Codable {
        case pending
        case deleted
        case failed
        /// Cannot be deleted programmatically; the owner removes it by hand.
        case manual
    }

    struct Entry: Codable, Equatable {
        var kind: Kind
        /// Conversation ID, `externalUrlId`, or (for cloud exports) the artifact URL.
        var id: String
        var url: String?
        var conversationId: String?
        var parentId: String?
        var service: String?
        /// How the entry got here: `send`, `branch`, `share`, `export_cloud`, or `force` (an explicit
        /// delete of a `--force-id` ID, recorded for the audit trail only).
        var source: String
        var status: Status
        var createdAt: String
        var updatedAt: String?
        var error: String?
    }

    private struct Document: Codable {
        var version: Int
        var runId: String
        var authUser: Int?
        var createdAt: String
        var entries: [Entry]
    }

    let path: URL
    private(set) var runId: String
    private(set) var authUser: Int?
    /// The account a loaded ledger was created under, so `cleanup --ledger` boots the right one.
    private(set) var recoveredAuthUser: Int?
    private var createdAt: String
    private(set) var entries: [Entry] = []

    /// A fresh ledger at `path`, written immediately so the file exists before any side effect.
    init(path: URL, runId: String) throws {
        self.path = path
        self.runId = runId
        self.createdAt = Self.timestamp()
        try persist()
    }

    /// Loads an existing ledger for `cleanup --ledger`. The file keeps its original run ID.
    init(loading path: URL) throws {
        self.path = path
        let data: Data
        do {
            data = try Data(contentsOf: path)
        } catch {
            throw HeadlessError(.io, "Cannot read ledger \(path.path): \(error.localizedDescription)")
        }
        let document: Document
        do {
            document = try JSONDecoder().decode(Document.self, from: data)
        } catch {
            throw HeadlessError(.io, "Ledger \(path.path) is not a valid ledger file: \(error.localizedDescription)")
        }
        self.runId = document.runId
        self.authUser = document.authUser
        self.recoveredAuthUser = document.authUser
        self.createdAt = document.createdAt
        self.entries = document.entries
    }

    // MARK: Queries

    func hasConversation(_ id: String) -> Bool {
        entries.contains { $0.kind == .conversation && Self.sameConversation($0.id, id) && $0.status != .deleted }
    }

    func hasShareLink(_ id: String) -> Bool {
        entries.contains { $0.kind == .shareLink && $0.id == id && $0.status != .deleted }
    }

    var pendingShareLinks: [Entry] {
        entries.filter { $0.kind == .shareLink && ($0.status == .pending || $0.status == .failed) }
    }

    /// Newest first, so a branch is deleted before the conversation it was created from.
    var pendingConversations: [Entry] {
        entries.filter { $0.kind == .conversation && ($0.status == .pending || $0.status == .failed) }.reversed()
    }

    var manualFollowUps: [Entry] {
        entries.filter { $0.status == .manual }
    }

    var hasPendingDeletions: Bool {
        !pendingShareLinks.isEmpty || !pendingConversations.isEmpty
    }

    /// Gemini reports conversation IDs with and without the `c_` prefix depending on the surface.
    static func sameConversation(_ lhs: String, _ rhs: String) -> Bool {
        normalized(lhs) == normalized(rhs)
    }

    static func normalized(_ id: String) -> String {
        id.hasPrefix("c_") ? String(id.dropFirst(2)) : id
    }

    // MARK: Recording

    func setAuthUser(_ value: Int?) {
        guard authUser != value else { return }
        authUser = value
        try? persist()
    }

    func recordConversation(_ id: String, parentId: String? = nil, source: String) {
        guard !id.isEmpty, !entries.contains(where: { $0.kind == .conversation && Self.sameConversation($0.id, id) }) else { return }
        append(Entry(
            kind: .conversation, id: id, url: nil, conversationId: nil, parentId: parentId, service: nil,
            source: source, status: .pending, createdAt: Self.timestamp(), updatedAt: nil, error: nil
        ))
    }

    func recordShareLink(externalUrlId: String, url: String, conversationId: String) {
        guard !entries.contains(where: { $0.kind == .shareLink && $0.id == externalUrlId }) else { return }
        append(Entry(
            kind: .shareLink, id: externalUrlId, url: url, conversationId: conversationId, parentId: nil, service: nil,
            source: "share", status: .pending, createdAt: Self.timestamp(), updatedAt: nil, error: nil
        ))
    }

    func recordCloudExport(service: String, url: String, conversationId: String?) {
        append(Entry(
            kind: .cloudExport, id: url, url: url, conversationId: conversationId, parentId: nil, service: service,
            source: "export_cloud", status: .manual, createdAt: Self.timestamp(), updatedAt: nil, error: nil
        ))
    }

    /// Audit-trail entry for an explicit delete of a `--force-id` ID.
    func recordForcedDeletion(kind: Kind, id: String) {
        append(Entry(
            kind: kind, id: id, url: nil, conversationId: nil, parentId: nil, service: nil,
            source: "force", status: .deleted, createdAt: Self.timestamp(), updatedAt: Self.timestamp(), error: nil
        ))
    }

    func mark(kind: Kind, id: String, status: Status, error: String? = nil) {
        guard let index = entries.firstIndex(where: {
            $0.kind == kind && ($0.kind == .conversation ? Self.sameConversation($0.id, id) : $0.id == id) && $0.status != .deleted
        }) else { return }
        entries[index].status = status
        entries[index].error = error
        entries[index].updatedAt = Self.timestamp()
        try? persist()
    }

    private func append(_ entry: Entry) {
        entries.append(entry)
        do {
            try persist()
        } catch {
            // The side effect already happened; losing the record is worth shouting about.
            HeadlessSupport.writeStderr("[HEADLESS] WARNING: could not write ledger \(path.path): \(error.localizedDescription)")
        }
    }

    // MARK: Persistence

    /// Writes a 0600 temp file next to the ledger, then renames it over the ledger, so the ledger is
    /// never world-readable and never half-written.
    private func persist() throws {
        let document = Document(version: 1, runId: runId, authUser: authUser, createdAt: createdAt, entries: entries)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(document)

        let temp = path.deletingLastPathComponent().appendingPathComponent(".\(path.lastPathComponent).tmp")
        unlink(temp.path)
        let descriptor = open(temp.path, O_WRONLY | O_CREAT | O_EXCL, 0o600)
        guard descriptor >= 0 else {
            throw HeadlessError(.io, "Cannot create \(temp.path): errno \(errno).")
        }
        var failed = false
        data.withUnsafeBytes { buffer in
            var offset = 0
            while offset < buffer.count {
                let written = write(descriptor, buffer.baseAddress! + offset, buffer.count - offset)
                if written <= 0 { failed = true; break }
                offset += written
            }
        }
        if !failed { fsync(descriptor) }
        close(descriptor)
        guard !failed, rename(temp.path, path.path) == 0 else {
            unlink(temp.path)
            throw HeadlessError(.io, "Cannot write ledger \(path.path): errno \(errno).")
        }
    }

    private static func timestamp() -> String {
        Date().formatted(.iso8601)
    }
}
#endif
