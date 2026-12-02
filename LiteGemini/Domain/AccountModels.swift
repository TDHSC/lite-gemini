import CryptoKit
import Foundation

// MARK: - Notification Names & MainActor Observer Helper

extension Notification.Name {
    nonisolated static let browsingDataCleared = Notification.Name("BrowsingDataCleared")
    nonisolated static let newChatRequested = Notification.Name("NewChatRequested")
    /// Posted when the main window is explicitly shown or reopened so active inputs claim focus.
    nonisolated static let mainWindowDidShow = Notification.Name("MainWindowDidShow")
}

extension NotificationCenter {

    private nonisolated static let mainQueueSpecificKey: DispatchSpecificKey<Bool> = {
        let key = DispatchSpecificKey<Bool>()
        DispatchQueue.main.setSpecific(key: key, value: true)
        return key
    }()

    /// Registers a notification observer whose `block` always executes synchronously on `@MainActor`
    /// whether the notification is posted from the main queue or a background thread.
    nonisolated func addMainActorObserver(
        forName name: Notification.Name?,
        object obj: Any? = nil,
        using block: @escaping @MainActor () -> Void
    ) -> any NSObjectProtocol {
        addObserver(forName: name, object: obj, queue: nil) { _ in
            if Thread.isMainThread || DispatchQueue.getSpecific(key: Self.mainQueueSpecificKey) == true {
                MainActor.assumeIsolated {
                    block()
                }
            } else {
                DispatchQueue.main.sync {
                    MainActor.assumeIsolated {
                        block()
                    }
                }
            }
        }
    }
}

// MARK: - AccountScope

/// Identifies a signed-in Google account with a deterministic, filesystem-safe scope ID.
nonisolated struct AccountScope: Codable, Equatable, Hashable, Identifiable, Sendable {

    /// First 16 lowercase hexadecimal characters of the SHA-256 hash of the normalized account identifier.
    let scopeId: String
    /// Signed-in Google account email address.
    let email: String
    /// Optional human-readable account name.
    let displayName: String?
    /// Optional profile avatar URL.
    let avatarURL: URL?
    /// Google multi-account `?authuser=N` index.
    let authUserIndex: Int

    var id: String { scopeId }

    /// Single-character fallback monogram for circular avatar rendering when no avatar image is available.
    var initials: String {
        let source = (displayName?.trimmingCharacters(in: .whitespacesAndNewlines)).flatMap {
            $0.isEmpty ? nil : $0
        } ?? email.trimmingCharacters(in: .whitespacesAndNewlines)

        guard let first = source.first else {
            return "?"
        }
        return String(first).uppercased()
    }

    /// Creates an account scope from an email (and optional Gaia ID), deriving a deterministic `scopeId`.
    init(
        email: String,
        gaiaId: String? = nil,
        displayName: String? = nil,
        avatarURL: URL? = nil,
        authUserIndex: Int = 0
    ) {
        let preferredIdentifier: String
        if let gaiaId, !gaiaId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            preferredIdentifier = gaiaId
        } else {
            preferredIdentifier = email
        }
        self.scopeId = Self.computeScopeId(for: preferredIdentifier)
        self.email = email
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.authUserIndex = authUserIndex
    }

    /// Creates an account scope with an explicit precomputed `scopeId`.
    init(
        scopeId: String,
        email: String,
        displayName: String? = nil,
        avatarURL: URL? = nil,
        authUserIndex: Int = 0
    ) {
        self.scopeId = scopeId
        self.email = email
        self.displayName = displayName
        self.avatarURL = avatarURL
        self.authUserIndex = authUserIndex
    }

    /// Computes a deterministic 16-character lowercase hex SHA-256 prefix safe for directory names.
    static func computeScopeId(for identifier: String) -> String {
        let normalized = identifier.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return sha256HexPrefix(for: normalized, byteCount: 8)
    }

    /// Computes the lowercase hexadecimal encoding of the first `byteCount` bytes of the SHA-256 digest of `input`.
    static func sha256HexPrefix(for input: String, byteCount: Int) -> String {
        let digest = SHA256.hash(data: Data(input.utf8))
        let hexAlphabet = Array("0123456789abcdef".utf8)
        let clampedCount = max(0, byteCount)
        var bytes: [UInt8] = []
        bytes.reserveCapacity(clampedCount * 2)
        for byte in digest.prefix(clampedCount) {
            bytes.append(hexAlphabet[Int(byte >> 4)])
            bytes.append(hexAlphabet[Int(byte & 0x0F)])
        }
        return String(decoding: bytes, as: UTF8.self)
    }

    /// Merges two `AccountScope` records representing the same Google account, preferring incoming
    /// non-empty fields while preserving previously resolved `email`, `displayName`, and `avatarURL`
    /// when an early boot snapshot carries only `gaiaId`.
    func merged(with newer: AccountScope) -> AccountScope {
        let resolvedEmail = newer.email.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? email : newer.email
        let newerName = newer.displayName?.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = (newerName?.isEmpty == false) ? newerName : displayName
        let resolvedAvatar = newer.avatarURL ?? avatarURL
        // Prefer Gaia-derived scopeId when `email` was previously used as fallback identifier.
        let emailDerivedId = resolvedEmail.isEmpty ? "" : Self.computeScopeId(for: resolvedEmail)
        let resolvedScopeId: String
        if newer.scopeId != emailDerivedId && !newer.scopeId.isEmpty {
            resolvedScopeId = newer.scopeId
        } else if scopeId != emailDerivedId && !scopeId.isEmpty {
            resolvedScopeId = scopeId
        } else {
            resolvedScopeId = newer.scopeId.isEmpty ? scopeId : newer.scopeId
        }
        return AccountScope(
            scopeId: resolvedScopeId,
            email: resolvedEmail,
            displayName: resolvedName,
            avatarURL: resolvedAvatar,
            authUserIndex: newer.authUserIndex
        )
    }

    /// Non-destructively merges `incoming` accounts into `existing`, deduplicating by `scopeId`,
    /// normalized non-empty `email`, or `authUserIndex`, enriquecing partial metadata, and sorting
    /// ascending by `authUserIndex`.
    static func mergeList(existing: [AccountScope], incoming: [AccountScope]) -> [AccountScope] {
        var result = existing
        for candidate in incoming {
            let normEmail = candidate.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if let matchIdx = result.firstIndex(where: { item in
                if item.scopeId == candidate.scopeId {
                    return true
                }
                if !normEmail.isEmpty && item.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normEmail {
                    return true
                }
                return item.authUserIndex == candidate.authUserIndex
            }) {
                let mergedItem = result[matchIdx].merged(with: candidate)
                result[matchIdx] = mergedItem
                // Remove any secondary stale duplicate that matched on another key after enrichment.
                result = result.enumerated().compactMap { idx, elem in
                    if idx == matchIdx { return elem }
                    if elem.scopeId == mergedItem.scopeId || elem.authUserIndex == mergedItem.authUserIndex {
                        return nil
                    }
                    if !normEmail.isEmpty && elem.email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normEmail {
                        return nil
                    }
                    return elem
                }
            } else {
                result.append(candidate)
            }
        }
        result.sort { $0.authUserIndex < $1.authUserIndex }
        return result
    }
}

// MARK: - AuthState

/// Authentication status of the hidden Gemini web session.
nonisolated enum AuthState: Equatable, Sendable {
    /// Initial state before auth probes have completed.
    case unknown
    /// No signed-in Google account is active.
    case signedOut
    /// One or more Google accounts are signed in, with `active` currently selected.
    case signedIn(active: AccountScope, available: [AccountScope])

    /// Currently active signed-in account, if any.
    var activeAccount: AccountScope? {
        guard case .signedIn(let active, _) = self else {
            return nil
        }
        return active
    }

    /// All discovered signed-in accounts, or an empty array when signed out or unknown.
    var availableAccounts: [AccountScope] {
        guard case .signedIn(_, let available) = self else {
            return []
        }
        return available
    }

    /// Whether an authenticated Google account is active.
    var isSignedIn: Bool {
        activeAccount != nil
    }
}

// MARK: - ChallengeBannerState

/// Actionable banner displayed when a mid-session auth challenge, redirect, or bridge fallback occurs.
nonisolated struct ChallengeBannerState: Equatable, Sendable {

    /// Category of interruption encountered by the session bridge.
    nonisolated enum Kind: String, Codable, Equatable, Hashable, Sendable {
        case reauthRequired
        case captchaOrPolicy
        case unexpectedRedirect
        case bridgeFallback
    }

    /// Interruption category controlling the offered recovery actions.
    let kind: Kind
    /// Human-readable description of the challenge or fallback condition.
    let message: String
    /// Optional URL to open in a verification popup or Classic Web Mode.
    let challengeURL: URL?

    init(kind: Kind, message: String, challengeURL: URL? = nil) {
        self.kind = kind
        self.message = message
        self.challengeURL = challengeURL
    }
}

// MARK: - AccountRegistry

/// Single `@MainActor` source of truth managing all discovered signed-in Google `AccountScope`s
/// and the user's last selected `authUserIndex` across Native Main Window, Session Bridge,
/// Quick Mode, Btw, and Classic Web Mode.
@MainActor
final class AccountRegistry {

    static let shared = AccountRegistry()

    private enum StorageKeys {
        static let knownAccounts = "knownSignedInAccounts"
        static let lastActiveAuthUserIndex = "lastActiveAuthUserIndex"
    }

    private let defaults: UserDefaults
    private let notificationCenter: NotificationCenter
    private var clearDataObserver: (any NSObjectProtocol)?

    /// All signed-in Google accounts discovered in the shared WebKit session, sorted by `authUserIndex`.
    private(set) var accounts: [AccountScope]

    /// The `?authuser=N` / `/u/<N>/` index most recently chosen or used by the user.
    private(set) var lastActiveAuthUserIndex: Int?

    /// Invoked whenever `lastActiveAuthUserIndex` transitions to a different account index.
    var onActiveAccountIndexChanged: (@MainActor (Int?) -> Void)?

    /// The `AccountScope` matching `lastActiveAuthUserIndex` (falling back to the first known account).
    var preferredActiveAccount: AccountScope? {
        if let idx = lastActiveAuthUserIndex,
           let matched = accounts.first(where: { $0.authUserIndex == idx }) {
            return matched
        }
        return accounts.first
    }

    /// Canonical `/u/<N>/app` (or `/app`) URL for the user's last selected account.
    var defaultHomeURL: URL {
        GeminiURLRoute.newChat(authUser: lastActiveAuthUserIndex).canonicalURL
    }

    init(
        defaults: UserDefaults = .standard,
        notificationCenter: NotificationCenter = .default
    ) {
        self.defaults = defaults
        self.notificationCenter = notificationCenter
        if let data = defaults.data(forKey: StorageKeys.knownAccounts),
           let decoded = try? JSONDecoder().decode([AccountScope].self, from: data) {
            self.accounts = AccountScope.mergeList(existing: [], incoming: decoded)
        } else {
            self.accounts = []
        }

        if defaults.object(forKey: StorageKeys.lastActiveAuthUserIndex) != nil {
            let stored = defaults.integer(forKey: StorageKeys.lastActiveAuthUserIndex)
            self.lastActiveAuthUserIndex = stored >= 0 ? stored : nil
        } else {
            self.lastActiveAuthUserIndex = nil
        }

        self.clearDataObserver = notificationCenter.addMainActorObserver(
            forName: .browsingDataCleared,
            object: nil
        ) { [weak self] in
            self?.clearAll()
        }
    }

    isolated deinit {
        if let clearDataObserver {
            notificationCenter.removeObserver(clearDataObserver)
        }
    }

    /// Non-destructively merges `active` and `additional` into `accounts`, marks `active.authUserIndex`
    /// as the remembered default account, persists to `UserDefaults`, and returns the canonical `AuthState`.
    @discardableResult
    func recordSignedIn(active: AccountScope, additional: [AccountScope] = []) -> AuthState {
        let mergedList = AccountScope.mergeList(existing: accounts, incoming: additional + [active])
        accounts = mergedList

        let enrichedActive = mergedList.first(where: {
            $0.authUserIndex == active.authUserIndex || $0.scopeId == active.scopeId
        }) ?? active

        setActiveIndex(enrichedActive.authUserIndex)
        persistAccounts()
        return .signedIn(active: enrichedActive, available: mergedList)
    }

    /// Non-destructively merges background-discovered multi-login accounts without altering the active selection.
    /// Returns `true` if `accounts` gained new entries or richer profile metadata.
    @discardableResult
    func mergeDiscoveredAccounts(_ discovered: [AccountScope]) -> Bool {
        guard !discovered.isEmpty else {
            return false
        }
        let mergedList = AccountScope.mergeList(existing: accounts, incoming: discovered)
        guard mergedList != accounts else {
            return false
        }
        accounts = mergedList
        if lastActiveAuthUserIndex == nil, let first = mergedList.first {
            setActiveIndex(first.authUserIndex)
        }
        persistAccounts()
        return true
    }

    /// Explicitly records the user's chosen `authUserIndex` (e.g. from `AccountPopover` or Classic Web Mode).
    func selectAuthUserIndex(_ index: Int) {
        setActiveIndex(max(0, index))
    }

    /// Evicts a single unauthenticated slot, or clears all accounts if `authUserIndex` is `nil` or no accounts remain.
    func handleSignedOut(atAuthUserIndex index: Int? = nil) {
        if let index {
            accounts.removeAll { $0.authUserIndex == index }
            if accounts.isEmpty {
                clearAll()
            } else {
                if lastActiveAuthUserIndex == index {
                    setActiveIndex(accounts.first?.authUserIndex)
                }
                persistAccounts()
            }
        } else {
            clearAll()
        }
    }

    /// Wipes all cached account metadata and active index (invoked when clearing browsing data or signing out).
    func clearAll() {
        accounts = []
        defaults.removeObject(forKey: StorageKeys.knownAccounts)
        setActiveIndex(nil)
    }

    private func setActiveIndex(_ newIndex: Int?) {
        let clamped = newIndex.flatMap { $0 >= 0 ? $0 : nil }
        let changed = clamped != lastActiveAuthUserIndex
        lastActiveAuthUserIndex = clamped
        if let clamped {
            defaults.set(clamped, forKey: StorageKeys.lastActiveAuthUserIndex)
        } else {
            defaults.removeObject(forKey: StorageKeys.lastActiveAuthUserIndex)
        }
        if changed {
            onActiveAccountIndexChanged?(clamped)
        }
    }

    private func persistAccounts() {
        if accounts.isEmpty {
            defaults.removeObject(forKey: StorageKeys.knownAccounts)
        } else if let data = try? JSONEncoder().encode(accounts) {
            defaults.set(data, forKey: StorageKeys.knownAccounts)
        }
    }
}
