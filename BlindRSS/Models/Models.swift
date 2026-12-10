// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData

// SwiftData mirror of the desktop SQLite schema (core/db.py in BlindRSS).
// Desktop table names are kept in comments so a future importer can map a
// desktop rss.db onto these models field for field.

/// Desktop table: feeds (id, url, title, title_is_custom, category, icon_url)
@Model
final class Feed {
    @Attribute(.unique) var id: String
    var url: String
    var title: String
    var titleIsCustom: Bool
    var category: String
    var iconURL: String?
    /// BCP-47 tag the feed declares for its content, if any (desktop Feed.language).
    var language: String?
    /// The description the feed itself publishes (desktop View Feed Description).
    var feedDescription: String?
    /// Whether new articles from this feed count toward the new-article
    /// notification (desktop Feed Properties: notifications for this feed).
    var notificationsEnabled: Bool = true
    var lastError: String?
    var lastErrorAt: Date?
    var lastSuccessAt: Date?
    var consecutiveFailures: Int

    @Relationship(deleteRule: .cascade, inverse: \Article.feed)
    var articles: [Article]

    init(id: String, url: String, title: String, titleIsCustom: Bool = false,
         category: String = Category.uncategorized, iconURL: String? = nil, language: String? = nil) {
        self.id = id
        self.url = url
        self.title = title
        self.titleIsCustom = titleIsCustom
        self.category = category
        self.iconURL = iconURL
        self.language = language
        self.consecutiveFailures = 0
        self.articles = []
    }

    /// Mirrored from a hosted account (Providers.swift id prefixes). These
    /// refresh through the account, never by fetching their feed URL.
    var isHosted: Bool { id.hasPrefix("miniflux:") || id.hasPrefix("greader:") }
}

/// Desktop table: articles (id, feed_id, title, url, content, description,
/// date, author, is_read, is_favorite, media_url, media_type, chapter_url, opened_at)
@Model
final class Article {
    @Attribute(.unique) var id: String
    var title: String
    var url: String
    var content: String
    var summary: String?
    var date: Date?
    /// Original date string from the feed, kept for parity with desktop `date TEXT`.
    var dateRaw: String
    var author: String
    var isRead: Bool
    var isFavorite: Bool
    var mediaURL: String?
    var mediaType: String?
    /// Podcasting 2.0 chapters document URL from the feed, if any.
    var chapterURL: String?
    /// Extra categories a Filter Rule labeled this article with (desktop
    /// article_labels). The article also shows under these categories.
    var labels: [String] = []
    /// Category a Filter Rule moved this article to (desktop rule "move").
    /// Shown there instead of only under its feed's category.
    var movedCategory: String?
    /// Moved out of its feed's list by the delete behaviour "move to
    /// category": visible only under `movedCategory`.
    var hiddenFromFeed: Bool = false
    /// Local filename in Documents/Downloads once the media is downloaded.
    var localFileName: String?
    var openedAt: Date?
    /// Durable hosted outbox (#7): the read/favorite value this device
    /// still owes the provider, or nil when nothing is owed. Optional
    /// additions, so SwiftData migrates existing stores lightly. The
    /// local isRead/isFavorite already shows the value; refresh must
    /// not overwrite a field that is still pending, and a failed push
    /// simply leaves it set for the next attempt.
    var pendingHostedRead: Bool?
    var pendingHostedFavorite: Bool?

    var feed: Feed?

    @Relationship(deleteRule: .cascade, inverse: \Chapter.article)
    var chapters: [Chapter]

    init(id: String, title: String, url: String, content: String, summary: String? = nil,
         date: Date? = nil, dateRaw: String = "", author: String = "",
         isRead: Bool = false, isFavorite: Bool = false,
         mediaURL: String? = nil, mediaType: String? = nil, feed: Feed? = nil) {
        self.id = id
        self.title = title
        self.url = url
        self.content = content
        self.summary = summary
        self.date = date
        self.dateRaw = dateRaw
        self.author = author
        self.isRead = isRead
        self.isFavorite = isFavorite
        self.mediaURL = mediaURL
        self.mediaType = mediaType
        self.feed = feed
        self.chapters = []
    }

    var hasMedia: Bool { !(mediaURL ?? "").isEmpty }

    /// Mirrored from a hosted account (Providers.swift id prefixes), so
    /// read and favorite changes are owed to that provider (#7).
    var isHosted: Bool { id.hasPrefix("miniflux:") || id.hasPrefix("greader:") }
}

/// Desktop table: categories (id, title). Nesting needs no schema of its
/// own: like the desktop (core/db.py), the full category path string stored
/// on each feed is the folder identity, so `parent` stays unused.
@Model
final class Category {
    static let uncategorized = "Uncategorized"

    @Attribute(.unique) var id: String
    @Attribute(.unique) var title: String
    var parent: String?

    init(title: String, parent: String? = nil) {
        self.id = title
        self.title = title
        self.parent = parent
    }
}

/// Nested category paths, matching desktop core/db.py exactly: the full
/// path ("Podcasts / Others") is the stable identity stored in
/// `Feed.category`, joined by " / ", so two subcategories that share a
/// leaf name under different parents never collide. A flat provider
/// category (Miniflux, Google Reader labels) is simply a single-segment
/// path and behaves exactly as before; existing flat categories need no
/// migration because the stored string does not change.
enum CategoryPath {
    /// Desktop CATEGORY_PATH_SEP.
    static let separator = " / "

    /// Path segments root to leaf. Empty, whitespace-only, and
    /// Uncategorized paths have none; empty segments left by a
    /// malformed path ("Tech /  / News") are dropped, never kept as
    /// nameless folders.
    static func components(_ path: String) -> [String] {
        let trimmed = path.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed != Category.uncategorized else { return [] }
        return trimmed.components(separatedBy: separator)
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// The canonical stored identity: cleaned segments rejoined, or
    /// Uncategorized when nothing usable remains.
    static func normalized(_ path: String) -> String {
        let parts = components(path)
        return parts.isEmpty ? Category.uncategorized : parts.joined(separator: separator)
    }

    /// Last segment, for display (desktop category_display_leaf).
    static func leaf(of path: String) -> String {
        components(path).last ?? Category.uncategorized
    }

    /// Parent path, or nil for a top-level folder and Uncategorized.
    static func parent(of path: String) -> String? {
        let parts = components(path)
        guard parts.count > 1 else { return nil }
        return parts.dropLast().joined(separator: separator)
    }

    /// Strips the path separator out of a single leaf name so it cannot
    /// corrupt the path encoding (desktop sanitize_category_leaf).
    static func sanitizeLeaf(_ leaf: String) -> String {
        leaf.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: separator, with: " - ")
    }

    /// Appends an OPML folder title to a path (desktop
    /// _opml_append_category): a title that itself carries the separator
    /// nests segment by segment, and an empty or Uncategorized title
    /// leaves the path where it was instead of adding a nameless level.
    static func appending(_ folderTitle: String, to path: String) -> String {
        var parts = components(path)
        for part in components(folderTitle) {
            let leaf = sanitizeLeaf(part)
            if !leaf.isEmpty { parts.append(leaf) }
        }
        return parts.isEmpty ? Category.uncategorized : parts.joined(separator: separator)
    }

    /// Whether `path` is `branch` itself or inside it, compared segment
    /// by segment: "Tech" contains "Tech / News" but never "Technology",
    /// and "Tech / News" never contains "Tech / Newsletter".
    /// Uncategorized contains only uncategorized feeds.
    static func contains(_ branch: String, _ path: String) -> Bool {
        let branchParts = components(branch)
        guard !branchParts.isEmpty else { return normalized(path) == Category.uncategorized }
        let parts = components(path)
        return parts.count >= branchParts.count && Array(parts.prefix(branchParts.count)) == branchParts
    }

    /// `path` with its `old` branch prefix replaced by `new`, or nil when
    /// the path is outside that branch. Renaming or moving a folder
    /// rewrites the whole branch through this, descendants included.
    static func rewriting(_ path: String, from old: String, to new: String) -> String? {
        guard contains(old, path) else { return nil }
        let suffix = components(path).dropFirst(components(old).count)
        let parts = components(new) + suffix
        return parts.isEmpty ? Category.uncategorized : parts.joined(separator: separator)
    }

    /// The full path as VoiceOver should say it, root first, so two
    /// folders both named News are distinguishable by ear:
    /// "Tech, News" against "Video, News".
    static func spoken(_ path: String) -> String {
        let parts = components(path)
        return parts.isEmpty ? Category.uncategorized : parts.joined(separator: ", ")
    }

    /// Every distinct path in `paths`, normalized, plus each ancestor
    /// folder a nested path implies, sorted. A library holding only
    /// "Tech / News" still offers "Tech" to browse, move into, or export.
    static func allPaths(_ paths: [String]) -> [String] {
        var set = Set<String>()
        for path in paths {
            let parts = components(path)
            guard !parts.isEmpty else {
                set.insert(Category.uncategorized)
                continue
            }
            for count in 1...parts.count {
                set.insert(parts.prefix(count).joined(separator: separator))
            }
        }
        return set.sorted()
    }

    /// The folder tree over `feeds`: one node per distinct full path,
    /// ancestors included even when they hold no feeds directly, with
    /// Uncategorized as its own top-level folder. Same-named leaves
    /// under different parents stay separate nodes.
    static func folders(for feeds: [Feed]) -> [CategoryFolder] {
        var byPath: [String: [Feed]] = [:]
        for feed in feeds { byPath[normalized(feed.category), default: []].append(feed) }
        let paths = allPaths(Array(byPath.keys))
        func node(_ path: String) -> CategoryFolder {
            CategoryFolder(path: path,
                           children: paths.filter { parent(of: $0) == path }.map(node),
                           feeds: byPath[path] ?? [])
        }
        return paths.filter { parent(of: $0) == nil }.map(node)
    }
}

/// One folder in the category tree: its full path is its identity, its
/// feeds are the ones filed directly in it, and its children are the
/// folders nested one level below.
struct CategoryFolder: Identifiable {
    let path: String
    var children: [CategoryFolder]
    var feeds: [Feed]

    var id: String { path }

    /// Feeds in this folder and everything under it.
    var feedCount: Int { feeds.count + children.reduce(0) { $0 + $1.feedCount } }
}

/// Desktop table: chapters (id, article_id, start, title, href)
@Model
final class Chapter {
    @Attribute(.unique) var id: String
    var start: Double
    var title: String
    var href: String?

    var article: Article?

    init(id: String, start: Double, title: String, href: String? = nil, article: Article? = nil) {
        self.id = id
        self.start = start
        self.title = title
        self.href = href
        self.article = article
    }
}

/// Desktop table: playback_state (id, position_ms, duration_ms, updated_at, completed, title)
@Model
final class PlaybackState {
    @Attribute(.unique) var id: String
    var position: TimeInterval
    var duration: TimeInterval?
    var updatedAt: Date
    var completed: Bool
    var title: String?

    init(id: String, position: TimeInterval, duration: TimeInterval? = nil,
         completed: Bool = false, title: String? = nil) {
        self.id = id
        self.position = position
        self.duration = duration
        self.updatedAt = Date()
        self.completed = completed
        self.title = title
    }
}

/// Desktop table: smart_folders (id, name, rule_json, position).
/// Rule fields are the iOS form of the desktop rule tree leaves.
@Model
final class SmartFolder {
    @Attribute(.unique) var id: String
    var name: String
    /// all, unread, or favorites
    var readState: String
    var titleContains: String
    var feedTitleContains: String
    var hasMediaOnly: Bool
    var position: Int

    init(name: String, readState: String = "all", titleContains: String = "",
         feedTitleContains: String = "", hasMediaOnly: Bool = false, position: Int = 0) {
        self.id = UUID().uuidString
        self.name = name
        self.readState = readState
        self.titleContains = titleContains
        self.feedTitleContains = feedTitleContains
        self.hasMediaOnly = hasMediaOnly
        self.position = position
    }

    func matches(_ article: Article) -> Bool {
        switch readState {
        case "unread": if article.isRead { return false }
        case "favorites": if !article.isFavorite { return false }
        default: break
        }
        if !titleContains.isEmpty,
           !article.title.localizedCaseInsensitiveContains(titleContains) { return false }
        if !feedTitleContains.isEmpty,
           !(article.feed?.title.localizedCaseInsensitiveContains(feedTitleContains) ?? false) { return false }
        if hasMediaOnly, !article.hasMedia { return false }
        return true
    }
}

/// The combined effect of every Filter Rule that matched one article
/// (desktop core/filters.py evaluate_pipeline). Boolean actions OR
/// together, the last move wins, labels union in first-seen order.
struct FilterEffects: Equatable {
    var markRead = false
    var favorite = false
    var delete = false
    var skipNotification = false
    var moveCategory: String?
    var labels: [String] = []
}

/// Desktop table: filter_rules (id, name, rule_json, actions_json, enabled, stop, position).
/// Applied to articles as they arrive during refresh. The action set is the
/// desktop one: mark read, favorite, delete, skip notification, move to a
/// category, and label with a category; a rule flagged stop ends the
/// pipeline for that article once it has matched.
@Model
final class FilterRule {
    @Attribute(.unique) var id: String
    var name: String
    /// title, content, feed, or author
    var field: String
    var contains: String
    /// Legacy single action (markRead, favorite, or delete) kept for rules
    /// saved before the full action set; used when no do* flag is set.
    var action: String
    var doMarkRead: Bool = false
    var doFavorite: Bool = false
    var doDelete: Bool = false
    var skipNotification: Bool = false
    /// Category to move matching articles to ("" = no move).
    var moveCategory: String = ""
    /// Category to also label matching articles with ("" = no label).
    var labelCategory: String = ""
    /// Stop processing later rules for an article this rule matched.
    var stop: Bool = false
    var enabled: Bool
    var position: Int

    init(name: String, field: String = "title", contains: String = "",
         action: String = "markRead", enabled: Bool = true, position: Int = 0) {
        self.id = UUID().uuidString
        self.name = name
        self.field = field
        self.contains = contains
        self.action = action
        self.enabled = enabled
        self.position = position
    }

    func matches(_ article: Article) -> Bool {
        guard enabled, !contains.isEmpty else { return false }
        let haystack: String
        switch field {
        case "content": haystack = HTMLText.plainText(from: article.content)
        case "feed": haystack = article.feed?.title ?? ""
        case "author": haystack = article.author
        default: haystack = article.title
        }
        return haystack.localizedCaseInsensitiveContains(contains)
    }

    /// This rule's boolean actions: the do* flags, falling back to the
    /// legacy single action for rules saved before they existed.
    var effectiveActions: (markRead: Bool, favorite: Bool, delete: Bool) {
        // The legacy fallback applies only when the rule carries no
        // new-style action at all; a rule whose only actions are
        // skip/move/label must not resurrect its legacy single action.
        if doMarkRead || doFavorite || doDelete || skipNotification
            || !moveCategory.isEmpty || !labelCategory.isEmpty {
            return (doMarkRead, doFavorite, doDelete)
        }
        return (action == "markRead", action == "favorite", action == "delete")
    }

    /// True when the rule would do nothing (desktop rejects such rules).
    var hasNoActions: Bool {
        let actions = effectiveActions
        return !actions.markRead && !actions.favorite && !actions.delete
            && !skipNotification && moveCategory.isEmpty && labelCategory.isEmpty
    }

    /// Runs the ordered pipeline over one article (desktop evaluate_pipeline).
    static func pipeline(rules: [FilterRule], article: Article) -> FilterEffects {
        var effects = FilterEffects()
        for rule in rules where rule.matches(article) {
            let actions = rule.effectiveActions
            effects.markRead = effects.markRead || actions.markRead
            effects.favorite = effects.favorite || actions.favorite
            effects.delete = effects.delete || actions.delete
            effects.skipNotification = effects.skipNotification || rule.skipNotification
            if !rule.moveCategory.isEmpty { effects.moveCategory = rule.moveCategory }
            if !rule.labelCategory.isEmpty, !effects.labels.contains(rule.labelCategory) {
                effects.labels.append(rule.labelCategory)
            }
            if rule.stop { break }
        }
        return effects
    }
}

/// Desktop persistent searches: a saved search term kept as its own item,
/// re-evaluated against the current articles whenever it is opened.
@Model
final class SavedSearch {
    @Attribute(.unique) var id: String
    var name: String
    var term: String
    var position: Int

    init(name: String, term: String, position: Int = 0) {
        self.id = UUID().uuidString
        self.name = name
        self.term = term
        self.position = position
    }

    /// Same fields the article list search matches.
    func matches(_ article: Article, titlesOnly: Bool = false) -> Bool {
        if article.title.localizedCaseInsensitiveContains(term) { return true }
        if titlesOnly { return false }
        return article.content.localizedCaseInsensitiveContains(term)
            || article.author.localizedCaseInsensitiveContains(term)
    }
}

/// Desktop table: deleted_articles. Snapshot plus tombstone: the row keeps a
/// deleted article restorable and stops refresh from resurrecting it.
@Model
final class DeletedArticle {
    @Attribute(.unique) var id: String
    var feedID: String
    var articleID: String
    var url: String?
    var deletedAt: Date
    var title: String?
    var content: String?
    var summary: String?
    var dateRaw: String?
    var author: String?
    var mediaURL: String?
    var mediaType: String?
    var isRead: Bool?
    var isFavorite: Bool?
    var purged: Bool

    init(feedID: String, article: Article) {
        self.id = "\(feedID):\(article.id)"
        self.feedID = feedID
        self.articleID = article.id
        self.url = article.url
        self.deletedAt = Date()
        self.title = article.title
        self.content = article.content
        self.summary = article.summary
        self.dateRaw = article.dateRaw
        self.author = article.author
        self.mediaURL = article.mediaURL
        self.mediaType = article.mediaType
        self.isRead = article.isRead
        self.isFavorite = article.isFavorite
        self.purged = false
    }

    /// Re-snapshots a reused row (the same article deleted again after a
    /// restore, or a stale row found beside a live article), so the bin
    /// never shows an old copy and a soft delete is always recoverable.
    func refreshSnapshot(from article: Article) {
        url = article.url
        deletedAt = Date()
        title = article.title
        content = article.content
        summary = article.summary
        dateRaw = article.dateRaw
        author = article.author
        mediaURL = article.mediaURL
        mediaType = article.mediaType
        isRead = article.isRead
        isFavorite = article.isFavorite
        purged = false
    }

    /// Turns the row into a permanent suppression record (#9): only the
    /// feed, the article identifier, the link, and the date stay, so
    /// "permanently deleted" never retains the title, body, summary,
    /// author, or media. The row itself is kept for as long as the feed
    /// is subscribed: pruning it by age would let an item still present
    /// upstream come back, and a stripped row is a few short strings.
    /// Removing the feed removes its tombstones with it.
    func markPermanentlyDeleted() {
        purged = true
        deletedAt = Date()
        if (url ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { url = nil }
        title = nil
        content = nil
        summary = nil
        dateRaw = nil
        author = nil
        mediaURL = nil
        mediaType = nil
        isRead = nil
        isFavorite = nil
    }
}

/// One feed's deletion tombstones, indexed for a refresh (#9). Matching
/// is always scoped to the feed the row was deleted from, so the same
/// identifier or link in another feed is a different article and is
/// never suppressed. Soft-deleted and permanently deleted rows suppress
/// alike; only the bin and restore tell them apart.
struct DeletionTombstoneIndex {
    private let articleIDs: Set<String>
    private let urls: Set<String>
    /// Canonical enclosure keys (finding 5). `DeletedArticle.mediaURL`
    /// already stores the enclosure for soft tombstones, and is
    /// stripped on permanent deletion, so purged rows simply never
    /// match by media; matching happens only when a media URL is present.
    private let mediaKeys: Set<String>

    init(rows: [DeletedArticle] = []) {
        articleIDs = Set(rows.map(\.articleID))
        urls = Set(rows.compactMap { Self.normalizedURL($0.url ?? "") })
        mediaKeys = Set(rows.compactMap { row -> String? in
            guard let media = row.mediaURL?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !media.isEmpty else { return nil }
            return PodcastArchive.canonicalURL(media, media: true)
        })
    }

    /// Exact link matching apart from surrounding whitespace. Case,
    /// tracking parameters, and trailing slashes are left alone: guessing
    /// that two different links are one article would suppress articles
    /// the user never deleted. A blank link matches nothing, so linkless
    /// entries cannot suppress each other.
    static func normalizedURL(_ raw: String) -> String? {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    /// Links one refresh batch uses for more than one distinct article,
    /// such as every item pointing at the site's front page. A shared
    /// link does not identify an article, so it is never matched by
    /// link; identifiers still match. The same article listed twice
    /// under one identifier is not ambiguous.
    static func ambiguousURLs(_ pairs: [(id: String, url: String)]) -> Set<String> {
        var idsByURL: [String: Set<String>] = [:]
        for pair in pairs {
            guard let url = normalizedURL(pair.url) else { continue }
            idsByURL[url, default: []].insert(pair.id)
        }
        return Set(idsByURL.filter { $0.value.count > 1 }.keys)
    }

    /// Identifier match: the stored article id, or a legacy bare guid.
    func suppressesID(articleID: String, alternateID: String? = nil) -> Bool {
        articleIDs.contains(articleID) || alternateID.map(articleIDs.contains) == true
    }

    /// Link match, for an upstream guid change under the same link.
    /// Callers apply this only to articles not already stored, so a
    /// tombstone blocks a re-add without freezing a live article that
    /// happens to share the link.
    func suppressesURL(_ raw: String, ambiguous: Set<String> = []) -> Bool {
        guard let url = Self.normalizedURL(raw), !ambiguous.contains(url) else { return false }
        return urls.contains(url)
    }

    /// Enclosure match, for a deleted episode whose GUID and page link
    /// both changed but whose media URL stayed the same (finding 5).
    /// Canonical comparison drops volatile signing parameters, so a
    /// re-signed enclosure still matches. Callers gate this to
    /// recovered merges and skip keys shared by several batch entries
    /// (`ambiguousMedia`), mirroring the link rule above.
    func suppressesMedia(_ raw: String?, ambiguousMedia: Set<String> = []) -> Bool {
        guard let raw,
              let media = Self.normalizedURL(raw) else { return false }
        let key = PodcastArchive.canonicalURL(media, media: true)
        guard !ambiguousMedia.contains(key) else { return false }
        return mediaKeys.contains(key)
    }
}

/// Fetches tombstone indexes for the refresh paths. Local refresh asks
/// for one feed; hosted sync loads every row once instead of fetching
/// per feed (698 feeds on the reference Miniflux account).
@MainActor
enum DeletionTombstones {
    static func index(feedID: String, in context: ModelContext) -> DeletionTombstoneIndex {
        let rows = (try? context.fetch(FetchDescriptor<DeletedArticle>(
            predicate: #Predicate { $0.feedID == feedID }))) ?? []
        return DeletionTombstoneIndex(rows: rows)
    }

    static func indexesByFeedID(in context: ModelContext) -> [String: DeletionTombstoneIndex] {
        let rows = (try? context.fetch(FetchDescriptor<DeletedArticle>())) ?? []
        return Dictionary(grouping: rows, by: \.feedID)
            .mapValues { DeletionTombstoneIndex(rows: $0) }
    }
}
