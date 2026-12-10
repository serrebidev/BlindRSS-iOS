// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData

/// Whole-library backup (#18): a versioned JSON DTO over every
/// SwiftData model, plus an explicit UserDefaults settings allowlist.
/// The SwiftData models are not Codable and several initializers mint
/// fresh ids or timestamps, so restore builds plain DTOs first,
/// validates the whole file, builds every model object detached, and
/// only then replaces the live library in one save (rollback on any
/// throw, settings applied only after that save succeeds).
///
/// Secrets are out by construction: the hosted token lives in the
/// Keychain, YouTube refresh tokens in the Keychain, and site cookies
/// in HTTPCookieStorage. None of those sources is read here, and the
/// settings side is an allowlist, never a dump of UserDefaults, so
/// keys like "hosted.token" (legacy), "youtube.clientSecret",
/// "youtube.deviceID", and "playQueue.ids" can never reach a backup.

enum BackupError: LocalizedError, Equatable {
    case notABackup
    case unsupportedVersion(Int)
    case damaged(String)
    case tooLarge

    var errorDescription: String? {
        switch self {
        case .notABackup:
            return "This file is not a BlindRSS library backup. Nothing was changed."
        case .unsupportedVersion(let version):
            return "This backup uses format version \(version), which this version of BlindRSS cannot read. Nothing was changed."
        case .damaged(let detail):
            return "This backup is damaged or incomplete: \(detail) Nothing was changed."
        case .tooLarge:
            return "This file is too large to be a BlindRSS library backup. Nothing was changed."
        }
    }
}

/// One allowlisted setting value. Encoded as a single-key object
/// ("bool", "int", "double", "string", or "data") so the file stays
/// readable and a wrong-typed value is a decode error, not a guess.
enum BackupSettingValue: Codable, Equatable {
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case data(Data)

    var kindName: String {
        switch self {
        case .bool: return "bool"
        case .int: return "int"
        case .double: return "double"
        case .string: return "string"
        case .data: return "data"
        }
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: DynamicKey.self)
        for key in container.allKeys {
            switch key.stringValue {
            case "bool": self = .bool(try container.decode(Bool.self, forKey: key)); return
            case "int": self = .int(try container.decode(Int.self, forKey: key)); return
            case "double": self = .double(try container.decode(Double.self, forKey: key)); return
            case "string": self = .string(try container.decode(String.self, forKey: key)); return
            case "data": self = .data(try container.decode(Data.self, forKey: key)); return
            default: continue
            }
        }
        throw DecodingError.dataCorruptedError(forKey: DynamicKey(stringValue: "value")!,
                                               in: container,
                                               debugDescription: "Unknown backup setting value kind.")
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: DynamicKey.self)
        let key = DynamicKey(stringValue: kindName)!
        switch self {
        case .bool(let value): try container.encode(value, forKey: key)
        case .int(let value): try container.encode(value, forKey: key)
        case .double(let value): try container.encode(value, forKey: key)
        case .string(let value): try container.encode(value, forKey: key)
        case .data(let value): try container.encode(value, forKey: key)
        }
    }

    private struct DynamicKey: CodingKey {
        var stringValue: String
        var intValue: Int? { nil }
        init?(stringValue: String) { self.stringValue = stringValue }
        init?(intValue: Int) { nil }
    }
}

struct BackupSetting: Codable, Equatable {
    var key: String
    var value: BackupSettingValue
}

struct BackupFeed: Codable, Equatable {
    var id: String
    var url: String
    var title: String
    var titleIsCustom: Bool
    var category: String
    var iconURL: String?
    var language: String?
    var feedDescription: String?
    var notificationsEnabled: Bool
    var lastError: String?
    var lastErrorAt: Date?
    var lastSuccessAt: Date?
    var consecutiveFailures: Int
}

struct BackupChapter: Codable, Equatable {
    var id: String
    var start: Double
    var title: String
    var href: String?
}

struct BackupArticle: Codable, Equatable {
    var id: String
    var feedID: String
    var title: String
    var url: String
    var content: String
    var summary: String?
    var date: Date?
    var dateRaw: String
    var author: String
    var isRead: Bool
    var isFavorite: Bool
    var mediaURL: String?
    var mediaType: String?
    var chapterURL: String?
    var labels: [String]
    var movedCategory: String?
    var hiddenFromFeed: Bool
    var openedAt: Date?
    /// Durable hosted outbox values (#7), preserved so a same-account
    /// restore still owes the provider the same read/favorite state.
    var pendingHostedRead: Bool?
    var pendingHostedFavorite: Bool?
    var chapters: [BackupChapter]
    // localFileName is deliberately absent: downloaded media files are
    // not in the backup, so a restored article starts undownloaded
    // instead of pointing at a file that does not exist here.
}

struct BackupCategory: Codable, Equatable {
    var id: String
    var title: String
    var parent: String?
}

struct BackupPlaybackState: Codable, Equatable {
    var id: String
    var position: Double
    var duration: Double?
    var updatedAt: Date
    var completed: Bool
    var title: String?
}

/// A DeletedArticle row, tombstones included (#9): soft deletes keep
/// their snapshot so the bin survives a restore, permanent deletes
/// keep only the stripped suppression record.
struct BackupDeletedArticle: Codable, Equatable {
    var id: String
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
}

struct BackupSmartFolder: Codable, Equatable {
    var id: String
    var name: String
    var readState: String
    var titleContains: String
    var feedTitleContains: String
    var hasMediaOnly: Bool
    var position: Int
}

struct BackupFilterRule: Codable, Equatable {
    var id: String
    var name: String
    var field: String
    var contains: String
    var action: String
    var doMarkRead: Bool
    var doFavorite: Bool
    var doDelete: Bool
    var skipNotification: Bool
    var moveCategory: String
    var labelCategory: String
    var stop: Bool
    var enabled: Bool
    var position: Int
}

struct BackupSavedSearch: Codable, Equatable {
    var id: String
    var name: String
    var term: String
    var position: Int
}

/// The versioned whole-library backup file (format 1).
struct LibraryBackup: Codable, Equatable {
    static let expectedFormat = "blindrss-library-backup"
    static let supportedVersion = 1
    /// Generous ceiling so a wrong file (a video, an archive) is
    /// refused before decoding instead of after allocating on it.
    static let maxBytes = 1024 * 1024 * 1024

    var format: String
    var version: Int
    var createdAt: Date
    var appVersion: String
    var feeds: [BackupFeed]
    var articles: [BackupArticle]
    var categories: [BackupCategory]
    var playbackStates: [BackupPlaybackState]
    var deletedArticles: [BackupDeletedArticle]
    var smartFolders: [BackupSmartFolder]
    var filterRules: [BackupFilterRule]
    var savedSearches: [BackupSavedSearch]
    var settings: [BackupSetting]

    var chapterCount: Int { articles.reduce(0) { $0 + $1.chapters.count } }
    var tombstoneCount: Int { deletedArticles.filter(\.purged).count }

    /// Spoken summary for the restore confirmation and the result.
    var summaryText: String {
        "\(feeds.count) feeds, \(articles.count) articles, \(categories.count) categories, "
            + "\(playbackStates.count) playback positions, \(deletedArticles.count) deleted articles, "
            + "\(smartFolders.count) smart folders, \(filterRules.count) filter rules, "
            + "\(savedSearches.count) saved searches."
    }

    /// Full validation, run before anything touches the live store:
    /// format and version, duplicate ids in every collection, and
    /// referential integrity (articles and tombstones to feeds;
    /// chapters ride inside their article, so they cannot orphan).
    /// A failure here means the current library is left untouched.
    func validate() throws {
        guard format == Self.expectedFormat else { throw BackupError.notABackup }
        guard version == Self.supportedVersion else {
            throw BackupError.unsupportedVersion(version)
        }
        guard feeds.count <= 100_000, articles.count <= 1_000_000,
              categories.count <= 100_000, playbackStates.count <= 1_000_000,
              deletedArticles.count <= 1_000_000, smartFolders.count <= 100_000,
              filterRules.count <= 100_000, savedSearches.count <= 100_000 else {
            throw BackupError.tooLarge
        }
        func requireUnique(_ ids: [String], _ label: String) throws {
            var seen = Set<String>()
            for id in ids where !seen.insert(id).inserted {
                throw BackupError.damaged("Two \(label) share the same identifier.")
            }
        }
        func requireNonEmpty(_ value: String, _ label: String) throws {
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw BackupError.damaged("A \(label) is missing its \(label == "feed" ? "title or address" : "identifier").")
            }
        }
        try requireUnique(feeds.map(\.id), "feed")
        try requireUnique(articles.map(\.id), "article")
        try requireUnique(categories.map(\.id), "category")
        try requireUnique(categories.map(\.title), "category")
        try requireUnique(playbackStates.map(\.id), "playback position")
        try requireUnique(deletedArticles.map(\.id), "deleted article")
        try requireUnique(smartFolders.map(\.id), "smart folder")
        try requireUnique(filterRules.map(\.id), "filter rule")
        try requireUnique(savedSearches.map(\.id), "saved search")
        try requireUnique(settings.map(\.key), "setting")

        let feedIDs = Set(feeds.map(\.id))
        for feed in feeds {
            try requireNonEmpty(feed.id, "feed identifier")
            try requireNonEmpty(feed.title, "feed")
            try requireNonEmpty(feed.url, "feed address")
        }
        var chapterIDs = Set<String>()
        for article in articles {
            try requireNonEmpty(article.id, "article identifier")
            guard feedIDs.contains(article.feedID) else {
                throw BackupError.damaged("An article belongs to a feed that is not in this backup.")
            }
            for chapter in article.chapters {
                try requireNonEmpty(chapter.id, "chapter identifier")
                guard chapterIDs.insert(chapter.id).inserted else {
                    throw BackupError.damaged("Two chapters share the same identifier.")
                }
                guard chapter.start.isFinite, chapter.start >= 0 else {
                    throw BackupError.damaged("A chapter has an invalid start time.")
                }
            }
        }
        for category in categories {
            try requireNonEmpty(category.id, "category identifier")
            try requireNonEmpty(category.title, "category")
        }
        for state in playbackStates {
            try requireNonEmpty(state.id, "playback position identifier")
            guard state.position.isFinite, state.position >= 0,
                  (state.duration.map { $0.isFinite && $0 >= 0 } ?? true) else {
                throw BackupError.damaged("A playback position is invalid.")
            }
        }
        for row in deletedArticles {
            try requireNonEmpty(row.id, "deleted article identifier")
            try requireNonEmpty(row.articleID, "deleted article identifier")
            guard feedIDs.contains(row.feedID) else {
                throw BackupError.damaged("A deleted article belongs to a feed that is not in this backup.")
            }
        }
        for folder in smartFolders { try requireNonEmpty(folder.id, "smart folder identifier") }
        for rule in filterRules { try requireNonEmpty(rule.id, "filter rule identifier") }
        for search in savedSearches { try requireNonEmpty(search.id, "saved search identifier") }
        for setting in settings {
            guard let kind = LibraryBackupService.settingKinds[setting.key] else {
                throw BackupError.damaged("This backup contains a setting this version does not know (\(setting.key)).")
            }
            guard setting.value.kindName == kind.rawValue else {
                throw BackupError.damaged("The setting \(setting.key) has the wrong kind of value.")
            }
        }
    }
}

/// One pending backup at a time drives the restore confirmation.
extension LibraryBackup: Identifiable {
    var id: String { "\(format)-\(version)-\(createdAt.timeIntervalSince1970)" }
}

/// Export, decode, and staged restore for `LibraryBackup`.
@MainActor
enum LibraryBackupService {
    enum SettingKind: String {
        case bool, int, double, string, data
    }

    struct SettingSpec {
        var key: String
        var kind: SettingKind
    }

    /// Every UserDefaults key a backup may carry. This list is the
    /// whole settings contract: keys used for tokens, client secrets,
    /// device ids, queues, retry timers, and sidebar selection are
    /// absent on purpose and can never enter a backup.
    nonisolated static let settingAllowlist: [SettingSpec] = [
        SettingSpec(key: "refreshOnStartup", kind: .bool),
        SettingSpec(key: "refreshInterval", kind: .double),
        SettingSpec(key: "notificationsEnabled", kind: .bool),
        SettingSpec(key: "autoDownloadPodcasts", kind: .bool),
        SettingSpec(key: "maxDownloads", kind: .int),
        SettingSpec(key: "playbackSpeed", kind: .double),
        SettingSpec(key: "seekInterval", kind: .double),
        SettingSpec(key: "retentionDays", kind: .int),
        SettingSpec(key: "deleteBehavior", kind: .string),
        SettingSpec(key: "deleteCategory", kind: .string),
        SettingSpec(key: "confirmDeleteArticles", kind: .bool),
        SettingSpec(key: "searchScope", kind: .string),
        SettingSpec(key: "articlePreviews", kind: .bool),
        SettingSpec(key: "skipSponsorSegments", kind: .bool),
        SettingSpec(key: "skipSilence", kind: .bool),
        SettingSpec(key: "reader.bullets", kind: .bool),
        SettingSpec(key: "reader.quotes", kind: .bool),
        SettingSpec(key: "reader.links", kind: .bool),
        SettingSpec(key: "reader.altText", kind: .bool),
        SettingSpec(key: "fullText.thirdPartyRecovery", kind: .bool),
        SettingSpec(key: "appleIntelligence.enabled", kind: .bool),
        SettingSpec(key: "appleIntelligence.privateCloud", kind: .bool),
        SettingSpec(key: "articleActionOrder", kind: .string),
        SettingSpec(key: "equalizer", kind: .data),
        SettingSpec(key: "equalizer.userPresets", kind: .data),
        // Later slices (#4, #13, #14, #19, #20): non-secret choices
        // only. Deliberately still excluded: youtubeSync.knownChannels
        // ([String] memory, no scalar kind), the per-feed backfill
        // continuation/status keys, hosted.paging.v1 continuation
        // state, the podcast archive status side-store, and the
        // translation cache — all runtime state, not settings.
        SettingSpec(key: "articleSort.field", kind: .string),
        SettingSpec(key: "articleSort.direction", kind: .string),
        SettingSpec(key: "translation.targetLanguage", kind: .string),
        SettingSpec(key: "translation.autoTranslate", kind: .bool),
        SettingSpec(key: "discoverSource", kind: .string),
        SettingSpec(key: "discoverCountry", kind: .string),
        SettingSpec(key: "discoverLanguage", kind: .string),
        SettingSpec(key: "individualArticleNotifications", kind: .bool),
        SettingSpec(key: "articleNotificationCap", kind: .int),
        SettingSpec(key: "articleNotificationSummary", kind: .bool),
        SettingSpec(key: "youtubeSync.enabled", kind: .bool),
        SettingSpec(key: "youtubeSync.category", kind: .string),
        SettingSpec(key: "youtubeSync.lastSyncAt", kind: .double),
        SettingSpec(key: "youtubeSync.lastStatus", kind: .string),
    ]

    nonisolated static let settingKinds: [String: SettingKind] = Dictionary(
        uniqueKeysWithValues: settingAllowlist.map { ($0.key, $0.kind) })

    // MARK: Settings side-store

    static func captureSettings(from defaults: UserDefaults) -> [BackupSetting] {
        settingAllowlist.compactMap { spec in
            guard defaults.object(forKey: spec.key) != nil else { return nil }
            switch spec.kind {
            case .bool: return BackupSetting(key: spec.key, value: .bool(defaults.bool(forKey: spec.key)))
            case .int: return BackupSetting(key: spec.key, value: .int(defaults.integer(forKey: spec.key)))
            case .double: return BackupSetting(key: spec.key, value: .double(defaults.double(forKey: spec.key)))
            case .string:
                guard let value = defaults.string(forKey: spec.key) else { return nil }
                return BackupSetting(key: spec.key, value: .string(value))
            case .data:
                guard let value = defaults.data(forKey: spec.key) else { return nil }
                return BackupSetting(key: spec.key, value: .data(value))
            }
        }
    }

    /// Applies allowlisted settings only. Keys the backup does not
    /// carry are left as they are on this device.
    static func applySettings(_ settings: [BackupSetting], to defaults: UserDefaults) {
        for setting in settings {
            guard settingKinds[setting.key]?.rawValue == setting.value.kindName else { continue }
            switch setting.value {
            case .bool(let value): defaults.set(value, forKey: setting.key)
            case .int(let value): defaults.set(value, forKey: setting.key)
            case .double(let value): defaults.set(value, forKey: setting.key)
            case .string(let value): defaults.set(value, forKey: setting.key)
            case .data(let value): defaults.set(value, forKey: setting.key)
            }
        }
    }

    // MARK: Encode and decode

    static func encode(_ backup: LibraryBackup) throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(backup)
    }

    /// Decode plus full validation. Throws before any store is
    /// touched, so a corrupt, truncated, or wrong-version file
    /// changes nothing.
    static func decode(_ data: Data) throws -> LibraryBackup {
        guard data.count <= LibraryBackup.maxBytes else { throw BackupError.tooLarge }
        let backup: LibraryBackup
        do {
            backup = try JSONDecoder().decode(LibraryBackup.self, from: data)
        } catch {
            throw BackupError.damaged("The file could not be read as a BlindRSS library backup. It may be truncated or from another app.")
        }
        try backup.validate()
        return backup
    }

    // MARK: Export

    static func makeBackup(in context: ModelContext, createdAt: Date = Date(),
                           appVersion: String,
                           defaults: UserDefaults = .standard) throws -> LibraryBackup {
        func fetch<T: PersistentModel>(_ type: T.Type) -> [T] {
            (try? context.fetch(FetchDescriptor<T>())) ?? []
        }
        let feeds = fetch(Feed.self).sorted { $0.id < $1.id }.map { feed in
            BackupFeed(id: feed.id, url: feed.url, title: feed.title,
                       titleIsCustom: feed.titleIsCustom, category: feed.category,
                       iconURL: feed.iconURL, language: feed.language,
                       feedDescription: feed.feedDescription,
                       notificationsEnabled: feed.notificationsEnabled,
                       lastError: feed.lastError, lastErrorAt: feed.lastErrorAt,
                       lastSuccessAt: feed.lastSuccessAt,
                       consecutiveFailures: feed.consecutiveFailures)
        }
        let articles = fetch(Article.self).compactMap { article -> BackupArticle? in
            guard let feedID = article.feed?.id else { return nil }
            return BackupArticle(
                id: article.id, feedID: feedID, title: article.title, url: article.url,
                content: article.content, summary: article.summary, date: article.date,
                dateRaw: article.dateRaw, author: article.author,
                isRead: article.isRead, isFavorite: article.isFavorite,
                mediaURL: article.mediaURL, mediaType: article.mediaType,
                chapterURL: article.chapterURL, labels: article.labels,
                movedCategory: article.movedCategory, hiddenFromFeed: article.hiddenFromFeed,
                openedAt: article.openedAt,
                pendingHostedRead: article.pendingHostedRead,
                pendingHostedFavorite: article.pendingHostedFavorite,
                chapters: article.chapters
                    .sorted { ($0.start, $0.id) < ($1.start, $1.id) }
                    .map { BackupChapter(id: $0.id, start: $0.start, title: $0.title, href: $0.href) })
        }.sorted { $0.id < $1.id }
        let backup = LibraryBackup(
            format: LibraryBackup.expectedFormat, version: LibraryBackup.supportedVersion,
            createdAt: createdAt, appVersion: appVersion,
            feeds: feeds, articles: articles,
            categories: fetch(Category.self).sorted { $0.id < $1.id }
                .map { BackupCategory(id: $0.id, title: $0.title, parent: $0.parent) },
            playbackStates: fetch(PlaybackState.self).sorted { $0.id < $1.id }.map {
                BackupPlaybackState(id: $0.id, position: $0.position, duration: $0.duration,
                                    updatedAt: $0.updatedAt, completed: $0.completed, title: $0.title)
            },
            deletedArticles: fetch(DeletedArticle.self).sorted { $0.id < $1.id }.map {
                BackupDeletedArticle(
                    id: $0.id, feedID: $0.feedID, articleID: $0.articleID, url: $0.url,
                    deletedAt: $0.deletedAt, title: $0.title, content: $0.content,
                    summary: $0.summary, dateRaw: $0.dateRaw, author: $0.author,
                    mediaURL: $0.mediaURL, mediaType: $0.mediaType,
                    isRead: $0.isRead, isFavorite: $0.isFavorite, purged: $0.purged)
            },
            smartFolders: fetch(SmartFolder.self).sorted { $0.id < $1.id }.map {
                BackupSmartFolder(id: $0.id, name: $0.name, readState: $0.readState,
                                  titleContains: $0.titleContains,
                                  feedTitleContains: $0.feedTitleContains,
                                  hasMediaOnly: $0.hasMediaOnly, position: $0.position)
            },
            filterRules: fetch(FilterRule.self).sorted { $0.id < $1.id }.map {
                BackupFilterRule(id: $0.id, name: $0.name, field: $0.field, contains: $0.contains,
                                 action: $0.action, doMarkRead: $0.doMarkRead,
                                 doFavorite: $0.doFavorite, doDelete: $0.doDelete,
                                 skipNotification: $0.skipNotification,
                                 moveCategory: $0.moveCategory, labelCategory: $0.labelCategory,
                                 stop: $0.stop, enabled: $0.enabled, position: $0.position)
            },
            savedSearches: fetch(SavedSearch.self).sorted { $0.id < $1.id }.map {
                BackupSavedSearch(id: $0.id, name: $0.name, term: $0.term, position: $0.position)
            },
            settings: captureSettings(from: defaults))
        try backup.validate()
        return backup
    }

    static func makeData(in context: ModelContext, createdAt: Date = Date(),
                         appVersion: String,
                         defaults: UserDefaults = .standard) throws -> Data {
        try encode(makeBackup(in: context, createdAt: createdAt,
                              appVersion: appVersion, defaults: defaults))
    }

    // MARK: Restore

    /// Replaces the whole library with `backup` (already decoded).
    /// Stage one builds every model object detached, overwriting the
    /// ids and timestamps the model initializers mint or stamp, so
    /// identity and playback recency survive the round trip. Stage
    /// two deletes the current rows, inserts the staged ones, and
    /// saves once; any throw rolls the context back to the last
    /// saved library, and allowlisted settings are applied only
    /// after that save succeeds. Downloaded media files are not in
    /// the backup, so restored articles have no local file.
    @discardableResult
    static func restore(_ backup: LibraryBackup, in context: ModelContext,
                        defaults: UserDefaults = .standard) throws -> LibraryBackup {
        try backup.validate()

        // Stage one: build everything, touch nothing.
        var feedsByID: [String: Feed] = [:]
        var newFeeds: [Feed] = []
        for dto in backup.feeds {
            let feed = Feed(id: dto.id, url: dto.url, title: dto.title,
                            titleIsCustom: dto.titleIsCustom, category: dto.category,
                            iconURL: dto.iconURL, language: dto.language)
            feed.feedDescription = dto.feedDescription
            feed.notificationsEnabled = dto.notificationsEnabled
            feed.lastError = dto.lastError
            feed.lastErrorAt = dto.lastErrorAt
            feed.lastSuccessAt = dto.lastSuccessAt
            feed.consecutiveFailures = dto.consecutiveFailures
            feedsByID[dto.id] = feed
            newFeeds.append(feed)
        }
        var newArticles: [Article] = []
        var newChapters: [Chapter] = []
        for dto in backup.articles {
            guard let feed = feedsByID[dto.feedID] else {
                throw BackupError.damaged("An article belongs to a feed that is not in this backup.")
            }
            let article = Article(id: dto.id, title: dto.title, url: dto.url,
                                  content: dto.content, summary: dto.summary,
                                  date: dto.date, dateRaw: dto.dateRaw, author: dto.author,
                                  isRead: dto.isRead, isFavorite: dto.isFavorite,
                                  mediaURL: dto.mediaURL, mediaType: dto.mediaType, feed: feed)
            article.chapterURL = dto.chapterURL
            article.labels = dto.labels
            article.movedCategory = dto.movedCategory
            article.hiddenFromFeed = dto.hiddenFromFeed
            article.localFileName = nil
            article.openedAt = dto.openedAt
            article.pendingHostedRead = dto.pendingHostedRead
            article.pendingHostedFavorite = dto.pendingHostedFavorite
            for chapterDTO in dto.chapters {
                let chapter = Chapter(id: chapterDTO.id, start: chapterDTO.start,
                                      title: chapterDTO.title, href: chapterDTO.href,
                                      article: article)
                article.chapters.append(chapter)
                newChapters.append(chapter)
            }
            feed.articles.append(article)
            newArticles.append(article)
        }
        let newCategories = backup.categories.map { dto -> Category in
            let category = Category(title: dto.title, parent: dto.parent)
            category.id = dto.id
            return category
        }
        let newPlaybackStates = backup.playbackStates.map { dto -> PlaybackState in
            let state = PlaybackState(id: dto.id, position: dto.position,
                                      duration: dto.duration, completed: dto.completed,
                                      title: dto.title)
            state.updatedAt = dto.updatedAt
            return state
        }
        let newDeleted = backup.deletedArticles.map { dto -> DeletedArticle in
            // DeletedArticle can only be built from a live Article, so
            // a detached snapshot carrier supplies the initializer;
            // every stored field is then overwritten from the DTO.
            let carrier = Article(id: dto.articleID, title: dto.title ?? "",
                                  url: dto.url ?? "", content: dto.content ?? "",
                                  summary: dto.summary, dateRaw: dto.dateRaw ?? "",
                                  author: dto.author ?? "",
                                  isRead: dto.isRead ?? false,
                                  isFavorite: dto.isFavorite ?? false,
                                  mediaURL: dto.mediaURL, mediaType: dto.mediaType)
            let row = DeletedArticle(feedID: dto.feedID, article: carrier)
            row.id = dto.id
            row.feedID = dto.feedID
            row.articleID = dto.articleID
            row.url = dto.url
            row.deletedAt = dto.deletedAt
            row.title = dto.title
            row.content = dto.content
            row.summary = dto.summary
            row.dateRaw = dto.dateRaw
            row.author = dto.author
            row.mediaURL = dto.mediaURL
            row.mediaType = dto.mediaType
            row.isRead = dto.isRead
            row.isFavorite = dto.isFavorite
            row.purged = dto.purged
            if dto.purged {
                // A permanent tombstone never carries a snapshot back
                // in, even if the file smuggled one in.
                row.markPermanentlyDeleted()
                row.deletedAt = dto.deletedAt
                row.id = dto.id
            }
            return row
        }
        let newSmartFolders = backup.smartFolders.map { dto -> SmartFolder in
            let folder = SmartFolder(name: dto.name, readState: dto.readState,
                                     titleContains: dto.titleContains,
                                     feedTitleContains: dto.feedTitleContains,
                                     hasMediaOnly: dto.hasMediaOnly, position: dto.position)
            folder.id = dto.id
            return folder
        }
        let newFilterRules = backup.filterRules.map { dto -> FilterRule in
            let rule = FilterRule(name: dto.name, field: dto.field, contains: dto.contains,
                                  action: dto.action, enabled: dto.enabled, position: dto.position)
            rule.id = dto.id
            rule.doMarkRead = dto.doMarkRead
            rule.doFavorite = dto.doFavorite
            rule.doDelete = dto.doDelete
            rule.skipNotification = dto.skipNotification
            rule.moveCategory = dto.moveCategory
            rule.labelCategory = dto.labelCategory
            rule.stop = dto.stop
            return rule
        }
        let newSavedSearches = backup.savedSearches.map { dto -> SavedSearch in
            let search = SavedSearch(name: dto.name, term: dto.term, position: dto.position)
            search.id = dto.id
            return search
        }

        // Stage two: replace in one save; roll back on any failure.
        do {
            func deleteAll<T: PersistentModel>(_ type: T.Type) throws {
                for object in try context.fetch(FetchDescriptor<T>()) {
                    context.delete(object)
                }
            }
            try deleteAll(Chapter.self)
            try deleteAll(Article.self)
            try deleteAll(DeletedArticle.self)
            try deleteAll(PlaybackState.self)
            try deleteAll(Category.self)
            try deleteAll(Feed.self)
            try deleteAll(SmartFolder.self)
            try deleteAll(FilterRule.self)
            try deleteAll(SavedSearch.self)
            for feed in newFeeds { context.insert(feed) }
            for article in newArticles { context.insert(article) }
            for chapter in newChapters { context.insert(chapter) }
            for category in newCategories { context.insert(category) }
            for state in newPlaybackStates { context.insert(state) }
            for row in newDeleted { context.insert(row) }
            for folder in newSmartFolders { context.insert(folder) }
            for rule in newFilterRules { context.insert(rule) }
            for search in newSavedSearches { context.insert(search) }
            try context.save()
        } catch let error as BackupError {
            context.rollback()
            throw error
        } catch {
            context.rollback()
            throw BackupError.damaged("The restored library could not be saved (\(error.localizedDescription)). Your current library was kept.")
        }

        applySettings(backup.settings, to: defaults)
        return backup
    }
}
