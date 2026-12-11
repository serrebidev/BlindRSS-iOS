// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import Security
import SwiftData

/// Hosted providers (desktop Online Accounts and Providers). Miniflux has
/// its own REST API; Inoreader, The Old Reader, and BazQux all speak the
/// Google Reader API, so one client covers those three.
/// Synced items are mirrored into the local SwiftData library with
/// provider-prefixed ids ("miniflux:123", "greader:inoreader:456").
/// Read and favorite changes are queued on the article itself (#7),
/// pushed at once and again at the start of every sync until the
/// provider accepts them, and refresh reconciles the server's values
/// into every field that is not still pending.
enum HostedProviderKind: String, CaseIterable, Identifiable {
    case miniflux, inoreader, theOldReader, bazqux
    var id: String { rawValue }
    var title: String {
        switch self {
        case .miniflux: return "Miniflux"
        case .inoreader: return "Inoreader"
        case .theOldReader: return "The Old Reader"
        case .bazqux: return "BazQux"
        }
    }
    /// The Old Reader and BazQux exchange an email and password for a
    /// Google Reader auth token (ClientLogin); Miniflux keeps its API
    /// token and Inoreader needs its own OAuth flow (#13).
    var supportsCredentialLogin: Bool { self == .theOldReader || self == .bazqux }
    /// Inoreader signs in with OAuth using the user's own app
    /// credentials (#6); a pasted GoogleLogin token still works as a
    /// fallback when no app credentials are stored.
    var supportsOAuth: Bool { self == .inoreader }
    var defaultBaseURL: String {
        switch self {
        case .miniflux: return ""
        case .inoreader: return "https://www.inoreader.com"
        case .theOldReader: return "https://theoldreader.com"
        case .bazqux: return "https://bazqux.com"
        }
    }
}

/// The hosted token lives in the Keychain, never UserDefaults
/// (BlindRSS-iOS #13). Writes report failure so callers never delete a
/// legacy defaults value or commit metadata for a token that was not
/// actually stored.
enum HostedTokenStore {
    private static let service = "org.serrebidev.BlindRSS.hosted"
    private static let account = "hostedToken"

    /// Process-lifetime fallback for a refused Keychain write (an
    /// unsigned simulator build reports errSecMissingEntitlement):
    /// the value is kept only in memory, never on disk, so a token
    /// rotation mid-sync is not lost just because SecItemAdd failed.
    /// Writes still report false on this path, so callers never
    /// commit account metadata or drop a legacy token for a value
    /// that is not durably stored; a later successful Keychain
    /// write replaces the fallback.
    private static var memoryFallbacks: [String: String] = [:]
    private static let fallbackLock = NSLock()

    private static func query(account: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read() -> String? { read(account: account) }

    static func read(account: String) -> String? {
        fallbackLock.lock()
        let fallback = memoryFallbacks[account]
        fallbackLock.unlock()
        if let fallback { return fallback }
        var query = self.query(account: account)
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String) -> Bool { write(value, account: account) }

    @discardableResult
    static func write(_ value: String, account: String) -> Bool {
        let query = self.query(account: account)
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else {
            fallbackLock.lock()
            memoryFallbacks.removeValue(forKey: account)
            fallbackLock.unlock()
            return true
        }
        guard let data = value.data(using: .utf8) else { return false }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let stored = SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
        fallbackLock.lock()
        if stored {
            memoryFallbacks.removeValue(forKey: account)
        } else {
            memoryFallbacks[account] = value
        }
        fallbackLock.unlock()
        return stored
    }

    static func clear() { clear(account: account) }

    static func clear(account: String) {
        fallbackLock.lock()
        memoryFallbacks.removeValue(forKey: account)
        fallbackLock.unlock()
        SecItemDelete(query(account: account) as CFDictionary)
    }
}

/// Inoreader app credentials and OAuth tokens (#6). The app id, app
/// key, access token, and refresh token are secrets and live only in
/// the Keychain, each under its own account name in the hosted
/// service; the expiry date carries no secret and is kept in
/// UserDefaults beside the other hosted metadata.
enum InoreaderCredentialStore {
    static let appIDAccount = "inoreaderAppID"
    static let appKeyAccount = "inoreaderAppKey"
    static let refreshTokenAccount = "inoreaderRefreshToken"

    static var appID: String { HostedTokenStore.read(account: appIDAccount) ?? "" }
    static var appKey: String { HostedTokenStore.read(account: appKeyAccount) ?? "" }
    static var refreshToken: String { HostedTokenStore.read(account: refreshTokenAccount) ?? "" }

    @discardableResult
    static func writeAppID(_ value: String) -> Bool {
        HostedTokenStore.write(value, account: appIDAccount)
    }

    @discardableResult
    static func writeAppKey(_ value: String) -> Bool {
        HostedTokenStore.write(value, account: appKeyAccount)
    }

    @discardableResult
    static func writeRefreshToken(_ value: String) -> Bool {
        HostedTokenStore.write(value, account: refreshTokenAccount)
    }

    static func clear() {
        HostedTokenStore.clear(account: appIDAccount)
        HostedTokenStore.clear(account: appKeyAccount)
        HostedTokenStore.clear(account: refreshTokenAccount)
    }
}

struct HostedConfig {
    var kind: HostedProviderKind
    var baseURL: String
    var username: String
    var token: String
    /// Inoreader OAuth (#6): the user's own app credentials and the
    /// refresh token they buy. Empty for every other provider and for
    /// a pasted-token Inoreader sign-in. Defaults keep every existing
    /// initializer call site working unchanged.
    var inoreaderAppID: String = ""
    var inoreaderAppKey: String = ""
    var inoreaderRefreshToken: String = ""
    var inoreaderTokenExpiresAt: Date? = nil

    static func load() -> HostedConfig? {
        let defaults = UserDefaults.standard
        guard let raw = defaults.string(forKey: "hosted.kind"),
              let kind = HostedProviderKind(rawValue: raw) else { return nil }
        var token = HostedTokenStore.read() ?? ""
        if token.isEmpty, let legacy = defaults.string(forKey: "hosted.token"), !legacy.isEmpty {
            // One-time migration: the defaults copy goes only after a
            // confirmed Keychain write, so a Keychain failure can never
            // lose a working Miniflux token.
            token = legacy
            if HostedTokenStore.write(legacy) {
                defaults.removeObject(forKey: "hosted.token")
            }
        }
        let expiry = defaults.double(forKey: "hosted.inoreaderTokenExpiresAt")
        return HostedConfig(kind: kind,
                            baseURL: defaults.string(forKey: "hosted.baseURL") ?? kind.defaultBaseURL,
                            username: defaults.string(forKey: "hosted.username") ?? "",
                            token: token,
                            inoreaderAppID: InoreaderCredentialStore.appID,
                            inoreaderAppKey: InoreaderCredentialStore.appKey,
                            inoreaderRefreshToken: InoreaderCredentialStore.refreshToken,
                            inoreaderTokenExpiresAt: expiry > 0 ? Date(timeIntervalSince1970: expiry) : nil)
    }

    /// Token first, metadata only on a confirmed Keychain write, so the
    /// stored account is never metadata pointing at a missing token.
    /// The Inoreader app credentials ride along the same way: an
    /// empty value clears that Keychain item, so switching provider
    /// can never leave the previous service's app credentials behind.
    @discardableResult
    func save() -> Bool {
        guard HostedTokenStore.write(token) else { return false }
        let credentialsStored = InoreaderCredentialStore.writeAppID(inoreaderAppID)
            && InoreaderCredentialStore.writeAppKey(inoreaderAppKey)
            && InoreaderCredentialStore.writeRefreshToken(inoreaderRefreshToken)
        guard credentialsStored else { return false }
        let defaults = UserDefaults.standard
        defaults.set(kind.rawValue, forKey: "hosted.kind")
        defaults.set(baseURL, forKey: "hosted.baseURL")
        defaults.set(username, forKey: "hosted.username")
        defaults.removeObject(forKey: "hosted.token")
        if let inoreaderTokenExpiresAt {
            defaults.set(inoreaderTokenExpiresAt.timeIntervalSince1970,
                         forKey: "hosted.inoreaderTokenExpiresAt")
        } else {
            defaults.removeObject(forKey: "hosted.inoreaderTokenExpiresAt")
        }
        return true
    }

    /// Stores a refreshed OAuth token triple without touching the
    /// saved account metadata: the provider kind, hosts, and app
    /// credentials are unchanged, only the tokens rotate (#6).
    @discardableResult
    static func saveOAuthTokens(accessToken: String, refreshToken: String,
                                expiresAt: Date?) -> Bool {
        // Both writes run even when one is refused (a refused
        // Keychain write falls back to memory in HostedTokenStore):
        // short-circuiting would drop the rotated refresh token
        // whenever the access-token write alone failed.
        let accessStored = HostedTokenStore.write(accessToken)
        let refreshStored = InoreaderCredentialStore.writeRefreshToken(refreshToken)
        guard accessStored, refreshStored else { return false }
        let defaults = UserDefaults.standard
        if let expiresAt {
            defaults.set(expiresAt.timeIntervalSince1970, forKey: "hosted.inoreaderTokenExpiresAt")
        } else {
            defaults.removeObject(forKey: "hosted.inoreaderTokenExpiresAt")
        }
        return true
    }

    /// Drops the OAuth tokens after the provider rejects the refresh
    /// token (invalid_grant): the device is signed out of Inoreader,
    /// but the app credentials and the library stay, so signing in
    /// again is one web flow, not a re-type (#6).
    static func clearOAuthTokens() {
        HostedTokenStore.clear()
        HostedTokenStore.clear(account: InoreaderCredentialStore.refreshTokenAccount)
        UserDefaults.standard.removeObject(forKey: "hosted.inoreaderTokenExpiresAt")
    }

    static func clear() {
        let kind = UserDefaults.standard.string(forKey: "hosted.kind")
        HostedTokenStore.clear()
        InoreaderCredentialStore.clear()
        if let kind { HostedPagingStore.clear(kindRaw: kind) }
        for key in ["hosted.kind", "hosted.baseURL", "hosted.username", "hosted.token",
                    "hosted.inoreaderTokenExpiresAt"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// A credential sign-in failure the settings screen can speak as-is.
/// No case carries the password, so an error can never leak it into a
/// status message or a log.
enum HostedLoginError: LocalizedError, Equatable {
    case unsupportedProvider(String)
    case missingCredentials(String)
    case rejected(String)
    case httpStatus(String, Int)
    case noToken(String)
    case cancelled(String)
    case invalidState(String)
    case denied(String, String)
    case invalidGrant(String)
    case missingAppCredentials(String)

    var errorDescription: String? {
        switch self {
        case .unsupportedProvider(let name):
            return "\(name) does not support email and password sign-in here."
        case .missingCredentials(let name):
            return "Enter the email address and password for \(name), or paste an auth token instead."
        case .rejected(let name):
            return "\(name) rejected that email address or password. Nothing was saved."
        case .httpStatus(let name, let status):
            return "\(name) sign-in failed with HTTP \(status). Nothing was saved."
        case .noToken(let name):
            return "\(name) answered the sign-in without an auth token. Nothing was saved."
        case .cancelled(let name):
            return "\(name) sign-in was cancelled. Nothing was saved."
        case .invalidState(let name):
            return "\(name) sign-in answer did not match this attempt, so it was ignored. Nothing was saved."
        case .denied(let name, let reason):
            return "\(name) sign-in was refused (\(reason)). Nothing was saved."
        case .invalidGrant(let name):
            return "\(name) sign-in has expired and this device is now signed out of \(name). Sign in again to reconnect. Your local articles were kept."
        case .missingAppCredentials(let name):
            return "Enter your \(name) App ID and App Key first, then sign in. Nothing was saved."
        }
    }
}

/// Inoreader OAuth 2.0 (#6), mirroring the desktop's
/// core/inoreader_oauth.py with the iOS redirect instead of the
/// desktop loopback listener: the user registers their own Inoreader
/// app with the redirect blindrss://inoreader/oauth, so the app id
/// and app key are the user's own settings values, never constants
/// in this app. Pure URL, form, and answer parsing lives here so
/// fake-provider tests cover it without a web session.
enum InoreaderOAuth {
    static let authorizationEndpoint = "https://www.inoreader.com/oauth2/auth"
    static let tokenEndpoint = "https://www.inoreader.com/oauth2/token"
    static let redirectURI = "blindrss://inoreader/oauth"
    static let callbackScheme = "blindrss"
    static let scope = "read write"

    struct Tokens: Equatable, Sendable {
        var accessToken: String
        var refreshToken: String?
        var expiresIn: Int
        var expiresAt: Date?
    }

    static func authorizationURL(appID: String, state: String) -> URL? {
        var components = URLComponents(string: authorizationEndpoint)
        components?.queryItems = [
            URLQueryItem(name: "client_id", value: appID),
            URLQueryItem(name: "redirect_uri", value: redirectURI),
            URLQueryItem(name: "response_type", value: "code"),
            URLQueryItem(name: "scope", value: scope),
            URLQueryItem(name: "state", value: state),
        ]
        return components?.url
    }

    /// The web session's answer: our scheme, our host, our path, the
    /// exact state this attempt sent, then the code. Anything else is
    /// refused before a code can be exchanged (#6 CSRF check).
    static func parseRedirect(_ url: URL, expectedState: String) -> Result<String, HostedLoginError> {
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              components.scheme == callbackScheme,
              components.host == "inoreader",
              components.path == "/oauth" else {
            return .failure(.denied("Inoreader", "unexpected redirect address"))
        }
        let items = Dictionary((components.queryItems ?? []).compactMap { item in
            item.value.map { (item.name, $0) }
        }, uniquingKeysWith: { first, _ in first })
        if let error = items["error"], !error.isEmpty {
            return .failure(.denied("Inoreader", error))
        }
        guard items["state"] == expectedState else {
            return .failure(.invalidState("Inoreader"))
        }
        guard let code = items["code"], !code.isEmpty else {
            return .failure(.denied("Inoreader", "no authorization code"))
        }
        return .success(code)
    }

    static func exchangeForm(code: String, appID: String, appKey: String) -> [String: String] {
        ["code": code,
         "redirect_uri": redirectURI,
         "client_id": appID,
         "client_secret": appKey,
         "grant_type": "authorization_code"]
    }

    static func refreshForm(appID: String, appKey: String, refreshToken: String) -> [String: String] {
        ["client_id": appID,
         "client_secret": appKey,
         "grant_type": "refresh_token",
         "refresh_token": refreshToken]
    }

    static func parseTokenResponse(_ data: Data, now: Date = Date()) -> Tokens? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let access = root["access_token"] as? String, !access.isEmpty else { return nil }
        let expiresIn = (root["expires_in"] as? NSNumber)?.intValue ?? 0
        return Tokens(accessToken: access,
                      refreshToken: root["refresh_token"] as? String,
                      expiresIn: expiresIn,
                      expiresAt: expiresIn > 0 ? now.addingTimeInterval(TimeInterval(expiresIn)) : nil)
    }

    /// The token endpoint's error name, such as invalid_grant when
    /// the refresh token was revoked or expired.
    static func tokenError(_ data: Data) -> String? {
        guard let root = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let error = root["error"] as? String, !error.isEmpty else { return nil }
        return error
    }
}

/// Per-feed and per-view continuation state for loading older hosted
/// articles (#7): a Miniflux offset, or a Google Reader continuation
/// token, plus whether the provider said there is nothing older.
/// Kept in a UserDefaults side-store, never the SwiftData schema, and
/// holding no credential — a lost state only re-fetches a page that
/// deduplication then drops.
struct HostedPagingState: Codable, Equatable, Sendable {
    var offset = 0
    var continuation: String?
    var exhausted = false
    var seeded = false
}

enum HostedPagingStore {
    private static let defaultsKey = "hosted.paging.v1"

    static func feedKey(kind: HostedProviderKind, feedID: String) -> String {
        "\(kind.rawValue):feed:\(feedID)"
    }

    static func viewKey(kind: HostedProviderKind, view: String) -> String {
        "\(kind.rawValue):view:\(view)"
    }

    static func state(forKey key: String) -> HostedPagingState {
        allStates()[key] ?? HostedPagingState()
    }

    static func save(_ state: HostedPagingState, forKey key: String) {
        var states = allStates()
        states[key] = state
        persist(states)
    }

    static func clear(kindRaw: String) {
        var states = allStates()
        states = states.filter { !$0.key.hasPrefix("\(kindRaw):") }
        persist(states)
    }

    private static func allStates() -> [String: HostedPagingState] {
        guard let data = UserDefaults.standard.data(forKey: defaultsKey),
              let states = try? JSONDecoder().decode([String: HostedPagingState].self, from: data)
        else { return [:] }
        return states
    }

    private static func persist(_ states: [String: HostedPagingState]) {
        guard let data = try? JSONEncoder().encode(states) else { return }
        UserDefaults.standard.set(data, forKey: defaultsKey)
    }
}

/// What one Load Older request fetched and added (#7).
struct HostedLoadOlderResult: Sendable {
    var added = 0
    var fetched = 0
    var hasMore = true
}

/// A hosted subscription failure the UI can speak as-is. Every case
/// says the local library was left alone, because subscription writes
/// are remote-first: nothing local changes until the server confirms
/// (BlindRSS-iOS #8). No case carries a token.
enum HostedSubscriptionError: LocalizedError {
    case missingToken(String)
    case wrongAccount(String)
    case httpStatus(String, String, Int)
    case notOnServer(String)
    case unreadableFeedID(String)

    var errorDescription: String? {
        switch self {
        case .missingToken(let name):
            return "The \(name) account on this device has no saved token, so nothing was changed. Sign in again under Online Account."
        case .wrongAccount(let title):
            return "\(title) belongs to a hosted account that is not the one signed in on this device, so nothing was changed."
        case .httpStatus(let name, let action, let status):
            return "\(name) could not \(action): HTTP \(status). Nothing was changed on this device."
        case .notOnServer(let name):
            return "\(name) accepted the request but the subscription does not appear on the server, so nothing was added on this device."
        case .unreadableFeedID(let title):
            return "The stored server identifier for \(title) cannot be read, so nothing was changed."
        }
    }
}

/// A hosted category rename or delete failure the UI can speak
/// as-is. Branch names arrive already spoken (full path segments
/// joined by commas). Every case says what actually happened on
/// the provider and on this device; a partially applied provider
/// change is never described as "nothing was changed". No case
/// carries a token.
enum HostedCategoryError: LocalizedError {
    case wrongAccount
    case missingAccount
    case hostedUncategorized(String)
    case invalidRename(String, String)
    case destinationExists(String, String)
    case destinationExistsOnServer(String, String, String)
    case inoreaderNested(String)
    case staleMirror(String, String)
    case http(String, String, Int)
    case unreadable(String, String)
    case failedRolledBack(String, String, String)
    case failedRollbackFailed(String, String, String)
    case emptyDeleteFailed(String, String)

    var errorDescription: String? {
        switch self {
        case .wrongAccount:
            return "This category holds feeds from a hosted account that is not the one signed in on this device, so nothing was changed."
        case .missingAccount:
            return "This category holds hosted feeds but no hosted account is signed in on this device, so nothing was changed. Sign in under Online Account, or sync first."
        case .hostedUncategorized(let name):
            return "Uncategorized on \(name) cannot be renamed or deleted from here. Move its feeds into a category one by one instead. Nothing was changed."
        case .invalidRename(let old, let new):
            return "Category \(old) was not renamed to \(new). Choose a new name that is different and is not Uncategorized. Nothing was changed."
        case .destinationExists(let old, let new):
            return "Category \(old) was not renamed: \(new) already exists or sits inside it. Nothing was changed."
        case .destinationExistsOnServer(let name, let old, let new):
            return "Category \(old) was not renamed: \(new) already exists on \(name). Nothing was changed."
        case .inoreaderNested(let new):
            return "Inoreader folder names cannot contain slashes, so \(new) cannot be used as an Inoreader folder. Nested categories are not supported for Inoreader folders. Nothing was changed."
        case .staleMirror(let name, let branch):
            return "\(name) does not match this device for category \(branch), so nothing was changed. Sync first, then try again."
        case .http(let name, let action, let status):
            return "\(name) could not \(action): HTTP \(status). Nothing was changed on this device."
        case .unreadable(let name, let action):
            return "\(name) could not \(action), and its answer could not be verified. Nothing was changed on this device."
        case .failedRolledBack(let name, let branch, let action):
            return "\(name) could not \(action) category \(branch). The provider was restored and nothing was changed on this device."
        case .failedRollbackFailed(let name, let branch, let action):
            return "\(name) could not \(action) category \(branch), and the provider could not be fully restored. The provider may be partly changed, but nothing was changed on this device. Sync to reconcile."
        case .emptyDeleteFailed(let name, let branch):
            return "Your feeds are safe in Uncategorized on \(name) and on this device, but an empty category from \(branch) was left on \(name). No feeds were deleted."
        }
    }
}

@MainActor
final class HostedSync {
    private let session: URLSession

    /// The session is injectable so tests can answer provider requests
    /// with fake responses instead of real accounts (#13).
    init(session: URLSession = .shared) { self.session = session }
    /// Automatic refreshes stay silent; LibraryStore speaks the total.
    var quiet = false

    /// The config a refresh produced during this operation, keyed by
    /// the config it was refreshed from. Callers pass their original
    /// (pre-rotation) config to every request of a sync, so without
    /// this each later request would refresh again — with the
    /// already-rotated-out refresh token. The in-memory entry is
    /// authoritative for the rest of the operation; the Keychain
    /// copy serves later operations.
    private var refreshedOAuthConfig: (source: HostedConfig, refreshed: HostedConfig)?

    private func cachedRefreshedConfig(for config: HostedConfig) -> HostedConfig? {
        guard let entry = refreshedOAuthConfig,
              entry.source.kind == config.kind,
              entry.source.inoreaderAppID == config.inoreaderAppID,
              entry.source.inoreaderAppKey == config.inoreaderAppKey,
              entry.source.inoreaderRefreshToken == config.inoreaderRefreshToken
        else { return nil }
        return entry.refreshed
    }

    private func announce(_ message: String) {
        if !quiet { Announcer.announce(message) }
    }

    /// Pushes queued read/favorite changes first, then pulls feeds and
    /// latest entries into the local library. A push the provider
    /// refuses or never answers does not stop the pull: the change
    /// stays pending on its article, refresh leaves that field alone,
    /// and the next sync tries again. Returns new count.
    /// `pushChanges` is off only for validating an unsaved candidate
    /// account in Settings: queued changes are never written to a
    /// server the user has not actually saved.
    @discardableResult
    func sync(config: HostedConfig, in context: ModelContext,
              pushChanges: Bool = true) async throws -> Int {
        let waiting = pushChanges ? await pushPending(config: config, in: context) : 0
        let added: Int
        switch config.kind {
        case .miniflux: added = try await syncMiniflux(config: config, in: context)
        default: added = try await syncGReader(config: config, in: context)
        }
        if waiting > 0 {
            announce("\(waiting) read or favorite changes could not reach \(config.kind.title) yet. "
                     + "They are saved on this device and will sync on a later refresh.")
        }
        return added
    }

    // MARK: Read and favorite outbox (#7)

    /// One push at a time across every HostedSync: Miniflux favorites
    /// are a toggle, so two overlapping pushes could toggle one twice.
    private static var pushInFlight = false

    /// The provider's own id for a mirrored article, or nil when the
    /// article does not belong to this account. This prefix guard is
    /// what stops a single stored account from ever sending another
    /// provider's (or a local feed's) ids to the active server;
    /// non-matching pending changes are left queued untouched.
    nonisolated static func remoteArticleID(_ articleID: String,
                                            for kind: HostedProviderKind) -> String? {
        if kind == .miniflux {
            guard articleID.hasPrefix("miniflux:") else { return nil }
            let raw = String(articleID.dropFirst("miniflux:".count))
            // Entry ids are integers; anything else is not a Miniflux
            // article this app mirrored (a feed-scoped local id, say).
            guard let id = Int(raw), id > 0 else { return nil }
            return String(id)
        }
        let prefix = "greader:\(kind.rawValue):"
        guard articleID.hasPrefix(prefix) else { return nil }
        let raw = String(articleID.dropFirst(prefix.count))
        return raw.isEmpty ? nil : raw
    }

    /// Applies the server's read/favorite values to a stored article,
    /// field by field, skipping any field this device still owes the
    /// provider. Writes only real changes, so an unchanged refresh
    /// does not dirty every synced article.
    static func reconcile(_ article: Article, remoteRead: Bool, remoteFavorite: Bool) {
        if article.pendingHostedRead == nil, article.isRead != remoteRead {
            article.isRead = remoteRead
        }
        if article.pendingHostedFavorite == nil, article.isFavorite != remoteFavorite {
            article.isFavorite = remoteFavorite
        }
    }

    /// Sends every queued change that belongs to this account, in the
    /// desktop providers' batches of 200 (providers/miniflux.py,
    /// providers/theoldreader.py and family). A pending value is
    /// cleared only after the provider accepts it and only if the
    /// user has not changed it again while the request was in flight.
    /// Returns how many of this account's changes are still waiting.
    @discardableResult
    func pushPending(config: HostedConfig, in context: ModelContext) async -> Int {
        while Self.pushInFlight {
            try? await Task.sleep(nanoseconds: 50_000_000)
        }
        Self.pushInFlight = true
        defer { Self.pushInFlight = false }

        let queued = (try? context.fetch(FetchDescriptor<Article>(
            predicate: #Predicate { $0.pendingHostedRead != nil || $0.pendingHostedFavorite != nil }))) ?? []
        let mine: [(article: Article, remoteID: String)] = queued.compactMap { article in
            Self.remoteArticleID(article.id, for: config.kind).map { (article, $0) }
        }
        guard !mine.isEmpty else { return 0 }
        if config.kind == .miniflux {
            await pushMiniflux(mine, config: config)
        } else {
            await pushGReader(mine, config: config)
        }
        try? context.save()
        return mine.reduce(0) { total, item in
            total + (item.article.pendingHostedRead == nil ? 0 : 1)
                + (item.article.pendingHostedFavorite == nil ? 0 : 1)
        }
    }

    /// Clears a pending read value the provider accepted, unless the
    /// user changed it again while the request was in flight.
    private func acceptedRead(_ article: Article, sent: Bool) {
        if article.pendingHostedRead == sent { article.pendingHostedRead = nil }
    }

    private func acceptedFavorite(_ article: Article, sent: Bool) {
        if article.pendingHostedFavorite == sent { article.pendingHostedFavorite = nil }
    }

    /// Miniflux writes, matching the desktop provider: read state in
    /// batches through PUT /v1/entries (mark-all-read goes through the
    /// same per-article batches, never a feed or account mark-all, so
    /// articles outside the list the user marked are never touched),
    /// and favorites one at a time because the API only toggles a
    /// bookmark, so the current server value is read first and the
    /// toggle sent only when it differs. One failed batch or article
    /// stays pending and does not stop the rest.
    private func pushMiniflux(_ mine: [(article: Article, remoteID: String)],
                              config: HostedConfig) async {
        for read in [true, false] {
            let items = mine.filter { $0.article.pendingHostedRead == read }
            for chunk in Self.chunks(items, of: 200) {
                let ids = chunk.compactMap { Int($0.remoteID) }
                guard ids.count == chunk.count else { continue }
                do {
                    try await send(config: config, path: "/v1/entries", method: "PUT",
                                   json: ["entry_ids": ids, "status": read ? "read" : "unread"])
                    for item in chunk { acceptedRead(item.article, sent: read) }
                } catch {
                    continue
                }
            }
        }
        for item in mine {
            guard let favorite = item.article.pendingHostedFavorite else { continue }
            do {
                let entry: MFEntry = try await request(
                    config: config, path: "/v1/entries/\(item.remoteID)", decode: MFEntry.self)
                if entry.starred != favorite {
                    try await send(config: config,
                                   path: "/v1/entries/\(item.remoteID)/bookmark", method: "PUT")
                }
                acceptedFavorite(item.article, sent: favorite)
            } catch {
                continue
            }
        }
    }

    /// Google Reader writes, matching the desktop Inoreader, The Old
    /// Reader, and BazQux providers: POST edit-tag with one i field
    /// per item and a (add) or r (remove) for the read or starred
    /// state, in batches of 200. Mark-all-read uses the same
    /// per-article batches, never mark-all-as-read on a stream, so
    /// only the articles the user actually marked are touched.
    private func pushGReader(_ mine: [(article: Article, remoteID: String)],
                             config: HostedConfig) async {
        for isReadField in [true, false] {
            let state = isReadField ? "user/-/state/com.google/read"
                                    : "user/-/state/com.google/starred"
            for value in [true, false] {
                let items = mine.filter {
                    (isReadField ? $0.article.pendingHostedRead
                                 : $0.article.pendingHostedFavorite) == value
                }
                for chunk in Self.chunks(items, of: 200) {
                    var pairs = chunk.map { ("i", $0.remoteID) }
                    pairs.append((value ? "a" : "r", state))
                    do {
                        try await send(config: config, path: "/reader/api/0/edit-tag",
                                       method: "POST", form: pairs)
                        for item in chunk {
                            if isReadField {
                                acceptedRead(item.article, sent: value)
                            } else {
                                acceptedFavorite(item.article, sent: value)
                            }
                        }
                    } catch {
                        continue
                    }
                }
            }
        }
    }

    nonisolated static func chunks<T>(_ items: [T], of size: Int) -> [[T]] {
        guard size > 0, !items.isEmpty else { return [] }
        return stride(from: 0, to: items.count, by: size).map {
            Array(items[$0..<min($0 + size, items.count)])
        }
    }

    // MARK: Miniflux (https://miniflux.app/docs/api.html)

    private struct MFFeed: Decodable, Sendable { let id: Int; let title: String; let site_url: String?; let feed_url: String; let category: MFCat? }
    private struct MFCat: Decodable, Sendable { let id: Int; let title: String }
    private struct MFEntries: Decodable, Sendable { let entries: [MFEntry] }
    private struct MFEntry: Decodable, Sendable {
        let id: Int; let feed_id: Int; let title: String; let url: String; let content: String?
        let published_at: String?; let author: String?; let status: String
        let starred: Bool; let enclosures: [MFEnclosure]?
    }
    private struct MFEnclosure: Decodable, Sendable { let url: String; let mime_type: String? }

    /// Finds a Miniflux category by title (case-insensitive, like the
    /// desktop) or creates it. Miniflux feeds always have a real
    /// category, so "Uncategorized" is one too.
    private func minifluxCategory(_ title: String, config: HostedConfig) async throws -> MFCat {
        let categories = try await request(config: config, path: "/v1/categories", decode: [MFCat].self)
        if let existing = categories.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            return existing
        }
        return try await request(config: config, path: "/v1/categories", decode: MFCat.self,
                                 method: "POST", body: ["title": title])
    }

    /// Miniflux sync. The old version fetched entries feed by feed: with
    /// 698 feeds that is 698 sequential requests and it looks frozen.
    /// This uses the global entries endpoint in pages of 500 instead:
    /// newest 2,000 entries in four requests, grouped by feed_id locally.
    private func syncMiniflux(config: HostedConfig, in context: ModelContext) async throws -> Int {
        let feeds: [MFFeed] = try await request(config: config, path: "/v1/feeds", decode: [MFFeed].self)
        // One fetch for all existing feeds, not one full-table fetch per
        // feed (698 fetches on the reference account before this fix).
        var feedsByID = fetchAllFeedsByID(in: context)
        for mfeed in feeds {
            let feedID = "miniflux:\(mfeed.id)"
            let category = mfeed.category?.title ?? Category.uncategorized
            if let existing = feedsByID[feedID] {
                Self.reconcile(existing, title: mfeed.title, url: mfeed.feed_url, category: category)
            } else {
                let feed = Feed(id: feedID, url: mfeed.feed_url, title: mfeed.title,
                                category: category)
                context.insert(feed)
                feedsByID[feedID] = feed
            }
        }
        // The list response above is one complete, decoded answer, so a
        // feed missing from it was unsubscribed on the server (#8).
        Self.pruneServerRemoved(config: config, serverIDs: Set(feeds.map { "miniflux:\($0.id)" }),
                                feedsByID: &feedsByID, in: context)
        try context.save()
        announce("Found \(feeds.count) feeds. Fetching articles.")

        let pageSize = 500
        let maxEntries = 2000
        var fetched = 0
        var added = 0
        // Per-feed article dictionaries, built once per sync: replaces a
        // linear scan of each feed's articles per entry.
        var articlesByFeedID: [String: [String: Article]] = [:]
        // Deletion tombstones, loaded once (#9): hosted sync used to
        // ignore them entirely, so even a soft-deleted article came
        // back on the next sync.
        let tombstones = DeletionTombstones.indexesByFeedID(in: context)
        while fetched < maxEntries {
            let page: MFEntries = try await request(
                config: config,
                path: "/v1/entries?order=published_at&direction=desc&limit=\(pageSize)&offset=\(fetched)",
                decode: MFEntries.self)
            if page.entries.isEmpty { break }
            let ambiguousByFeedID = Dictionary(
                grouping: page.entries, by: { "miniflux:\($0.feed_id)" }
            ).mapValues { entries in
                DeletionTombstoneIndex.ambiguousURLs(
                    entries.map { (id: "miniflux:\($0.id)", url: $0.url) })
            }
            for entry in page.entries {
                guard let feed = feedsByID["miniflux:\(entry.feed_id)"] else { continue }
                if articlesByFeedID[feed.id] == nil {
                    var dict: [String: Article] = [:]
                    for article in feed.articles { dict[article.id] = article }
                    articlesByFeedID[feed.id] = dict
                }
                let articleID = "miniflux:\(entry.id)"
                if tombstones[feed.id]?.suppressesID(articleID: articleID) == true { continue }
                if let existing = articlesByFeedID[feed.id]?[articleID] {
                    // The server wins field by field, except a change
                    // this device still owes it (#7).
                    Self.reconcile(existing, remoteRead: entry.status == "read",
                                   remoteFavorite: entry.starred)
                    continue
                }
                if tombstones[feed.id]?.suppressesURL(
                    entry.url, ambiguous: ambiguousByFeedID[feed.id] ?? []) == true { continue }
                let article = Self.insertMinifluxArticle(entry, into: feed, in: context)
                articlesByFeedID[feed.id]?[articleID] = article
                added += 1
            }
            fetched += page.entries.count
            try context.save()
            announce("Fetched \(fetched) articles.")
            if page.entries.count < pageSize { break }
        }
        // Seed the view's Load Older offset (#7) where this sync
        // stopped, so the first older page continues instead of
        // re-fetching the newest 2,000. A deeper offset the user
        // already paged to is preserved (audit 3298 finding 2):
        // sync only ever advances the saved position, never pulls
        // it back to where this sync stopped.
        let allKey = HostedPagingStore.viewKey(kind: .miniflux, view: "all")
        HostedPagingStore.save(
            Self.minifluxSyncSeed(existing: HostedPagingStore.state(forKey: allKey),
                                  fetched: fetched, maxEntries: maxEntries),
            forKey: allKey)
        announce("Miniflux sync complete. \(added) new articles from \(feeds.count) feeds.")
        return added
    }

    // MARK: Google Reader API (Inoreader, The Old Reader, BazQux)

    private struct GRSubs: Decodable, Sendable { let subscriptions: [GRSub] }
    private struct GRSub: Decodable, Sendable { let id: String; let title: String; let url: String?; let categories: [GRSubCat]? }
    private struct GRSubCat: Decodable, Sendable { let label: String? }
    private struct GRItems: Decodable, Sendable { let items: [GRItem]?; let continuation: String? }
    private struct GRItem: Decodable, Sendable {
        let id: String; let title: String?; let published: Int?
        let canonical: [GRLink]?; let alternate: [GRLink]?
        let summary: GRContent?; let content: GRContent?
        let author: String?; let enclosure: [GRLink]?
        let categories: [String]?
        let origin: GROrigin?
    }
    private struct GROrigin: Decodable, Sendable { let streamId: String?; let title: String? }
    private struct GRLink: Decodable, Sendable { let href: String?; let type: String? }
    private struct GRContent: Decodable, Sendable { let content: String? }

    private func syncGReader(config: HostedConfig, in context: ModelContext) async throws -> Int {
        let subs: GRSubs = try await request(config: config, path: "/reader/api/0/subscription/list?output=json", decode: GRSubs.self)
        var feedsByID = fetchAllFeedsByID(in: context)
        var added = 0
        // Deletion tombstones, loaded once (#9), as in Miniflux sync.
        let tombstones = DeletionTombstones.indexesByFeedID(in: context)
        // Reconcile every subscription first: the list is one complete,
        // decoded answer, so titles, categories, and server-side
        // unsubscribes are settled before any per-feed fetch can fail (#8).
        for sub in subs.subscriptions {
            let feedID = "greader:\(config.kind.rawValue):\(sub.id)"
            let category = sub.categories?.first?.label ?? Category.uncategorized
            if let existing = feedsByID[feedID] {
                Self.reconcile(existing, title: sub.title, url: sub.url ?? "", category: category)
            } else {
                let feed = Feed(id: feedID, url: sub.url ?? "", title: sub.title, category: category)
                context.insert(feed)
                feedsByID[feedID] = feed
            }
        }
        Self.pruneServerRemoved(config: config,
                                serverIDs: Set(subs.subscriptions.map { "greader:\(config.kind.rawValue):\($0.id)" }),
                                feedsByID: &feedsByID, in: context)
        try context.save()
        for sub in subs.subscriptions {
            guard let feed = feedsByID["greader:\(config.kind.rawValue):\(sub.id)"] else { continue }
            added += try await importGReaderItems(streamID: sub.id, config: config,
                                                  tombstones: tombstones[feed.id],
                                                  into: feed, in: context)
        }
        try context.save()
        announce("Hosted sync complete. \(added) new articles.")
        return added
    }

    /// Items of one Google Reader stream (#8 import, #7 reconcile,
    /// #9 tombstones): a known article takes the server's read and
    /// favorite state field by field, except a change this device
    /// still owes the provider; a deleted article is never
    /// resurrected, by identifier or by link; new items insert with
    /// the server's state. Sync passes the tombstone indexes it
    /// loaded once; a subscribe import loads its one feed's index.
    private func importGReaderItems(streamID: String, config: HostedConfig,
                                    tombstones: DeletionTombstoneIndex? = nil,
                                    into feed: Feed, in context: ModelContext) async throws -> Int {
        let tombstones = tombstones ?? DeletionTombstones.index(feedID: feed.id, in: context)
        let encoded = streamID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? streamID
        let items: GRItems = try await request(config: config, path: "/reader/api/0/stream/contents/\(encoded)?n=50&output=json", decode: GRItems.self)
        let batch = items.items ?? []
        // Seed this feed's Load Older continuation (#7) from the
        // first page, so older paging continues where sync stopped.
        // Only when unseeded: a feed already paged deeper keeps its
        // continuation (audit 3298 finding 2) instead of restarting
        // from the first page on every sync.
        let feedPagingKey = HostedPagingStore.feedKey(kind: config.kind, feedID: feed.id)
        if !HostedPagingStore.state(forKey: feedPagingKey).seeded {
            let continuation = items.continuation.flatMap { $0.isEmpty ? nil : $0 }
            HostedPagingStore.save(
                HostedPagingState(offset: 0, continuation: continuation,
                                  exhausted: continuation == nil, seeded: true),
                forKey: feedPagingKey)
        }
        var feedsByID = [feed.id: feed]
        var knownByFeedID: [String: [String: Article]] = [:]
        return insertGReaderBatch(batch, config: config, fixedFeed: feed,
                                  feedsByID: &feedsByID, knownByFeedID: &knownByFeedID,
                                  tombstonesByFeedID: [feed.id: tombstones], in: context)
    }

    /// Inserts one stream-contents batch with the sync rules (#7
    /// reconcile, #9 tombstones): a known article takes the server's
    /// read and favorite state field by field, except a change this
    /// device still owes the provider; a deleted article is never
    /// resurrected, by identifier or by link. A fixed feed takes
    /// every item (feed sync and subscribe); a view page routes each
    /// item to its origin feed, creating the mirror when the view
    /// carries an article of a feed this device has not mirrored.
    private func insertGReaderBatch(_ batch: [GRItem], config: HostedConfig, fixedFeed: Feed?,
                                    feedsByID: inout [String: Feed],
                                    knownByFeedID: inout [String: [String: Article]],
                                    tombstonesByFeedID: [String: DeletionTombstoneIndex],
                                    in context: ModelContext) -> Int {
        var tombstonesByFeedID = tombstonesByFeedID
        func targetFeed(for item: GRItem) -> Feed? {
            if let fixedFeed { return fixedFeed }
            guard let streamID = item.origin?.streamId, !streamID.isEmpty else { return nil }
            let feedID = "greader:\(config.kind.rawValue):\(streamID)"
            if let existing = feedsByID[feedID] { return existing }
            let url = streamID.hasPrefix("feed/") ? String(streamID.dropFirst("feed/".count)) : streamID
            let created = Feed(id: feedID, url: url,
                               title: item.origin?.title ?? url)
            context.insert(created)
            feedsByID[feedID] = created
            return created
        }
        // A link shared by two different articles in this batch does
        // not identify an article for tombstone matching (#9).
        var pairsByFeedID: [String: [(id: String, url: String)]] = [:]
        for item in batch {
            guard let feed = targetFeed(for: item) else { continue }
            pairsByFeedID[feed.id, default: []].append(
                (id: "greader:\(config.kind.rawValue):\(item.id)",
                 url: item.canonical?.first?.href ?? item.alternate?.first?.href ?? ""))
        }
        let ambiguousByFeedID = pairsByFeedID.mapValues(DeletionTombstoneIndex.ambiguousURLs)
        var added = 0
        for item in batch {
            guard let feed = targetFeed(for: item) else { continue }
            if knownByFeedID[feed.id] == nil {
                knownByFeedID[feed.id] = Dictionary(feed.articles.map { ($0.id, $0) },
                                                    uniquingKeysWith: { first, _ in first })
            }
            let articleID = "greader:\(config.kind.rawValue):\(item.id)"
            if tombstonesByFeedID[feed.id] == nil {
                tombstonesByFeedID[feed.id] = DeletionTombstones.index(feedID: feed.id, in: context)
            }
            let tombstones = tombstonesByFeedID[feed.id] ?? DeletionTombstoneIndex()
            // A deleted article stays deleted (#9), checked before
            // reconciliation so a page can neither resurrect it nor
            // touch its state.
            if tombstones.suppressesID(articleID: articleID) { continue }
            let cats = item.categories ?? []
            let remoteRead = cats.contains(where: { $0.hasSuffix("/state/com.google/read") })
            let remoteFavorite = cats.contains(where: { $0.hasSuffix("/state/com.google/starred") })
            if let existing = knownByFeedID[feed.id]?[articleID] {
                // The server wins field by field, except a change
                // this device still owes it (#7).
                Self.reconcile(existing, remoteRead: remoteRead,
                               remoteFavorite: remoteFavorite)
                continue
            }
            let link = item.canonical?.first?.href ?? item.alternate?.first?.href ?? ""
            // Re-adds only (#9): an upstream id change for the same
            // link must not resurrect a deleted article, while a live
            // article sharing a link keeps reconciling above.
            if tombstones.suppressesURL(link, ambiguous: ambiguousByFeedID[feed.id] ?? []) { continue }
            let article = Article(id: articleID, title: item.title ?? "Untitled", url: link,
                                  content: item.content?.content ?? item.summary?.content ?? "",
                                  date: item.published.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                                  author: item.author ?? "",
                                  isRead: remoteRead,
                                  isFavorite: remoteFavorite,
                                  mediaURL: item.enclosure?.first?.href,
                                  mediaType: item.enclosure?.first?.type, feed: feed)
            feed.articles.append(article)
            context.insert(article)
            knownByFeedID[feed.id]?[articleID] = article
            added += 1
        }
        return added
    }

    private static func insertMinifluxArticle(_ entry: MFEntry, into feed: Feed,
                                              in context: ModelContext) -> Article {
        let article = Article(id: "miniflux:\(entry.id)", title: entry.title, url: entry.url,
                              content: entry.content ?? "", dateRaw: entry.published_at ?? "",
                              author: entry.author ?? "", isRead: entry.status == "read",
                              isFavorite: entry.starred,
                              mediaURL: entry.enclosures?.first?.url,
                              mediaType: entry.enclosures?.first?.mime_type, feed: feed)
        article.date = entry.published_at.flatMap(FeedParser.parseDate)
        feed.articles.append(article)
        context.insert(article)
        return article
    }

    /// The "all" view state after a Miniflux sync (audit 3298
    /// finding 2): never moves the saved offset backwards, so a
    /// user who paged deeper than this sync reached keeps that
    /// progress; exhausted stays set once set, and a sync that
    /// reached the server's end marks the (possibly deeper)
    /// position exhausted.
    nonisolated static func minifluxSyncSeed(existing: HostedPagingState,
                                             fetched: Int, maxEntries: Int) -> HostedPagingState {
        let offset = max(existing.seeded ? existing.offset : 0, fetched)
        let exhausted = existing.exhausted
            || (existing.seeded && fetched < maxEntries && offset >= fetched)
            || (!existing.seeded && fetched < maxEntries)
        return HostedPagingState(offset: offset, continuation: nil,
                                 exhausted: exhausted, seeded: true)
    }

    /// Strict percent-encoding for a single query *value* (audit
    /// 3298 finding 4): everything outside the unreserved set is
    /// escaped, so `&`, `=`, `+`, `%`, and friends inside a
    /// continuation token survive the round trip instead of
    /// truncating or corrupting it. `.urlQueryAllowed` leaves
    /// exactly those characters bare.
    nonisolated static func strictQueryValue(_ value: String) -> String {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? value
    }

    // MARK: Load older articles (#7)

    /// One bounded page of older articles for the selected hosted
    /// feed, or for a whole-account view when `feed` is nil (`view`
    /// is the LibrarySelection raw value). Miniflux pages by offset
    /// over its entries endpoint; the Google Reader family pages by
    /// continuation token over stream contents. State lives in
    /// HostedPagingStore, saved only after a page lands locally, so
    /// a failed request leaves the previous articles and the
    /// previous position untouched and the next tap retries the
    /// same page. Articles append through the same reconcile and
    /// tombstone rules as sync, so read and favorite state survive
    /// and a deleted article never comes back.
    func loadOlder(config: HostedConfig, feed: Feed?, view: String = "all",
                   in context: ModelContext) async throws -> HostedLoadOlderResult {
        guard view != "errors" else { return HostedLoadOlderResult(added: 0, fetched: 0, hasMore: false) }
        if config.kind == .miniflux {
            return try await loadOlderMiniflux(config: config, feed: feed, view: view, in: context)
        }
        return try await loadOlderGReader(config: config, feed: feed, view: view, in: context)
    }

    private func loadOlderMiniflux(config: HostedConfig, feed: Feed?, view: String,
                                   in context: ModelContext) async throws -> HostedLoadOlderResult {
        let pageSize = 100
        let key = feed.map { HostedPagingStore.feedKey(kind: config.kind, feedID: $0.id) }
            ?? HostedPagingStore.viewKey(kind: config.kind, view: view)
        var state = HostedPagingStore.state(forKey: key)
        guard !state.exhausted else { return HostedLoadOlderResult(added: 0, fetched: 0, hasMore: false) }
        if !state.seeded {
            // Nothing recorded where sync stopped (an account saved
            // before paging existed): start after the articles this
            // device already holds. Any overlap with the server page
            // deduplicates by stable id below. Filtered account
            // views (unread/read/favorites) are the exception
            // (audit 3298 finding 1): seeding them from the count
            // of ALL held articles put the first page past the end
            // of the filtered server list, permanently marking the
            // view exhausted. They seed at 0 and deduplication
            // drops the overlap.
            if let feed {
                state.offset = feed.articles.count
            } else if view == "all" {
                let all = (try? context.fetch(FetchDescriptor<Article>())) ?? []
                state.offset = all.filter { $0.id.hasPrefix("miniflux:") }.count
            } else {
                state.offset = 0
            }
            state.seeded = true
        }
        let path: String
        if let feed, let feedID = Self.minifluxID(feedID: feed.id) {
            path = "/v1/feeds/\(feedID)/entries?order=published_at&direction=desc&limit=\(pageSize)&offset=\(state.offset)"
        } else {
            var filter = ""
            switch view {
            case "unread": filter = "&status=unread"
            case "read": filter = "&status=read"
            case "favorites": filter = "&starred=true"
            default: filter = ""
            }
            path = "/v1/entries?order=published_at&direction=desc&limit=\(pageSize)&offset=\(state.offset)\(filter)"
        }
        let page: MFEntries = try await request(config: config, path: path, decode: MFEntries.self)
        var feedsByID = fetchAllFeedsByID(in: context)
        let tombstones = DeletionTombstones.indexesByFeedID(in: context)
        var articlesByFeedID: [String: [String: Article]] = [:]
        let ambiguousByFeedID = Dictionary(
            grouping: page.entries, by: { "miniflux:\($0.feed_id)" }
        ).mapValues { entries in
            DeletionTombstoneIndex.ambiguousURLs(
                entries.map { (id: "miniflux:\($0.id)", url: $0.url) })
        }
        var added = 0
        for entry in page.entries {
            guard let target = feedsByID["miniflux:\(entry.feed_id)"] else { continue }
            if articlesByFeedID[target.id] == nil {
                articlesByFeedID[target.id] = Dictionary(target.articles.map { ($0.id, $0) },
                                                         uniquingKeysWith: { first, _ in first })
            }
            let articleID = "miniflux:\(entry.id)"
            if tombstones[target.id]?.suppressesID(articleID: articleID) == true { continue }
            if let existing = articlesByFeedID[target.id]?[articleID] {
                Self.reconcile(existing, remoteRead: entry.status == "read",
                               remoteFavorite: entry.starred)
                continue
            }
            if tombstones[target.id]?.suppressesURL(
                entry.url, ambiguous: ambiguousByFeedID[target.id] ?? []) == true { continue }
            let article = Self.insertMinifluxArticle(entry, into: target, in: context)
            articlesByFeedID[target.id]?[articleID] = article
            added += 1
        }
        state.offset += page.entries.count
        if page.entries.count < pageSize { state.exhausted = true }
        // Articles land before paging state advances (audit 3298
        // finding 3): if this save throws, the offset stays put
        // and the next tap retries the same page.
        try context.save()
        HostedPagingStore.save(state, forKey: key)
        return HostedLoadOlderResult(added: added, fetched: page.entries.count,
                                     hasMore: !state.exhausted)
    }

    private func loadOlderGReader(config: HostedConfig, feed: Feed?, view: String,
                                  in context: ModelContext) async throws -> HostedLoadOlderResult {
        let pageSize = 100
        let key = feed.map { HostedPagingStore.feedKey(kind: config.kind, feedID: $0.id) }
            ?? HostedPagingStore.viewKey(kind: config.kind, view: view)
        var state = HostedPagingStore.state(forKey: key)
        guard !state.exhausted else { return HostedLoadOlderResult(added: 0, fetched: 0, hasMore: false) }
        // An unseeded view state starts at the newest page; sync
        // already holds those articles, and deduplication drops the
        // overlap while the continuation advances. Feed states are
        // seeded by sync and subscribe imports.
        state.seeded = true
        let streamID: String
        if let feed {
            guard let resolved = Self.gReaderStreamID(feedID: feed.id, kind: config.kind) else {
                return HostedLoadOlderResult(added: 0, fetched: 0, hasMore: false)
            }
            streamID = resolved
        } else {
            switch view {
            case "unread": streamID = "user/-/state/com.google/unread"
            case "read": streamID = "user/-/state/com.google/read"
            case "favorites": streamID = "user/-/state/com.google/starred"
            default: streamID = "user/-/state/com.google/reading-list"
            }
        }
        let encoded = streamID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? streamID
        var path = "/reader/api/0/stream/contents/\(encoded)?n=\(pageSize)&output=json"
        let sentContinuation = state.continuation.flatMap { $0.isEmpty ? nil : $0 }
        if let sentContinuation {
            path += "&c=\(Self.strictQueryValue(sentContinuation))"
        }
        let items: GRItems = try await request(config: config, path: path, decode: GRItems.self)
        let batch = items.items ?? []
        var feedsByID = feed.map { [$0.id: $0] } ?? fetchAllFeedsByID(in: context)
        var knownByFeedID: [String: [String: Article]] = [:]
        let added = insertGReaderBatch(batch, config: config, fixedFeed: feed,
                                       feedsByID: &feedsByID, knownByFeedID: &knownByFeedID,
                                       tombstonesByFeedID: DeletionTombstones.indexesByFeedID(in: context),
                                       in: context)
        let continuation = items.continuation.flatMap { $0.isEmpty ? nil : $0 }
        state.continuation = continuation
        // An unchanged non-empty continuation (audit 3298 finding
        // 4) would repeat the same page forever, one tap at a
        // time: treat it as the end of the stream. The items it
        // arrived with are already merged above.
        if batch.isEmpty || continuation == nil || continuation == sentContinuation {
            state.exhausted = true
        }
        // Articles land before paging state advances (finding 3).
        try context.save()
        HostedPagingStore.save(state, forKey: key)
        return HostedLoadOlderResult(added: added, fetched: batch.count,
                                     hasMore: !state.exhausted)
    }

    // MARK: Subscription management (#8)

    /// The server owns a hosted feed's title, URL, and category. A
    /// title the user customized before subscription edits went through
    /// the provider is the one local exception: it stays until they
    /// save Feed Properties, which pushes it to the server.
    private static func reconcile(_ feed: Feed, title: String, url: String, category: String) {
        if !feed.titleIsCustom, feed.title != title { feed.title = title }
        if !url.isEmpty, feed.url != url { feed.url = url }
        if feed.category != category { feed.category = category }
    }

    /// Id prefix of every feed mirrored from this account.
    nonisolated static func accountPrefix(for config: HostedConfig) -> String {
        config.kind == .miniflux ? "miniflux:" : "greader:\(config.kind.rawValue):"
    }

    nonisolated static func minifluxID(feedID: String) -> Int? {
        guard feedID.hasPrefix("miniflux:") else { return nil }
        return Int(feedID.dropFirst("miniflux:".count))
    }

    /// The provider stream id ("feed/https://...") inside a mirrored
    /// Google Reader feed id, only for the account it came from.
    nonisolated static func gReaderStreamID(feedID: String, kind: HostedProviderKind) -> String? {
        let prefix = "greader:\(kind.rawValue):"
        guard kind != .miniflux, feedID.hasPrefix(prefix) else { return nil }
        let stream = String(feedID.dropFirst(prefix.count))
        return stream.isEmpty ? nil : stream
    }

    /// Removes this account's feeds a complete server list no longer
    /// carries. Never on an empty list (a 200 with nothing in it is not
    /// evidence a whole library was unsubscribed), never another
    /// account's or a local feed, and never a feed holding favorites
    /// or downloads: those are the user's data, kept on the device
    /// even though the server dropped the subscription.
    private static func pruneServerRemoved(config: HostedConfig, serverIDs: Set<String>,
                                           feedsByID: inout [String: Feed], in context: ModelContext) {
        guard !serverIDs.isEmpty else { return }
        let prefix = accountPrefix(for: config)
        for (id, feed) in feedsByID where id.hasPrefix(prefix) && !serverIDs.contains(id) {
            guard !feed.articles.contains(where: { $0.isFavorite || $0.localFileName != nil }) else { continue }
            // The feed's tombstones go with it (#9, as in an explicit
            // unsubscribe): no orphan rows scoped to a vanished feed,
            // and a later re-subscribe starts clean.
            let removedID = id
            let rows = (try? context.fetch(FetchDescriptor<DeletedArticle>(
                predicate: #Predicate { $0.feedID == removedID }))) ?? []
            for row in rows { context.delete(row) }
            context.delete(feed)
            feedsByID[id] = nil
        }
    }

    /// Google Reader subscription/edit form (desktop providers/
    /// theoldreader.py, bazqux.py, inoreader.py). Category is a label
    /// added with `a` and removed with `r`; the desktop add path sends
    /// it as `t`, which is the title field, so that bug is not copied.
    /// Uncategorized means no label.
    nonisolated static func subscriptionEditForm(streamID: String, action: String,
                                                 title: String? = nil,
                                                 addCategory: String? = nil,
                                                 removeCategory: String? = nil) -> [String: String] {
        var form = ["s": streamID, "ac": action]
        if let title { form["t"] = title }
        if let addCategory, !addCategory.isEmpty, addCategory != Category.uncategorized {
            form["a"] = "user/-/label/\(addCategory)"
        }
        if let removeCategory, !removeCategory.isEmpty, removeCategory != Category.uncategorized {
            form["r"] = "user/-/label/\(removeCategory)"
        }
        return form
    }

    private struct MFFeedCreated: Decodable, Sendable { let feed_id: Int }

    /// Subscribes on the active provider, then mirrors what the server
    /// actually holds. A failure at any step before the mirror leaves
    /// the local library untouched; articles are best-effort after the
    /// subscription is confirmed, since the next sync brings them.
    func subscribe(urlString: String, category: String, config: HostedConfig,
                   in context: ModelContext) async throws -> Feed {
        guard !config.token.isEmpty else { throw HostedSubscriptionError.missingToken(config.kind.title) }
        let wanted = category.isEmpty ? Category.uncategorized : category
        do {
            if config.kind == .miniflux {
                return try await subscribeMiniflux(urlString: urlString, category: wanted, config: config, in: context)
            }
            return try await subscribeGReader(urlString: urlString, category: wanted, config: config, in: context)
        } catch LibraryError.httpStatus(let status) {
            throw HostedSubscriptionError.httpStatus(config.kind.title, "subscribe to that feed", status)
        }
    }

    private func subscribeMiniflux(urlString: String, category: String, config: HostedConfig,
                                   in context: ModelContext) async throws -> Feed {
        let mcategory = try await minifluxCategory(category, config: config)
        let mfeed: MFFeed
        do {
            let created = try await request(config: config, path: "/v1/feeds", decode: MFFeedCreated.self,
                                            method: "POST",
                                            body: ["feed_url": urlString, "category_id": mcategory.id])
            mfeed = try await request(config: config, path: "/v1/feeds/\(created.feed_id)", decode: MFFeed.self)
        } catch LibraryError.httpStatus(let status) where status == 400 {
            // Miniflux refuses a feed the account already has. That is a
            // subscription, not an error, when the server list proves it.
            let feeds = try await request(config: config, path: "/v1/feeds", decode: [MFFeed].self)
            guard let existing = feeds.first(where: { $0.feed_url == urlString }) else {
                throw HostedSubscriptionError.httpStatus(config.kind.title, "subscribe to that feed", status)
            }
            mfeed = existing
        } catch LibraryError.httpStatus(let status) {
            throw HostedSubscriptionError.httpStatus(config.kind.title, "subscribe to that feed", status)
        }
        let feedID = "miniflux:\(mfeed.id)"
        if let existing = fetchAllFeedsByID(in: context)[feedID] { return existing }
        let feed = Feed(id: feedID, url: mfeed.feed_url, title: mfeed.title,
                        category: mfeed.category?.title ?? category)
        context.insert(feed)
        if let entries = try? await request(config: config, path: "/v1/feeds/\(mfeed.id)/entries?order=published_at&direction=desc&limit=50",
                                            decode: MFEntries.self) {
            // A re-subscribed feed starts clean (its tombstones went
            // with the old mirror), but any row still scoped to this
            // server id suppresses its article here too (#9).
            let tombstones = DeletionTombstones.index(feedID: feedID, in: context)
            let ambiguousURLs = DeletionTombstoneIndex.ambiguousURLs(
                entries.entries.map { (id: "miniflux:\($0.id)", url: $0.url) })
            for entry in entries.entries {
                if tombstones.suppressesID(articleID: "miniflux:\(entry.id)") { continue }
                if tombstones.suppressesURL(entry.url, ambiguous: ambiguousURLs) { continue }
                _ = Self.insertMinifluxArticle(entry, into: feed, in: context)
            }
        }
        try context.save()
        return feed
    }

    private func subscribeGReader(urlString: String, category: String, config: HostedConfig,
                                  in context: ModelContext) async throws -> Feed {
        let streamID = "feed/\(urlString)"
        try await postSubscriptionEdit(config: config, action: "subscribe to that feed",
                                       form: Self.subscriptionEditForm(streamID: streamID, action: "subscribe",
                                                                       addCategory: category))
        // The edit endpoint answers a bare OK even for some refusals, so
        // the subscription list is the evidence, not the status code.
        let subs: GRSubs = try await request(config: config, path: "/reader/api/0/subscription/list?output=json", decode: GRSubs.self)
        guard let sub = subs.subscriptions.first(where: { $0.id == streamID || $0.url == urlString }) else {
            throw HostedSubscriptionError.notOnServer(config.kind.title)
        }
        let feedID = "greader:\(config.kind.rawValue):\(sub.id)"
        if let existing = fetchAllFeedsByID(in: context)[feedID] { return existing }
        let feed = Feed(id: feedID, url: sub.url ?? urlString, title: sub.title,
                        category: sub.categories?.first?.label ?? Category.uncategorized)
        context.insert(feed)
        _ = try? await importGReaderItems(streamID: sub.id, config: config, into: feed, in: context)
        try context.save()
        return feed
    }

    /// Unsubscribes on the server only. The caller deletes the local
    /// mirror after this returns, so a remote failure can never cascade
    /// away the feed's articles.
    func unsubscribe(_ feed: Feed, config: HostedConfig) async throws {
        guard !config.token.isEmpty else { throw HostedSubscriptionError.missingToken(config.kind.title) }
        if config.kind == .miniflux {
            guard let id = Self.minifluxID(feedID: feed.id) else {
                throw HostedSubscriptionError.unreadableFeedID(feed.title)
            }
            do {
                _ = try await perform(config: config, path: "/v1/feeds/\(id)", method: "DELETE")
            } catch LibraryError.httpStatus(let status) where status != 404 {
                // 404 means the server already dropped it: unsubscribed.
                throw HostedSubscriptionError.httpStatus(config.kind.title, "unsubscribe \(feed.title)", status)
            }
            return
        }
        guard let streamID = Self.gReaderStreamID(feedID: feed.id, kind: config.kind) else {
            throw HostedSubscriptionError.unreadableFeedID(feed.title)
        }
        try await postSubscriptionEdit(config: config, action: "unsubscribe \(feed.title)",
                                       form: Self.subscriptionEditForm(streamID: streamID, action: "unsubscribe"))
    }

    /// Pushes a title and/or category change to the server and returns
    /// what to store locally (the server's own answer for Miniflux).
    /// Feed URL edits are not offered: no Google Reader provider
    /// supports them and the properties screen shows the URL read-only.
    func updateSubscription(_ feed: Feed, title: String, category: String,
                            forceTitle: Bool = false, config: HostedConfig) async throws -> (title: String, category: String) {
        guard !config.token.isEmpty else { throw HostedSubscriptionError.missingToken(config.kind.title) }
        let wanted = category.isEmpty ? Category.uncategorized : category
        if config.kind == .miniflux {
            guard let id = Self.minifluxID(feedID: feed.id) else {
                throw HostedSubscriptionError.unreadableFeedID(feed.title)
            }
            var body: [String: Any] = [:]
            if title != feed.title || forceTitle { body["title"] = title }
            if wanted != feed.category { body["category_id"] = try await minifluxCategory(wanted, config: config).id }
            guard !body.isEmpty else { return (feed.title, feed.category) }
            do {
                let updated = try await request(config: config, path: "/v1/feeds/\(id)", decode: MFFeed.self,
                                                method: "PUT", body: body)
                return (updated.title, updated.category?.title ?? wanted)
            } catch LibraryError.httpStatus(let status) {
                throw HostedSubscriptionError.httpStatus(config.kind.title, "save \(feed.title)", status)
            }
        }
        guard let streamID = Self.gReaderStreamID(feedID: feed.id, kind: config.kind) else {
            throw HostedSubscriptionError.unreadableFeedID(feed.title)
        }
        guard title != feed.title || forceTitle || wanted != feed.category else { return (feed.title, feed.category) }
        try await postSubscriptionEdit(
            config: config, action: "save \(feed.title)",
            form: Self.subscriptionEditForm(streamID: streamID, action: "edit",
                                            title: title != feed.title || forceTitle ? title : nil,
                                            addCategory: wanted != feed.category ? wanted : nil,
                                            removeCategory: wanted != feed.category ? feed.category : nil))
        return (title, wanted)
    }

    private func postSubscriptionEdit(config: HostedConfig, action: String,
                                      form: [String: String]) async throws {
        do {
            _ = try await perform(config: config, path: "/reader/api/0/subscription/edit",
                                  method: "POST",
                                  form: form.keys.sorted().map { ($0, form[$0] ?? "") })
        } catch LibraryError.httpStatus(let status) {
            throw HostedSubscriptionError.httpStatus(config.kind.title, action, status)
        }
    }

    // MARK: Hosted category rename and delete

    /// One locally mirrored hosted feed in a category branch: its
    /// local id and its stored (normalized) category. The caller
    /// has already refused feeds of any other account, so these
    /// ids belong to `config`.
    struct HostedCategoryFeed: Sendable {
        let id: String
        let category: String
    }

    /// Renames a category branch on the provider first. Nothing
    /// local changes in here; the caller rewrites the local branch
    /// only after this returns. A stale local mirror (a feed the
    /// server does not hold, or holds under another category) is
    /// refused before any write, and a server side destination
    /// collision is refused before any write too.
    func renameHostedCategory(branch: String, to newName: String,
                              localFeeds: [HostedCategoryFeed],
                              config: HostedConfig) async throws {
        guard !config.token.isEmpty else { throw HostedSubscriptionError.missingToken(config.kind.title) }
        if config.kind == .miniflux {
            try await renameMinifluxCategory(branch: branch, to: newName,
                                             localFeeds: localFeeds, config: config)
        } else {
            try await renameGReaderCategory(branch: branch, to: newName,
                                            localFeeds: localFeeds, config: config)
        }
    }

    /// Deletes a category branch on the provider, keeping every
    /// feed. Miniflux deletes a category together with its feeds,
    /// so its feeds are moved to Uncategorized and that move is
    /// verified empty before any DELETE is sent. Google Reader
    /// providers only drop the folder label; feeds stay subscribed.
    /// Nothing local changes in here; the caller applies the local
    /// delete only after this returns, except the Miniflux
    /// emptyDeleteFailed case, where the caller first matches the
    /// local library to the server (feeds safe in Uncategorized)
    /// and then rethrows.
    func deleteHostedCategory(branch: String, localFeeds: [HostedCategoryFeed],
                              config: HostedConfig) async throws {
        guard !config.token.isEmpty else { throw HostedSubscriptionError.missingToken(config.kind.title) }
        if config.kind == .miniflux {
            try await deleteMinifluxCategory(branch: branch, localFeeds: localFeeds, config: config)
        } else {
            try await deleteGReaderCategory(branch: branch, localFeeds: localFeeds, config: config)
        }
    }

    /// Maps a pre-write failure (a refused or unreadable read) to a
    /// spoken error that truthfully says nothing was changed,
    /// because preflight runs before the first write.
    private func categoryPreflightError(_ error: Error, config: HostedConfig,
                                        action: String) -> HostedCategoryError {
        if let categoryError = error as? HostedCategoryError { return categoryError }
        if let libraryError = error as? LibraryError, case .httpStatus(let status) = libraryError {
            return .http(config.kind.title, action, status)
        }
        return .unreadable(config.kind.title, action)
    }

    // Miniflux category operations. Miniflux category titles are
    // flat strings, so a nested local path matches a server title
    // segment by segment through CategoryPath.contains.

    private func minifluxPreflight(branch: String, localFeeds: [HostedCategoryFeed],
                                   config: HostedConfig) async throws -> (mapping: [MFCat], categories: [MFCat], feeds: [MFFeed]) {
        let categories: [MFCat]
        let feeds: [MFFeed]
        do {
            categories = try await request(config: config, path: "/v1/categories", decode: [MFCat].self)
            feeds = try await request(config: config, path: "/v1/feeds", decode: [MFFeed].self)
        } catch {
            throw categoryPreflightError(error, config: config, action: "read categories and feeds")
        }
        // The mapping covers every server category inside the
        // branch, including empty descendants the local library
        // cannot see. A feed's inline category is folded in so a
        // category the list somehow omits is still covered.
        var byID: [Int: MFCat] = [:]
        for category in categories { byID[category.id] = category }
        for feed in feeds {
            if let category = feed.category, byID[category.id] == nil,
               CategoryPath.contains(branch, CategoryPath.normalized(category.title)) {
                byID[category.id] = category
            }
        }
        let mapping = byID.values
            .filter { CategoryPath.contains(branch, CategoryPath.normalized($0.title)) }
            .sorted { $0.title < $1.title }
        for local in localFeeds {
            let localCategory = CategoryPath.normalized(local.category)
            guard mapping.contains(where: { CategoryPath.normalized($0.title) == localCategory }),
                  let serverID = Self.minifluxID(feedID: local.id),
                  let serverFeed = feeds.first(where: { $0.id == serverID }),
                  let serverCategory = serverFeed.category,
                  CategoryPath.normalized(serverCategory.title) == localCategory
            else {
                throw HostedCategoryError.staleMirror(config.kind.title, CategoryPath.spoken(branch))
            }
        }
        return (mapping, categories, feeds)
    }

    private func renameMinifluxCategory(branch: String, to newName: String,
                                        localFeeds: [HostedCategoryFeed],
                                        config: HostedConfig) async throws {
        let preflight = try await minifluxPreflight(branch: branch, localFeeds: localFeeds, config: config)
        let mappingIDs = Set(preflight.mapping.map(\.id))
        let destinations = preflight.mapping.compactMap {
            CategoryPath.rewriting(CategoryPath.normalized($0.title), from: branch, to: newName)
        }
        for category in preflight.categories where !mappingIDs.contains(category.id) {
            if destinations.contains(where: { $0.caseInsensitiveCompare(category.title) == .orderedSame }) {
                throw HostedCategoryError.destinationExistsOnServer(
                    config.kind.title, CategoryPath.spoken(branch), CategoryPath.spoken(newName))
            }
        }
        var completed: [(id: Int, from: String)] = []
        do {
            for category in preflight.mapping {
                let from = CategoryPath.normalized(category.title)
                let to = CategoryPath.rewriting(from, from: branch, to: newName) ?? newName
                let updated: MFCat = try await request(
                    config: config, path: "/v1/categories/\(category.id)", decode: MFCat.self,
                    method: "PUT", body: ["title": to])
                guard CategoryPath.normalized(updated.title) == to else {
                    throw HostedCategoryError.unreadable(config.kind.title, "rename a category")
                }
                completed.append((category.id, from))
            }
        } catch {
            var restored = true
            for item in completed.reversed() {
                do {
                    let back: MFCat = try await request(
                        config: config, path: "/v1/categories/\(item.id)", decode: MFCat.self,
                        method: "PUT", body: ["title": item.from])
                    if CategoryPath.normalized(back.title) != item.from { restored = false }
                } catch {
                    restored = false
                }
            }
            if restored {
                throw HostedCategoryError.failedRolledBack(
                    config.kind.title, CategoryPath.spoken(branch), "rename")
            }
            throw HostedCategoryError.failedRollbackFailed(
                config.kind.title, CategoryPath.spoken(branch), "rename")
        }
    }

    /// Best-effort return of moved Miniflux feeds to their original
    /// categories. True only when every rollback move was verified
    /// by the returned feed.
    private func rollbackMinifluxMoves(_ moved: [(feedID: Int, fromCategoryID: Int)],
                                       config: HostedConfig) async -> Bool {
        var restored = true
        for item in moved.reversed() {
            do {
                let back: MFFeed = try await request(
                    config: config, path: "/v1/feeds/\(item.feedID)", decode: MFFeed.self,
                    method: "PUT", body: ["category_id": item.fromCategoryID])
                if back.category?.id != item.fromCategoryID { restored = false }
            } catch {
                restored = false
            }
        }
        return restored
    }

    private func deleteMinifluxCategory(branch: String, localFeeds: [HostedCategoryFeed],
                                        config: HostedConfig) async throws {
        let preflight = try await minifluxPreflight(branch: branch, localFeeds: localFeeds, config: config)
        let targetIDs = Set(preflight.mapping.map(\.id))
        let uncategorized: MFCat
        if let existing = preflight.categories.first(where: {
            $0.title.caseInsensitiveCompare(Category.uncategorized) == .orderedSame
        }) {
            uncategorized = existing
        } else {
            do {
                uncategorized = try await request(config: config, path: "/v1/categories", decode: MFCat.self,
                                                  method: "POST", body: ["title": Category.uncategorized])
            } catch {
                throw categoryPreflightError(error, config: config, action: "create the Uncategorized category")
            }
        }
        // Miniflux DELETE removes a category with its feeds and
        // entries, so every server feed in a target category,
        // mirrored locally or not, moves out before any DELETE.
        let toMove = preflight.feeds.filter {
            if let categoryID = $0.category?.id { return targetIDs.contains(categoryID) }
            return false
        }
        var moved: [(feedID: Int, fromCategoryID: Int)] = []
        do {
            for feed in toMove {
                guard let fromID = feed.category?.id else { continue }
                let updated: MFFeed = try await request(
                    config: config, path: "/v1/feeds/\(feed.id)", decode: MFFeed.self,
                    method: "PUT", body: ["category_id": uncategorized.id])
                guard updated.category?.id == uncategorized.id else {
                    throw HostedCategoryError.unreadable(config.kind.title, "move a feed to Uncategorized")
                }
                moved.append((feed.id, fromID))
            }
        } catch {
            if await rollbackMinifluxMoves(moved, config: config) {
                throw HostedCategoryError.failedRolledBack(
                    config.kind.title, CategoryPath.spoken(branch), "delete, because a feed could not be moved out of")
            }
            throw HostedCategoryError.failedRollbackFailed(
                config.kind.title, CategoryPath.spoken(branch), "delete, because a feed could not be moved out of")
        }
        // Verification: a fresh feed list must show no feed left in
        // a target category before any DELETE is sent.
        let stillThere: Bool
        do {
            let after: [MFFeed] = try await request(config: config, path: "/v1/feeds", decode: [MFFeed].self)
            stillThere = after.contains {
                if let categoryID = $0.category?.id { return targetIDs.contains(categoryID) }
                return false
            }
        } catch {
            if await rollbackMinifluxMoves(moved, config: config) {
                throw HostedCategoryError.failedRolledBack(
                    config.kind.title, CategoryPath.spoken(branch), "delete, because the result could not be verified for")
            }
            throw HostedCategoryError.failedRollbackFailed(
                config.kind.title, CategoryPath.spoken(branch), "delete, because the result could not be verified for")
        }
        if stillThere {
            if await rollbackMinifluxMoves(moved, config: config) {
                throw HostedCategoryError.failedRolledBack(
                    config.kind.title, CategoryPath.spoken(branch), "delete, because feeds still remain in")
            }
            throw HostedCategoryError.failedRollbackFailed(
                config.kind.title, CategoryPath.spoken(branch), "delete, because feeds still remain in")
        }
        var deleteFailed = false
        for category in preflight.mapping {
            do {
                _ = try await perform(config: config, path: "/v1/categories/\(category.id)", method: "DELETE")
            } catch {
                deleteFailed = true
            }
        }
        if deleteFailed {
            // Feeds are already safe in Uncategorized on the
            // server; only an empty category was left behind.
            throw HostedCategoryError.emptyDeleteFailed(config.kind.title, CategoryPath.spoken(branch))
        }
    }

    // Google Reader category operations (Inoreader, The Old
    // Reader, BazQux). rename-tag and disable-tag act on folder
    // labels. The edit endpoints can answer a bare OK for a
    // refusal, so every change is verified against a fresh
    // subscription list, as subscribeGReader does. Empty server
    // folders with no subscriptions never appear in that list and
    // are out of scope here.

    private func gReaderLabels(_ sub: GRSub) -> [String] {
        (sub.categories ?? []).compactMap(\.label).filter { !$0.isEmpty }
    }

    private func gReaderSubscriptions(config: HostedConfig) async throws -> GRSubs {
        try await request(config: config, path: "/reader/api/0/subscription/list?output=json",
                          decode: GRSubs.self)
    }

    /// The rename-tag dest value for a rewritten label. Inoreader
    /// takes the bare new folder name (its folder names cannot
    /// contain slashes, which the caller refuses before any
    /// network use); The Old Reader and BazQux take the full
    /// user/-/label/ destination, as their tag endpoints do.
    private func gReaderDestLabel(_ rewritten: String, config: HostedConfig) -> String {
        config.kind == .inoreader ? rewritten : "user/-/label/\(rewritten)"
    }

    private struct GReaderExpected {
        let streamID: String
        let oldLabel: String
        let newLabel: String
    }

    /// Shared Google Reader preflight: every local hosted feed in
    /// the branch must exist on the server carrying its local
    /// category label, or the mirror is stale and nothing changes.
    private func gReaderExpected(branch: String, newName: String?,
                                 localFeeds: [HostedCategoryFeed],
                                 config: HostedConfig) async throws -> (expected: [GReaderExpected], subs: GRSubs) {
        let subs: GRSubs
        do {
            subs = try await gReaderSubscriptions(config: config)
        } catch {
            throw categoryPreflightError(error, config: config, action: "read subscriptions")
        }
        var expected: [GReaderExpected] = []
        for local in localFeeds {
            let label = CategoryPath.normalized(local.category)
            guard let streamID = Self.gReaderStreamID(feedID: local.id, kind: config.kind),
                  let sub = subs.subscriptions.first(where: { $0.id == streamID }),
                  gReaderLabels(sub).contains(where: { CategoryPath.normalized($0) == label })
            else {
                throw HostedCategoryError.staleMirror(config.kind.title, CategoryPath.spoken(branch))
            }
            let newLabel = newName.flatMap {
                CategoryPath.rewriting(label, from: branch, to: $0)
            } ?? label
            expected.append(GReaderExpected(streamID: streamID, oldLabel: label, newLabel: newLabel))
        }
        return (expected, subs)
    }

    private func rollbackGReaderRenames(_ completed: [GReaderExpected], branch: String,
                                        to newName: String, config: HostedConfig) async -> Bool {
        var restored = true
        // One rename back per distinct completed label, reversed.
        var seen = Set<String>()
        for item in completed.reversed().map(\.oldLabel) where !seen.contains(item) {
            seen.insert(item)
            guard let rewritten = CategoryPath.rewriting(item, from: branch, to: newName) else {
                restored = false
                continue
            }
            do {
                try await send(config: config, path: "/reader/api/0/rename-tag", method: "POST",
                               form: [("s", "user/-/label/\(rewritten)"),
                                      ("dest", gReaderDestLabel(item, config: config))])
            } catch {
                restored = false
            }
        }
        return restored
    }

    /// A rollback is only claimed when a fresh subscription list
    /// proves every expected feed is back under its original
    /// label: rename-tag, disable-tag, and subscription edits can
    /// all answer a bare OK for a refusal, so a successful send
    /// alone proves nothing.
    private func verifyGReaderRestored(_ expected: [GReaderExpected],
                                       config: HostedConfig) async -> Bool {
        guard let after = try? await gReaderSubscriptions(config: config) else { return false }
        for item in expected {
            guard let sub = after.subscriptions.first(where: { $0.id == item.streamID }),
                  gReaderLabels(sub).map(CategoryPath.normalized).contains(item.oldLabel)
            else { return false }
        }
        return true
    }

    private func renameGReaderCategory(branch: String, to newName: String,
                                       localFeeds: [HostedCategoryFeed],
                                       config: HostedConfig) async throws {
        let preflight = try await gReaderExpected(branch: branch, newName: newName,
                                                  localFeeds: localFeeds, config: config)
        let destinations = Set(preflight.expected.map(\.newLabel))
        for sub in preflight.subs.subscriptions {
            for label in gReaderLabels(sub) where destinations.contains(CategoryPath.normalized(label)) {
                throw HostedCategoryError.destinationExistsOnServer(
                    config.kind.title, CategoryPath.spoken(branch), CategoryPath.spoken(newName))
            }
        }
        let sources = Array(Set(preflight.expected.map(\.oldLabel))).sorted()
        var completed: [GReaderExpected] = []
        do {
            for old in sources {
                let rewritten = CategoryPath.rewriting(old, from: branch, to: newName) ?? newName
                try await send(config: config, path: "/reader/api/0/rename-tag", method: "POST",
                               form: [("s", "user/-/label/\(old)"),
                                      ("dest", gReaderDestLabel(rewritten, config: config))])
                completed.append(GReaderExpected(streamID: "", oldLabel: old, newLabel: rewritten))
            }
            let after = try await gReaderSubscriptions(config: config)
            for item in preflight.expected {
                guard let sub = after.subscriptions.first(where: { $0.id == item.streamID }) else {
                    throw HostedCategoryError.unreadable(config.kind.title, "verify the renamed subscriptions")
                }
                let labels = gReaderLabels(sub).map(CategoryPath.normalized)
                guard labels.contains(item.newLabel), !labels.contains(item.oldLabel) else {
                    throw HostedCategoryError.unreadable(config.kind.title, "verify the renamed subscriptions")
                }
            }
        } catch {
            let sentBack = await rollbackGReaderRenames(completed, branch: branch, to: newName, config: config)
            if sentBack, await verifyGReaderRestored(preflight.expected, config: config) {
                throw HostedCategoryError.failedRolledBack(
                    config.kind.title, CategoryPath.spoken(branch), "rename")
            }
            throw HostedCategoryError.failedRollbackFailed(
                config.kind.title, CategoryPath.spoken(branch), "rename")
        }
    }

    private func deleteGReaderCategory(branch: String, localFeeds: [HostedCategoryFeed],
                                       config: HostedConfig) async throws {
        let preflight = try await gReaderExpected(branch: branch, newName: nil,
                                                  localFeeds: localFeeds, config: config)
        let labels = Array(Set(preflight.expected.map(\.oldLabel))).sorted()
        var completed: [String] = []
        do {
            for label in labels {
                try await send(config: config, path: "/reader/api/0/disable-tag", method: "POST",
                               form: [("s", "user/-/label/\(label)")])
                completed.append(label)
            }
            let after = try await gReaderSubscriptions(config: config)
            for item in preflight.expected {
                guard let sub = after.subscriptions.first(where: { $0.id == item.streamID }) else {
                    throw HostedCategoryError.unreadable(config.kind.title, "verify the deleted folder")
                }
                let afterLabels = gReaderLabels(sub).map(CategoryPath.normalized)
                if afterLabels.contains(item.oldLabel) {
                    throw HostedCategoryError.unreadable(config.kind.title, "verify the deleted folder")
                }
            }
        } catch {
            // Re-add each completed label to the feeds that had
            // it, one subscription edit per feed.
            var restored = true
            for item in preflight.expected where completed.contains(item.oldLabel) {
                do {
                    try await postSubscriptionEdit(
                        config: config, action: "restore a folder label",
                        form: ["s": item.streamID, "ac": "edit",
                               "a": "user/-/label/\(item.oldLabel)"])
                } catch {
                    restored = false
                }
            }
            if restored, await verifyGReaderRestored(preflight.expected, config: config) {
                throw HostedCategoryError.failedRolledBack(
                    config.kind.title, CategoryPath.spoken(branch), "delete")
            }
            throw HostedCategoryError.failedRollbackFailed(
                config.kind.title, CategoryPath.spoken(branch), "delete")
        }
    }

    // MARK: Credential sign-in (The Old Reader, BazQux)

    /// Pinned ClientLogin endpoints, matching the desktop providers
    /// (providers/theoldreader.py, providers/bazqux.py). Never derived
    /// from a typed or stored base URL, so a password can only go to
    /// the service it belongs to.
    nonisolated static func clientLoginURL(for kind: HostedProviderKind) -> URL? {
        switch kind {
        case .theOldReader: return URL(string: "https://theoldreader.com/accounts/ClientLogin")
        case .bazqux: return URL(string: "https://www.bazqux.com/accounts/ClientLogin")
        case .miniflux, .inoreader: return nil
        }
    }

    nonisolated static func clientLoginForm(kind: HostedProviderKind, email: String,
                                            password: String) -> [String: String]? {
        switch kind {
        case .theOldReader:
            return ["client": "BlindRSS", "accountType": "HOSTED_OR_GOOGLE",
                    "service": "reader", "Email": email, "Passwd": password,
                    "output": "json"]
        case .bazqux:
            return ["Email": email, "Passwd": password,
                    "service": "reader", "output": "json"]
        case .miniflux, .inoreader:
            return nil
        }
    }

    /// application/x-www-form-urlencoded with everything outside the
    /// unreserved set escaped, so a password containing &, = or +
    /// survives the exchange intact. Keys are sorted for stable tests.
    nonisolated static func formURLEncoded(_ fields: [String: String]) -> Data {
        formURLEncoded(pairs: fields.keys.sorted().map { ($0, fields[$0] ?? "") })
    }

    /// Ordered pairs, because edit-tag repeats the i field once per
    /// item (#7) and a dictionary cannot carry that.
    nonisolated static func formURLEncoded(pairs: [(String, String)]) -> Data {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let encoded = pairs.map { key, value in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)="
                + "\(value.addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        return Data(encoded.joined(separator: "&").utf8)
    }

    /// ClientLogin answers either line-based (SID=..., Auth=...) or,
    /// with output=json, a JSON object carrying Auth. An Error= line
    /// or an empty token is a failure, never a saved credential.
    nonisolated static func parseClientLoginToken(_ data: Data) -> String? {
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            guard object["Error"] == nil,
                  let token = (object["Auth"] as? String)?
                      .trimmingCharacters(in: .whitespacesAndNewlines),
                  !token.isEmpty else { return nil }
            return token
        }
        let text = String(data: data, encoding: .utf8) ?? ""
        var token: String?
        for line in text.split(whereSeparator: \.isNewline) {
            if line.hasPrefix("Error=") { return nil }
            if line.hasPrefix("Auth=") {
                token = String(line.dropFirst("Auth=".count))
                    .trimmingCharacters(in: .whitespacesAndNewlines)
            }
        }
        return (token?.isEmpty == false) ? token : nil
    }

    /// Exchanges an email and password for the provider's auth token.
    /// The password is used for this one request and never stored;
    /// callers validate the token by syncing before saving it to the
    /// Keychain, exactly like a pasted token.
    func loginWithCredentials(kind: HostedProviderKind, email: String,
                              password: String) async throws -> String {
        let trimmedEmail = email.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = Self.clientLoginURL(for: kind) else {
            throw HostedLoginError.unsupportedProvider(kind.title)
        }
        guard !trimmedEmail.isEmpty, !password.isEmpty,
              let form = Self.clientLoginForm(kind: kind, email: trimmedEmail, password: password) else {
            throw HostedLoginError.missingCredentials(kind.title)
        }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.httpBody = Self.formURLEncoded(form)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            if http.statusCode == 401 || http.statusCode == 403 {
                throw HostedLoginError.rejected(kind.title)
            }
            throw HostedLoginError.httpStatus(kind.title, http.statusCode)
        }
        guard let token = Self.parseClientLoginToken(data) else {
            throw HostedLoginError.noToken(kind.title)
        }
        return token
    }

    // MARK: Inoreader OAuth (#6)

    /// True when this config signs in to Inoreader with OAuth: the
    /// user's own app credentials are stored, so requests carry
    /// Bearer plus AppId/AppKey exactly like the desktop provider
    /// (providers/inoreader.py _headers). Without them the pasted
    /// GoogleLogin token path below stays in charge.
    nonisolated static func usesInoreaderOAuth(_ config: HostedConfig) -> Bool {
        config.kind == .inoreader && !config.inoreaderAppID.isEmpty && !config.inoreaderAppKey.isEmpty
    }

    /// A stored access token is stale when it is missing, or its
    /// expiry (kept when the provider sent one) is inside a minute.
    /// No expiry on record means the token is trusted until the
    /// provider answers 401, as on the desktop.
    nonisolated static func inoreaderTokenIsStale(_ config: HostedConfig, now: Date = Date()) -> Bool {
        if config.token.isEmpty { return true }
        guard let expiresAt = config.inoreaderTokenExpiresAt else { return false }
        return expiresAt <= now.addingTimeInterval(60)
    }

    /// Exchanges an authorization code for the token triple. The
    /// caller validates the access token by syncing before saving
    /// anything, so a failed exchange can never overwrite a working
    /// account (the validate-then-commit pattern of #13).
    func exchangeInoreaderCode(code: String, appID: String, appKey: String) async throws -> InoreaderOAuth.Tokens {
        let appID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let appKey = appKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !appKey.isEmpty else {
            throw HostedLoginError.missingAppCredentials("Inoreader")
        }
        return try await inoreaderTokenRequest(form: InoreaderOAuth.exchangeForm(
            code: code, appID: appID, appKey: appKey))
    }

    /// Trades the stored refresh token for a fresh access token.
    func refreshInoreaderTokens(appID: String, appKey: String,
                                refreshToken: String) async throws -> InoreaderOAuth.Tokens {
        let appID = appID.trimmingCharacters(in: .whitespacesAndNewlines)
        let appKey = appKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !appID.isEmpty, !appKey.isEmpty, !refreshToken.isEmpty else {
            throw HostedLoginError.missingAppCredentials("Inoreader")
        }
        return try await inoreaderTokenRequest(form: InoreaderOAuth.refreshForm(
            appID: appID, appKey: appKey, refreshToken: refreshToken))
    }

    private func inoreaderTokenRequest(form: [String: String]) async throws -> InoreaderOAuth.Tokens {
        guard let url = URL(string: InoreaderOAuth.tokenEndpoint) else { throw LibraryError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        request.httpBody = Self.formURLEncoded(form)
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            // invalid_grant: the refresh token was revoked or has
            // expired. Named here so callers can sign the device out
            // instead of retrying a dead token forever (#6).
            if InoreaderOAuth.tokenError(data) == "invalid_grant" {
                throw HostedLoginError.invalidGrant("Inoreader")
            }
            throw HostedLoginError.httpStatus("Inoreader", http.statusCode)
        }
        guard let tokens = InoreaderOAuth.parseTokenResponse(data) else {
            throw HostedLoginError.noToken("Inoreader")
        }
        return tokens
    }

    /// Whether this config is the account already stored on this
    /// device (same app id, or none stored yet). Refresh side
    /// effects — storing rotated tokens, clearing them on
    /// invalid_grant — apply only then.
    private static func isStoredInoreaderAccount(_ config: HostedConfig) -> Bool {
        let stored = InoreaderCredentialStore.appID
        return stored.isEmpty || stored == config.inoreaderAppID
    }

    /// Refreshes once and returns the config to retry with. The new
    /// tokens are stored immediately so later calls and later syncs
    /// reuse them; an invalid_grant clears the stored tokens and is
    /// spoken as a sign-out, since the provider has revoked access.
    private func refreshedInoreaderConfig(_ config: HostedConfig) async throws -> HostedConfig {
        let tokens: InoreaderOAuth.Tokens
        do {
            tokens = try await refreshInoreaderTokens(
                appID: config.inoreaderAppID, appKey: config.inoreaderAppKey,
                refreshToken: config.inoreaderRefreshToken)
        } catch HostedLoginError.invalidGrant(_) {
            refreshedOAuthConfig = nil
            // Only the stored account is signed out: a candidate
            // being validated in Settings (validate-then-commit,
            // #13) must not clear a previously working account's
            // tokens just because its own exchange went wrong.
            if Self.isStoredInoreaderAccount(config) {
                HostedConfig.clearOAuthTokens()
                Announcer.announce(HostedLoginError.invalidGrant("Inoreader").localizedDescription)
            }
            throw HostedLoginError.invalidGrant("Inoreader")
        }
        var updated = config
        updated.token = tokens.accessToken
        if let refresh = tokens.refreshToken, !refresh.isEmpty {
            updated.inoreaderRefreshToken = refresh
        }
        updated.inoreaderTokenExpiresAt = tokens.expiresAt
        if Self.isStoredInoreaderAccount(config) {
            HostedConfig.saveOAuthTokens(accessToken: updated.token,
                                         refreshToken: updated.inoreaderRefreshToken,
                                         expiresAt: updated.inoreaderTokenExpiresAt)
        }
        return updated
    }

    // MARK: Helpers

    /// Single fetch of every stored feed keyed by id. Callers that create
    /// feeds in a loop must use this instead of fetching per feed.
    private func fetchAllFeedsByID(in context: ModelContext) -> [String: Feed] {
        let all = (try? context.fetch(FetchDescriptor<Feed>())) ?? []
        return Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
    }

    /// Adds https:// when the user typed a bare host like rss.example.com.
    nonisolated static func normalizedBaseURL(_ raw: String) -> String {
        var base = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if !base.hasPrefix("http://"), !base.hasPrefix("https://") {
            base = "https://" + base
        }
        return base
    }

    /// A base URL safe to attach a credential to: HTTPS with a real host
    /// and no embedded user name or password. An explicit http:// address
    /// is refused instead of sending the token in clear text (#13).
    nonisolated static func secureBaseURL(_ raw: String) -> String? {
        let base = normalizedBaseURL(raw)
        guard let url = URL(string: base), url.scheme == "https",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else { return nil }
        return base
    }

    /// Where a config's token may be sent. The hosted services are
    /// pinned to their official HTTPS host whatever is stored or typed,
    /// so switching providers can never send one service's token to the
    /// previous service's host; only self-hosted Miniflux is configurable.
    nonisolated static func requestBaseURL(for config: HostedConfig) -> String? {
        config.kind == .miniflux ? secureBaseURL(config.baseURL) : config.kind.defaultBaseURL
    }

    private func request<T: Decodable & Sendable>(config: HostedConfig, path: String, decode: T.Type,
                                                 method: String = "GET", body: [String: Any]? = nil) async throws -> T {
        let data = try await perform(config: config, path: path, method: method, json: body)
        // Miniflux pages are ~4 MB of JSON; decoding on the main actor
        // stalled the UI. Decode detached and hand back the value.
        return try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(T.self, from: data)
        }.value
    }

    /// A write whose answer carries nothing to decode: Miniflux status
    /// and bookmark writes answer 204, edit-tag answers plain text.
    /// Success is the HTTP status alone, so an empty body can never be
    /// mistaken for a failure (or a failure for success).
    private func send(config: HostedConfig, path: String, method: String,
                      json: [String: Any]? = nil, form: [(String, String)]? = nil) async throws {
        _ = try await perform(config: config, path: path, method: method, json: json, form: form)
    }

    /// The one authenticated provider request: pinned secure base
    /// (#13), credential in a header only, never in the URL or a log.
    /// JSON body for Miniflux writes, ordered form pairs for Google
    /// Reader edits (a field can repeat, as edit-tag's i does), and
    /// no body for a DELETE that answers 204.
    private func perform(config: HostedConfig, path: String, method: String,
                         json: [String: Any]? = nil,
                         form: [(String, String)]? = nil) async throws -> Data {
        // A refresh earlier in this operation already rotated the
        // tokens: reuse its config instead of refreshing again with
        // the caller's pre-rotation refresh token.
        let cached = cachedRefreshedConfig(for: config)
        var effective = cached ?? config
        var refreshed = cached != nil
        // Inoreader OAuth (#6): a token past its expiry is refreshed
        // before the request goes out, so syncs do not fail on a
        // schedule the provider set.
        if Self.usesInoreaderOAuth(effective), !effective.inoreaderRefreshToken.isEmpty,
           Self.inoreaderTokenIsStale(effective) {
            effective = try await refreshedInoreaderConfig(effective)
            refreshedOAuthConfig = (source: config, refreshed: effective)
            refreshed = true
        }
        do {
            return try await rawPerform(config: effective, path: path, method: method,
                                        json: json, form: form)
        } catch LibraryError.httpStatus(let status) where status == 401 && !refreshed
            && Self.usesInoreaderOAuth(config) && !config.inoreaderRefreshToken.isEmpty {
            // Refresh exactly once and retry exactly once (#6): a
            // second 401 is the provider's answer, not a loop.
            let refreshedConfig: HostedConfig
            if let cached = cachedRefreshedConfig(for: config) {
                refreshedConfig = cached
            } else {
                refreshedConfig = try await refreshedInoreaderConfig(config)
                refreshedOAuthConfig = (source: config, refreshed: refreshedConfig)
            }
            return try await rawPerform(config: refreshedConfig, path: path, method: method,
                                        json: json, form: form)
        }
    }

    private func rawPerform(config: HostedConfig, path: String, method: String,
                            json: [String: Any]? = nil,
                            form: [(String, String)]? = nil) async throws -> Data {
        guard let base = Self.requestBaseURL(for: config),
              let url = URL(string: base + path) else { throw LibraryError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = method
        if let json {
            request.httpBody = try JSONSerialization.data(withJSONObject: json)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let form {
            request.httpBody = Self.formURLEncoded(pairs: form)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        if config.kind == .miniflux {
            request.setValue(config.token, forHTTPHeaderField: "X-Auth-Token")
        } else if Self.usesInoreaderOAuth(config) {
            // Desktop parity (providers/inoreader.py _headers): the
            // OAuth bearer token travels with the user's own app id
            // and key, so Inoreader can attribute the call.
            request.setValue("Bearer \(config.token)", forHTTPHeaderField: "Authorization")
            request.setValue(config.inoreaderAppID, forHTTPHeaderField: "AppId")
            request.setValue(config.inoreaderAppKey, forHTTPHeaderField: "AppKey")
        } else {
            request.setValue("GoogleLogin auth=\(config.token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LibraryError.httpStatus(http.statusCode)
        }
        return data
    }
}
