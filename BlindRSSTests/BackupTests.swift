// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation
import SwiftData
import XCTest

/// Whole-library backup (#18): in-memory round trip, validation
/// before replacement, and secrets staying out of the file.
@MainActor
final class BackupTests: XCTestCase {
    private var container: ModelContainer!
    private var context: ModelContext!
    private var defaults: UserDefaults!
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    override func setUpWithError() throws {
        container = try ModelContainer(
            for: Feed.self, Article.self, Category.self, Chapter.self,
            PlaybackState.self, DeletedArticle.self, SmartFolder.self,
            FilterRule.self, SavedSearch.self,
            configurations: ModelConfiguration(isStoredInMemoryOnly: true))
        context = container.mainContext
        defaults = UserDefaults(suiteName: "BackupTests-\(UUID().uuidString)")!
    }

    override func tearDownWithError() throws {
        container = nil
        context = nil
        defaults = nil
    }

    /// Seeds one of everything the backup must carry, with ids and
    /// timestamps the initializers would otherwise mint or stamp.
    private func seed() throws {
        let feed = Feed(id: "https://a.example/feed", url: "https://a.example/feed",
                        title: "Tech Daily", titleIsCustom: true,
                        category: "Tech / News", iconURL: "https://a.example/icon.png",
                        language: "en")
        feed.feedDescription = "Tech described."
        feed.notificationsEnabled = false
        feed.lastError = "boom"
        feed.lastErrorAt = fixedDate
        feed.lastSuccessAt = fixedDate.addingTimeInterval(60)
        feed.consecutiveFailures = 2
        context.insert(feed)

        let article = Article(id: "https://a.example/feed:one", title: "First",
                              url: "https://a.example/one", content: "Body one",
                              summary: "Sum one", date: fixedDate, dateRaw: "raw one",
                              author: "Ada", isRead: true, isFavorite: true,
                              mediaURL: "https://a.example/one.mp3", mediaType: "audio/mpeg",
                              feed: feed)
        article.chapterURL = "https://a.example/chapters.json"
        article.labels = ["Science"]
        article.movedCategory = "Moved"
        article.hiddenFromFeed = true
        article.localFileName = "episode.mp3"
        article.openedAt = fixedDate.addingTimeInterval(120)
        article.pendingHostedRead = true
        article.pendingHostedFavorite = true
        context.insert(article)
        let chapter = Chapter(id: "https://a.example/feed:one-ch-0", start: 12.5,
                              title: "Intro", href: "https://a.example/v#t=12",
                              article: article)
        article.chapters.append(chapter)
        context.insert(chapter)

        let ghost = Article(id: "https://a.example/feed:gone", title: "Deleted One",
                            url: "https://a.example/gone", content: "Gone body",
                            author: "Bo", isFavorite: true, feed: feed)
        let softRow = DeletedArticle(feedID: feed.id, article: ghost)
        softRow.deletedAt = fixedDate
        context.insert(softRow)

        let purgedGhost = Article(id: "https://a.example/feed:purged",
                                  title: "Purged One", url: "https://a.example/purged",
                                  content: "Purged body", feed: feed)
        let purgedRow = DeletedArticle(feedID: feed.id, article: purgedGhost)
        context.insert(purgedRow)
        purgedRow.markPermanentlyDeleted()
        purgedRow.deletedAt = fixedDate.addingTimeInterval(30)

        let category = Category(title: "Tech / News", parent: "Tech")
        context.insert(category)

        let playback = PlaybackState(id: article.id, position: 123, duration: 456,
                                     completed: false, title: "First")
        playback.updatedAt = fixedDate
        context.insert(playback)

        let folder = SmartFolder(name: "Unread Tech", readState: "all",
                                 titleContains: "Fir", feedTitleContains: "Daily",
                                 hasMediaOnly: true, position: 3)
        folder.id = "folder-fixed-id"
        context.insert(folder)

        let rule = FilterRule(name: "Drop ads", field: "title", contains: "Ad:",
                              action: "delete", enabled: false, position: 1)
        rule.id = "rule-fixed-id"
        rule.doDelete = true
        rule.skipNotification = true
        rule.moveCategory = "Junk"
        rule.labelCategory = "Seen"
        rule.stop = true
        context.insert(rule)

        let search = SavedSearch(name: "Ada pieces", term: "Ada", position: 2)
        search.id = "search-fixed-id"
        context.insert(search)

        defaults.set(600.0, forKey: "refreshInterval")
        defaults.set(30, forKey: "retentionDays")
        defaults.set("category", forKey: "deleteBehavior")
        defaults.set(true, forKey: "reader.bullets")
        defaults.set("read,favorite", forKey: "articleActionOrder")
        defaults.set(Data([1, 2, 3]), forKey: "equalizer")
        // Secrets and device state that must never enter a backup.
        defaults.set("SECRET-HOSTED-TOKEN", forKey: "hosted.token")
        defaults.set("SECRET-KIND", forKey: "hosted.kind")
        defaults.set("SECRET-YT-SECRET", forKey: "youtube.clientSecret")
        defaults.set("SECRET-DEVICE", forKey: "youtube.deviceID")
        defaults.set(["feed:one"], forKey: "playQueue.ids")

        try context.save()
    }

    private func exportedData() throws -> Data {
        try LibraryBackupService.makeData(in: context, createdAt: fixedDate,
                                          appVersion: "9.9-test", defaults: defaults)
    }

    private func decodedBackup() throws -> LibraryBackup {
        try LibraryBackupService.decode(exportedData())
    }

    private func fetchOne<T: PersistentModel>(_ type: T.Type, id: String,
                                              keyPath: KeyPath<T, String>) throws -> T {
        let all = try context.fetch(FetchDescriptor<T>())
        return try XCTUnwrap(all.first { $0[keyPath: keyPath] == id })
    }

    func testRoundTripPreservesLibraryAndSettings() throws {
        try seed()
        let data = try exportedData()
        let backup = try LibraryBackupService.decode(data)
        XCTAssertEqual(backup.format, LibraryBackup.expectedFormat)
        XCTAssertEqual(backup.version, 1)
        XCTAssertEqual(backup.createdAt, fixedDate)
        XCTAssertEqual(backup.appVersion, "9.9-test")
        XCTAssertEqual(backup.chapterCount, 1)
        XCTAssertEqual(backup.tombstoneCount, 1)

        // Restore over a library that already has unrelated junk.
        let junk = Feed(id: "https://junk.example/feed", url: "https://junk.example/feed",
                        title: "Junk", category: "Junk")
        context.insert(junk)
        try context.save()

        let targetDefaults = UserDefaults(suiteName: "BackupTarget-\(UUID().uuidString)")!
        targetDefaults.set(1.0, forKey: "refreshInterval")
        targetDefaults.set("KEEP-ME", forKey: "hosted.token")
        _ = try LibraryBackupService.restore(backup, in: context, defaults: targetDefaults)

        // The junk feed is gone; the seeded library is back verbatim.
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
        let feed: Feed = try fetchOne(Feed.self, id: "https://a.example/feed", keyPath: \.id)
        XCTAssertEqual(feed.title, "Tech Daily")
        XCTAssertTrue(feed.titleIsCustom)
        XCTAssertEqual(feed.category, "Tech / News")
        XCTAssertEqual(feed.iconURL, "https://a.example/icon.png")
        XCTAssertEqual(feed.language, "en")
        XCTAssertEqual(feed.feedDescription, "Tech described.")
        XCTAssertFalse(feed.notificationsEnabled)
        XCTAssertEqual(feed.lastError, "boom")
        XCTAssertEqual(feed.lastErrorAt, fixedDate)
        XCTAssertEqual(feed.lastSuccessAt, fixedDate.addingTimeInterval(60))
        XCTAssertEqual(feed.consecutiveFailures, 2)

        let article: Article = try fetchOne(Article.self, id: "https://a.example/feed:one", keyPath: \.id)
        XCTAssertTrue(article.isRead)
        XCTAssertTrue(article.isFavorite)
        XCTAssertEqual(article.content, "Body one")
        XCTAssertEqual(article.summary, "Sum one")
        XCTAssertEqual(article.date, fixedDate)
        XCTAssertEqual(article.author, "Ada")
        XCTAssertEqual(article.chapterURL, "https://a.example/chapters.json")
        XCTAssertEqual(article.labels, ["Science"])
        XCTAssertEqual(article.movedCategory, "Moved")
        XCTAssertTrue(article.hiddenFromFeed)
        XCTAssertNil(article.localFileName, "downloaded files are not in the backup")
        XCTAssertEqual(article.openedAt, fixedDate.addingTimeInterval(120))
        XCTAssertEqual(article.pendingHostedRead, true)
        XCTAssertEqual(article.pendingHostedFavorite, true)
        XCTAssertEqual(article.feed?.id, feed.id)
        XCTAssertEqual(article.chapters.map(\.title), ["Intro"])
        XCTAssertEqual(article.chapters.first?.start, 12.5)
        XCTAssertEqual(article.chapters.first?.href, "https://a.example/v#t=12")

        let category: Category = try fetchOne(Category.self, id: "Tech / News", keyPath: \.id)
        XCTAssertEqual(category.title, "Tech / News")
        XCTAssertEqual(category.parent, "Tech")

        let playback: PlaybackState = try fetchOne(PlaybackState.self,
                                                   id: "https://a.example/feed:one", keyPath: \.id)
        XCTAssertEqual(playback.position, 123)
        XCTAssertEqual(playback.duration, 456)
        XCTAssertEqual(playback.updatedAt, fixedDate, "playback recency is not restamped")

        let soft: DeletedArticle = try fetchOne(DeletedArticle.self,
                                                id: "https://a.example/feed:https://a.example/feed:gone",
                                                keyPath: \.id)
        XCTAssertFalse(soft.purged)
        XCTAssertEqual(soft.title, "Deleted One")
        XCTAssertEqual(soft.content, "Gone body")
        XCTAssertEqual(soft.deletedAt, fixedDate)

        let purged: DeletedArticle = try fetchOne(DeletedArticle.self,
                                                  id: "https://a.example/feed:https://a.example/feed:purged",
                                                  keyPath: \.id)
        XCTAssertTrue(purged.purged)
        XCTAssertNil(purged.title)
        XCTAssertNil(purged.content)
        XCTAssertEqual(purged.deletedAt, fixedDate.addingTimeInterval(30))

        // Restored tombstones suppress refresh again (#9 API).
        let index = DeletionTombstoneIndex(rows: [soft, purged])
        XCTAssertTrue(index.suppressesID(articleID: purged.articleID))
        XCTAssertTrue(index.suppressesID(articleID: soft.articleID))

        let folder: SmartFolder = try fetchOne(SmartFolder.self, id: "folder-fixed-id", keyPath: \.id)
        XCTAssertEqual(folder.name, "Unread Tech")
        XCTAssertEqual(folder.readState, "all")
        XCTAssertEqual(folder.titleContains, "Fir")
        XCTAssertEqual(folder.feedTitleContains, "Daily")
        XCTAssertTrue(folder.hasMediaOnly)
        XCTAssertEqual(folder.position, 3)
        XCTAssertTrue(folder.matches(article))

        let rule: FilterRule = try fetchOne(FilterRule.self, id: "rule-fixed-id", keyPath: \.id)
        XCTAssertEqual(rule.name, "Drop ads")
        XCTAssertEqual(rule.field, "title")
        XCTAssertEqual(rule.contains, "Ad:")
        XCTAssertFalse(rule.enabled)
        XCTAssertTrue(rule.stop)
        XCTAssertTrue(rule.skipNotification)
        XCTAssertEqual(rule.moveCategory, "Junk")
        XCTAssertEqual(rule.labelCategory, "Seen")
        XCTAssertEqual(rule.effectiveActions.delete, true)

        let search: SavedSearch = try fetchOne(SavedSearch.self, id: "search-fixed-id", keyPath: \.id)
        XCTAssertEqual(search.name, "Ada pieces")
        XCTAssertEqual(search.term, "Ada")
        XCTAssertEqual(search.position, 2)

        // Allowlisted settings landed; non-allowlisted keys untouched.
        XCTAssertEqual(targetDefaults.double(forKey: "refreshInterval"), 600)
        XCTAssertEqual(targetDefaults.integer(forKey: "retentionDays"), 30)
        XCTAssertEqual(targetDefaults.string(forKey: "deleteBehavior"), "category")
        XCTAssertTrue(targetDefaults.bool(forKey: "reader.bullets"))
        XCTAssertEqual(targetDefaults.string(forKey: "articleActionOrder"), "read,favorite")
        XCTAssertEqual(targetDefaults.data(forKey: "equalizer"), Data([1, 2, 3]))
        XCTAssertEqual(targetDefaults.string(forKey: "hosted.token"), "KEEP-ME")
    }

    func testSecretsAbsentFromEncodedBackup() throws {
        try seed()
        let text = String(decoding: try exportedData(), as: UTF8.self)
        for secret in ["SECRET-HOSTED-TOKEN", "SECRET-KIND", "SECRET-YT-SECRET",
                       "SECRET-DEVICE", "hosted.token", "youtube.clientSecret",
                       "youtube.deviceID", "playQueue.ids", "episode.mp3"] {
            XCTAssertFalse(text.contains(secret), "backup must not contain \(secret)")
        }
    }

    func testTruncatedAndGarbageDataRejected() throws {
        try seed()
        let data = try exportedData()
        let truncated = data.prefix(data.count / 2)
        XCTAssertThrowsError(try LibraryBackupService.decode(Data(truncated))) { error in
            XCTAssertEqual(error as? BackupError,
                           BackupError.damaged("The file could not be read as a BlindRSS library backup. It may be truncated or from another app."))
        }
        XCTAssertThrowsError(try LibraryBackupService.decode(Data("not json at all".utf8)))
        XCTAssertThrowsError(try LibraryBackupService.decode(Data()))
        // Validation happens before restore, so the library is intact.
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Article>()), 1)
    }

    func testWrongVersionAndWrongFormatRejected() throws {
        try seed()
        var wrongVersion = try decodedBackup()
        wrongVersion.version = 99
        XCTAssertThrowsError(try LibraryBackupService.decode(LibraryBackupService.encode(wrongVersion))) { error in
            XCTAssertEqual(error as? BackupError, BackupError.unsupportedVersion(99))
        }
        var wrongFormat = try decodedBackup()
        wrongFormat.format = "some-other-app-backup"
        XCTAssertThrowsError(try LibraryBackupService.decode(LibraryBackupService.encode(wrongFormat))) { error in
            XCTAssertEqual(error as? BackupError, BackupError.notABackup)
        }
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 1)
    }

    func testDuplicateIdsOrphanArticleAndBadSettingsRejected() throws {
        try seed()
        var duplicate = try decodedBackup()
        duplicate.feeds.append(duplicate.feeds[0])
        XCTAssertThrowsError(try duplicate.validate())

        var orphan = try decodedBackup()
        orphan.articles[0].feedID = "https://missing.example/feed"
        XCTAssertThrowsError(try orphan.validate())

        var orphanTombstone = try decodedBackup()
        orphanTombstone.deletedArticles[0].feedID = "https://missing.example/feed"
        XCTAssertThrowsError(try orphanTombstone.validate())

        var secretSetting = try decodedBackup()
        secretSetting.settings.append(BackupSetting(key: "hosted.token", value: .string("x")))
        XCTAssertThrowsError(try secretSetting.validate())

        var wrongKind = try decodedBackup()
        wrongKind.settings.append(BackupSetting(key: "refreshInterval", value: .string("soon")))
        XCTAssertThrowsError(try wrongKind.validate())

        var badChapter = try decodedBackup()
        badChapter.articles[0].chapters[0].start = -1
        XCTAssertThrowsError(try badChapter.validate())
    }

    func testInvalidRestoreLeavesLibraryUsableAndUnchanged() throws {
        try seed()
        var invalid = try decodedBackup()
        invalid.articles[0].feedID = "https://missing.example/feed"
        XCTAssertThrowsError(try LibraryBackupService.restore(invalid, in: context, defaults: defaults))
        let feed: Feed = try fetchOne(Feed.self, id: "https://a.example/feed", keyPath: \.id)
        XCTAssertEqual(feed.title, "Tech Daily")
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Article>()), 1)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DeletedArticle>()), 2)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<FilterRule>()), 1)
    }

    func testPurgedTombstoneSnapshotIsStrippedOnRestore() throws {
        try seed()
        var tampered = try decodedBackup()
        let index = tampered.deletedArticles.firstIndex { $0.purged }!
        tampered.deletedArticles[index].title = "Smuggled title"
        tampered.deletedArticles[index].content = "Smuggled body"
        _ = try LibraryBackupService.restore(tampered, in: context, defaults: defaults)
        let purged: DeletedArticle = try fetchOne(DeletedArticle.self,
                                                  id: "https://a.example/feed:https://a.example/feed:purged",
                                                  keyPath: \.id)
        XCTAssertTrue(purged.purged)
        XCTAssertNil(purged.title)
        XCTAssertNil(purged.content)
    }

    func testEmptyLibraryRoundTrips() throws {
        let data = try exportedData()
        let backup = try LibraryBackupService.decode(data)
        XCTAssertTrue(backup.feeds.isEmpty)
        XCTAssertTrue(backup.articles.isEmpty)
        // Restoring an empty backup over a seeded library empties it;
        // the confirmation dialog shows the zero counts first.
        try seed()
        _ = try LibraryBackupService.restore(backup, in: context, defaults: defaults)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Feed>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<Article>()), 0)
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<DeletedArticle>()), 0)
    }
}
