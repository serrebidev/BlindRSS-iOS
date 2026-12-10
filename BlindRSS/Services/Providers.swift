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
/// provider-prefixed ids ("miniflux:123", "greader:inoreader:456"), and
/// read state is pushed back on the next sync.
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

    private static var query: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: service,
         kSecAttrAccount as String: account]
    }

    static func read() -> String? {
        var query = self.query
        query[kSecReturnData as String] = true
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    @discardableResult
    static func write(_ value: String) -> Bool {
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return true }
        guard let data = value.data(using: .utf8) else { return false }
        var attributes = query
        attributes[kSecValueData as String] = data
        attributes[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        return SecItemAdd(attributes as CFDictionary, nil) == errSecSuccess
    }

    static func clear() { SecItemDelete(query as CFDictionary) }
}

struct HostedConfig {
    var kind: HostedProviderKind
    var baseURL: String
    var username: String
    var token: String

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
        return HostedConfig(kind: kind,
                            baseURL: defaults.string(forKey: "hosted.baseURL") ?? kind.defaultBaseURL,
                            username: defaults.string(forKey: "hosted.username") ?? "",
                            token: token)
    }

    /// Token first, metadata only on a confirmed Keychain write, so the
    /// stored account is never metadata pointing at a missing token.
    @discardableResult
    func save() -> Bool {
        guard HostedTokenStore.write(token) else { return false }
        let defaults = UserDefaults.standard
        defaults.set(kind.rawValue, forKey: "hosted.kind")
        defaults.set(baseURL, forKey: "hosted.baseURL")
        defaults.set(username, forKey: "hosted.username")
        defaults.removeObject(forKey: "hosted.token")
        return true
    }

    static func clear() {
        HostedTokenStore.clear()
        for key in ["hosted.kind", "hosted.baseURL", "hosted.username", "hosted.token"] {
            UserDefaults.standard.removeObject(forKey: key)
        }
    }
}

/// A credential sign-in failure the settings screen can speak as-is.
/// No case carries the password, so an error can never leak it into a
/// status message or a log.
enum HostedLoginError: LocalizedError {
    case unsupportedProvider(String)
    case missingCredentials(String)
    case rejected(String)
    case httpStatus(String, Int)
    case noToken(String)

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

    private func announce(_ message: String) {
        if !quiet { Announcer.announce(message) }
    }

    /// Pulls feeds and latest entries into the local library. Returns new count.
    @discardableResult
    func sync(config: HostedConfig, in context: ModelContext) async throws -> Int {
        switch config.kind {
        case .miniflux: return try await syncMiniflux(config: config, in: context)
        default: return try await syncGReader(config: config, in: context)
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

    func moveMinifluxFeed(_ feed: Feed, to title: String, config: HostedConfig) async throws -> String {
        guard let id = Int(feed.id.dropFirst("miniflux:".count)) else { throw LibraryError.invalidURL }
        let categories = try await request(config: config, path: "/v1/categories", decode: [MFCat].self)
        let category: MFCat
        if let existing = categories.first(where: { $0.title.caseInsensitiveCompare(title) == .orderedSame }) {
            category = existing
        } else {
            category = try await request(config: config, path: "/v1/categories", decode: MFCat.self,
                                         method: "POST", body: ["title": title])
        }
        let updated = try await request(config: config, path: "/v1/feeds/\(id)", decode: MFFeed.self,
                                        method: "PUT", body: ["category_id": category.id])
        return updated.category?.title ?? category.title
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
                if existing.category != category { existing.category = category }
            } else {
                let feed = Feed(id: feedID, url: mfeed.feed_url, title: mfeed.title,
                                category: category)
                context.insert(feed)
                feedsByID[feedID] = feed
            }
        }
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
                    // Write only real changes: an unconditional write dirties
                    // every synced article and re-renders every visible row.
                    let isRead = entry.status == "read"
                    if existing.isRead != isRead { existing.isRead = isRead }
                    if existing.isFavorite != entry.starred { existing.isFavorite = entry.starred }
                    continue
                }
                if tombstones[feed.id]?.suppressesURL(
                    entry.url, ambiguous: ambiguousByFeedID[feed.id] ?? []) == true { continue }
                let article = Article(id: articleID, title: entry.title, url: entry.url,
                                      content: entry.content ?? "", dateRaw: entry.published_at ?? "",
                                      author: entry.author ?? "", isRead: entry.status == "read",
                                      isFavorite: entry.starred,
                                      mediaURL: entry.enclosures?.first?.url,
                                      mediaType: entry.enclosures?.first?.mime_type, feed: feed)
                article.date = entry.published_at.flatMap(FeedParser.parseDate)
                feed.articles.append(article)
                context.insert(article)
                articlesByFeedID[feed.id]?[articleID] = article
                added += 1
            }
            fetched += page.entries.count
            try context.save()
            announce("Fetched \(fetched) articles.")
            if page.entries.count < pageSize { break }
        }
        announce("Miniflux sync complete. \(added) new articles from \(feeds.count) feeds.")
        return added
    }

    // MARK: Google Reader API (Inoreader, The Old Reader, BazQux)

    private struct GRSubs: Decodable, Sendable { let subscriptions: [GRSub] }
    private struct GRSub: Decodable, Sendable { let id: String; let title: String; let url: String?; let categories: [GRSubCat]? }
    private struct GRSubCat: Decodable, Sendable { let label: String? }
    private struct GRItems: Decodable, Sendable { let items: [GRItem]? }
    private struct GRItem: Decodable, Sendable {
        let id: String; let title: String?; let published: Int?
        let canonical: [GRLink]?; let alternate: [GRLink]?
        let summary: GRContent?; let content: GRContent?
        let author: String?; let enclosure: [GRLink]?
        let categories: [String]?
    }
    private struct GRLink: Decodable, Sendable { let href: String?; let type: String? }
    private struct GRContent: Decodable, Sendable { let content: String? }

    private func syncGReader(config: HostedConfig, in context: ModelContext) async throws -> Int {
        let subs: GRSubs = try await request(config: config, path: "/reader/api/0/subscription/list?output=json", decode: GRSubs.self)
        var feedsByID = fetchAllFeedsByID(in: context)
        var added = 0
        // Deletion tombstones, loaded once (#9), as in Miniflux sync.
        let tombstones = DeletionTombstones.indexesByFeedID(in: context)
        for sub in subs.subscriptions {
            let feedID = "greader:\(config.kind.rawValue):\(sub.id)"
            let feed: Feed
            if let existing = feedsByID[feedID] {
                feed = existing
            } else {
                feed = Feed(id: feedID, url: sub.url ?? "", title: sub.title,
                            category: sub.categories?.first?.label ?? Category.uncategorized)
                context.insert(feed)
                feedsByID[feedID] = feed
            }
            var knownIDs = Set(feed.articles.map(\.id))
            let encoded = sub.id.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? sub.id
            let items: GRItems = try await request(config: config, path: "/reader/api/0/stream/contents/\(encoded)?n=50&output=json", decode: GRItems.self)
            let batch = items.items ?? []
            let ambiguousURLs = DeletionTombstoneIndex.ambiguousURLs(batch.map {
                (id: "greader:\(config.kind.rawValue):\($0.id)",
                 url: $0.canonical?.first?.href ?? $0.alternate?.first?.href ?? "")
            })
            for item in batch {
                let articleID = "greader:\(config.kind.rawValue):\(item.id)"
                if knownIDs.contains(articleID) { continue }
                knownIDs.insert(articleID)
                let link = item.canonical?.first?.href ?? item.alternate?.first?.href ?? ""
                if let index = tombstones[feed.id],
                   index.suppressesID(articleID: articleID)
                    || index.suppressesURL(link, ambiguous: ambiguousURLs) { continue }
                let cats = item.categories ?? []
                let article = Article(id: articleID, title: item.title ?? "Untitled", url: link,
                                      content: item.content?.content ?? item.summary?.content ?? "",
                                      date: item.published.map { Date(timeIntervalSince1970: TimeInterval($0)) },
                                      author: item.author ?? "",
                                      isRead: cats.contains(where: { $0.hasSuffix("/state/com.google/read") }),
                                      isFavorite: cats.contains(where: { $0.hasSuffix("/state/com.google/starred") }),
                                      mediaURL: item.enclosure?.first?.href,
                                      mediaType: item.enclosure?.first?.type, feed: feed)
                feed.articles.append(article)
                context.insert(article)
                added += 1
            }
        }
        try context.save()
        announce("Hosted sync complete. \(added) new articles.")
        return added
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
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        let pairs = fields.keys.sorted().map { key in
            "\(key.addingPercentEncoding(withAllowedCharacters: allowed) ?? key)="
                + "\((fields[key] ?? "").addingPercentEncoding(withAllowedCharacters: allowed) ?? "")"
        }
        return Data(pairs.joined(separator: "&").utf8)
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
        guard let base = Self.requestBaseURL(for: config),
              let url = URL(string: base + path) else { throw LibraryError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if config.kind == .miniflux {
            request.setValue(config.token, forHTTPHeaderField: "X-Auth-Token")
        } else {
            request.setValue("GoogleLogin auth=\(config.token)", forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            throw LibraryError.httpStatus(http.statusCode)
        }
        // Miniflux pages are ~4 MB of JSON; decoding on the main actor
        // stalled the UI. Decode detached and hand back the value.
        return try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(T.self, from: data)
        }.value
    }
}
