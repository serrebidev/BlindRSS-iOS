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
        while fetched < maxEntries {
            let page: MFEntries = try await request(
                config: config,
                path: "/v1/entries?order=published_at&direction=desc&limit=\(pageSize)&offset=\(fetched)",
                decode: MFEntries.self)
            if page.entries.isEmpty { break }
            for entry in page.entries {
                guard let feed = feedsByID["miniflux:\(entry.feed_id)"] else { continue }
                if articlesByFeedID[feed.id] == nil {
                    var dict: [String: Article] = [:]
                    for article in feed.articles { dict[article.id] = article }
                    articlesByFeedID[feed.id] = dict
                }
                let articleID = "miniflux:\(entry.id)"
                if let existing = articlesByFeedID[feed.id]?[articleID] {
                    // Write only real changes: an unconditional write dirties
                    // every synced article and re-renders every visible row.
                    let isRead = entry.status == "read"
                    if existing.isRead != isRead { existing.isRead = isRead }
                    if existing.isFavorite != entry.starred { existing.isFavorite = entry.starred }
                    continue
                }
                let article = Self.insertMinifluxArticle(entry, into: feed, in: context)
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
        var added = 0
        for sub in subs.subscriptions {
            guard let feed = feedsByID["greader:\(config.kind.rawValue):\(sub.id)"] else { continue }
            added += try await importGReaderItems(streamID: sub.id, config: config, into: feed, in: context)
        }
        try context.save()
        announce("Hosted sync complete. \(added) new articles.")
        return added
    }

    /// New items of one Google Reader stream; known articles are left
    /// as they are (read and favorite push-back is #7's ground).
    private func importGReaderItems(streamID: String, config: HostedConfig,
                                    into feed: Feed, in context: ModelContext) async throws -> Int {
        var knownIDs = Set(feed.articles.map(\.id))
        let encoded = streamID.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? streamID
        let items: GRItems = try await request(config: config, path: "/reader/api/0/stream/contents/\(encoded)?n=50&output=json", decode: GRItems.self)
        var added = 0
        for item in items.items ?? [] {
            let articleID = "greader:\(config.kind.rawValue):\(item.id)"
            if knownIDs.contains(articleID) { continue }
            knownIDs.insert(articleID)
            let link = item.canonical?.first?.href ?? item.alternate?.first?.href ?? ""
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
            for entry in entries.entries { _ = Self.insertMinifluxArticle(entry, into: feed, in: context) }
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
                                  method: "POST", form: form)
        } catch LibraryError.httpStatus(let status) {
            throw HostedSubscriptionError.httpStatus(config.kind.title, action, status)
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

    /// One authenticated provider request. JSON body for Miniflux,
    /// form body for Google Reader subscription edits, no body for a
    /// DELETE that answers 204.
    private func perform(config: HostedConfig, path: String, method: String = "GET",
                         body: [String: Any]? = nil, form: [String: String]? = nil) async throws -> Data {
        guard let base = Self.requestBaseURL(for: config),
              let url = URL(string: base + path) else { throw LibraryError.invalidURL }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        request.httpMethod = method
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        } else if let form {
            request.httpBody = Self.formURLEncoded(form)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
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
        return data
    }

    private func request<T: Decodable & Sendable>(config: HostedConfig, path: String, decode: T.Type,
                                                 method: String = "GET", body: [String: Any]? = nil) async throws -> T {
        let data = try await perform(config: config, path: path, method: method, body: body)
        // Miniflux pages are ~4 MB of JSON; decoding on the main actor
        // stalled the UI. Decode detached and hand back the value.
        return try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(T.self, from: data)
        }.value
    }
}
