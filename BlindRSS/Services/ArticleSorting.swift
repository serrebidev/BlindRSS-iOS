// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// Fields an article list can be sorted by (issue #14, mirroring the
/// desktop View > Sort By menu in gui/mainframe.py). Only fields that
/// really exist on `Article` are offered: date, title, feed title,
/// author, and read status. There is no per-article duration field on
/// iOS (playback duration lives in PlaybackState), and desktop's
/// description field would need an HTML strip of every article on
/// every comparison, so neither is offered.
enum ArticleSortField: String, CaseIterable, Identifiable, Codable {
    case date
    case title
    case feed
    case author
    case status

    var id: String { rawValue }

    /// Spoken menu label.
    var title: String {
        switch self {
        case .date: return "Date"
        case .title: return "Title"
        case .feed: return "Feed"
        case .author: return "Author"
        case .status: return "Read Status"
        }
    }
}

/// Sort direction. The default is descending, which for dates is the
/// newest-first order every list already used before this preference
/// existed, so nothing changes until the user picks something else.
enum ArticleSortDirection: String, CaseIterable, Identifiable, Codable {
    case ascending
    case descending

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ascending: return "Ascending"
        case .descending: return "Descending"
        }
    }
}

/// The persisted article sort choice (issue #14): one preference,
/// stored in UserDefaults, applied by the one shared sorting function
/// in every article list (regular feeds, library views, saved
/// searches, categories, and smart folders all render through
/// ArticleListView; the podcast archive list uses it too).
struct ArticleSortPreference: Equatable, Codable {
    var field: ArticleSortField
    var direction: ArticleSortDirection

    /// The pre-#14 behaviour: newest first.
    static let defaultPreference = ArticleSortPreference(field: .date, direction: .descending)

    static let fieldStorageKey = "articleSort.field"
    static let directionStorageKey = "articleSort.direction"

    init(field: ArticleSortField, direction: ArticleSortDirection) {
        self.field = field
        self.direction = direction
    }

    /// Decodes stored raw values, falling back to the default field
    /// or direction for anything unrecognised, so a stale or edited
    /// value can never break sorting.
    init(storedField: String?, storedDirection: String?) {
        field = storedField.flatMap(ArticleSortField.init(rawValue:)) ?? .date
        direction = storedDirection.flatMap(ArticleSortDirection.init(rawValue:)) ?? .descending
    }

    static func load(from defaults: UserDefaults = .standard) -> ArticleSortPreference {
        ArticleSortPreference(storedField: defaults.string(forKey: fieldStorageKey),
                              storedDirection: defaults.string(forKey: directionStorageKey))
    }

    func save(to defaults: UserDefaults = .standard) {
        defaults.set(field.rawValue, forKey: Self.fieldStorageKey)
        defaults.set(direction.rawValue, forKey: Self.directionStorageKey)
    }

    /// JSON form, for callers that store one value instead of two
    /// keys. `decode(_:)` is the inverse and falls back to the
    /// default on any undecodable input.
    func encoded() -> Data? {
        try? JSONEncoder().encode(self)
    }

    static func decode(_ data: Data?) -> ArticleSortPreference {
        guard let data,
              let decoded = try? JSONDecoder().decode(ArticleSortPreference.self, from: data) else {
            return .defaultPreference
        }
        return decoded
    }

    /// One spoken sentence naming the current order, for menu values,
    /// hints, and the announcement when the user changes it.
    var spokenLabel: String {
        "Sorted by \(field.title.lowercased()), \(direction.title.lowercased())."
    }
}

/// The values sorting reads from one article, lifted out of the model
/// so the comparison itself is pure and unit-testable without a
/// SwiftData context.
struct ArticleSortValues: Equatable {
    var id: String
    var title: String
    var feedTitle: String
    var author: String
    var isRead: Bool
    var date: Date?
}

extension Article {
    var sortValues: ArticleSortValues {
        ArticleSortValues(id: id, title: title, feedTitle: feed?.title ?? "",
                          author: author, isRead: isRead, date: date)
    }
}

enum ArticleSorting {
    /// Total order for article lists. The chosen field decides first,
    /// in the chosen direction; ties then break by date newest first,
    /// then title A to Z, then article id A to Z (desktop pre-sorts by
    /// recency and sorts stably, so equal primary values keep the
    /// newest-first order; the id makes the order fully deterministic
    /// even for equal dates and titles). Returns -1 when `lhs` belongs
    /// before `rhs`, 1 when it belongs after, 0 only for the same id.
    static func compare(_ lhs: ArticleSortValues, _ rhs: ArticleSortValues,
                        preference: ArticleSortPreference) -> Int {
        let primary: Int
        switch preference.field {
        case .date:
            primary = compareDates(lhs.date, rhs.date)
        case .title:
            primary = compareResult(lhs.title.localizedStandardCompare(rhs.title))
        case .feed:
            primary = compareResult(lhs.feedTitle.localizedStandardCompare(rhs.feedTitle))
        case .author:
            primary = compareResult(lhs.author.localizedStandardCompare(rhs.author))
        case .status:
            // Ascending reads unread first, as the desktop orders its
            // "unread"/"read" status strings.
            primary = compareInts(lhs.isRead ? 1 : 0, rhs.isRead ? 1 : 0)
        }
        if primary != 0 {
            return preference.direction == .ascending ? primary : -primary
        }
        let byDate = compareDates(rhs.date, lhs.date)
        if byDate != 0 { return byDate }
        let byTitle = compareResult(lhs.title.localizedStandardCompare(rhs.title))
        if byTitle != 0 { return byTitle }
        return compareIntsOrder(lhs.id, rhs.id)
    }

    /// The one sorting function every article list uses.
    static func sorted(_ articles: [Article], preference: ArticleSortPreference) -> [Article] {
        // Every field read goes through SwiftData, so the sort reads
        // as little as it can (issue #25): the old pass lifted all six
        // sort fields out of every article up front, and on a large
        // backlog (a Miniflux library with thousands unread) that was
        // tens of thousands of property reads on the main thread every
        // render, most of them for tie-break fields the comparison
        // never reached — a date sort with unique dates never looks at
        // a title. Now each article's primary field is read once, and
        // only a run of articles tied on that field — neighbours after
        // the primary sort — has its full values read and is ordered by
        // the shared comparator, which reduces to the tie-breaks there.
        // The comparator is a total order, so the result is identical.
        let keyed = articles.map { (article: $0, primary: primaryValue(of: $0, for: preference.field)) }
        let ordered = keyed.sorted {
            let primary = comparePrimary($0.primary, $1.primary)
            return (preference.direction == .ascending ? primary : -primary) < 0
        }
        var result: [Article] = []
        result.reserveCapacity(articles.count)
        var runStart = 0
        while runStart < ordered.count {
            var runEnd = runStart + 1
            while runEnd < ordered.count,
                  comparePrimary(ordered[runEnd].primary, ordered[runStart].primary) == 0 {
                runEnd += 1
            }
            if runEnd - runStart == 1 {
                result.append(ordered[runStart].article)
            } else {
                result.append(contentsOf: ordered[runStart..<runEnd].map(\.article)
                    .map { (article: $0, values: $0.sortValues) }
                    .sorted { compare($0.values, $1.values, preference: preference) < 0 }
                    .map(\.article))
            }
            runStart = runEnd
        }
        return result
    }

    /// The one field the primary comparison reads, lifted out of the
    /// model on its own so the rest of the article's fields stay
    /// unread until a tie actually needs them (issue #25).
    private enum PrimarySortValue {
        case date(Date?)
        case text(String)
        case read(Bool)
    }

    private static func primaryValue(of article: Article,
                                     for field: ArticleSortField) -> PrimarySortValue {
        switch field {
        case .date: return .date(article.date)
        case .title: return .text(article.title)
        case .feed: return .text(article.feed?.title ?? "")
        case .author: return .text(article.author)
        case .status: return .read(article.isRead)
        }
    }

    /// The primary half of `compare`, on lifted primary values. The
    /// two case families never mix within one sort: every value comes
    /// from the same field.
    private static func comparePrimary(_ lhs: PrimarySortValue, _ rhs: PrimarySortValue) -> Int {
        switch (lhs, rhs) {
        case let (.date(left), .date(right)):
            return compareDates(left, right)
        case let (.text(left), .text(right)):
            return compareResult(left.localizedStandardCompare(right))
        case let (.read(left), .read(right)):
            return compareInts(left ? 1 : 0, right ? 1 : 0)
        default:
            return 0
        }
    }

    static func sorted(_ values: [ArticleSortValues], preference: ArticleSortPreference) -> [ArticleSortValues] {
        values.sorted { compare($0, $1, preference: preference) < 0 }
    }

    private static func compareResult(_ result: ComparisonResult) -> Int {
        switch result {
        case .orderedAscending: return -1
        case .orderedDescending: return 1
        case .orderedSame: return 0
        }
    }

    private static func compareDates(_ lhs: Date?, _ rhs: Date?) -> Int {
        let left = lhs ?? .distantPast
        let right = rhs ?? .distantPast
        if left < right { return -1 }
        if left > right { return 1 }
        return 0
    }

    private static func compareInts(_ lhs: Int, _ rhs: Int) -> Int {
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return 0
    }

    private static func compareIntsOrder(_ lhs: String, _ rhs: String) -> Int {
        if lhs < rhs { return -1 }
        if lhs > rhs { return 1 }
        return 0
    }
}

/// Duplicate-title collapse (desktop Python PR #159 parity): an
/// opt-in, display-time filter that collapses rows sharing a
/// normalized title down to the newest copy. Feeds republish, two
/// subscriptions carry the same story, and some providers return
/// one entry under several ids, so the same headline can fill
/// consecutive rows. Each title group keeps exactly one row: the
/// newest by date, tie-broken by id so the surviving row is the
/// same on every render. Keeping the newest rather than the first
/// unread copy is deliberate: a group whose kept row changed as
/// soon as the user read it would make the article pop back up
/// later (the reappearing-article behavior desktop issues #35 and
/// #106 fixed). Nothing is deleted; turn the setting off and every
/// copy is listed again.
enum ArticleTitleCollapse {
    /// UserDefaults key for the opt-in setting (default off), the
    /// desktop config key of the same name.
    static let storageKey = "collapseDuplicateTitles"

    /// Normalized title used to group duplicates: case and
    /// surrounding/repeated whitespace are normalized away,
    /// because feeds carrying the same story differ in both. A
    /// title with no usable text keys to "", and "" never groups —
    /// collapsing every untitled entry into one row would hide
    /// them all. (Python casefolds; Swift lowercases. The two
    /// differ only for a handful of characters such as ß.)
    static func titleKey(_ title: String) -> String {
        title.split(whereSeparator: { $0.isWhitespace })
            .joined(separator: " ")
            .lowercased()
    }

    static func collapsed(_ values: [ArticleSortValues]) -> [ArticleSortValues] {
        let keep = survivingIndices(values)
        return values.enumerated().filter { keep.contains($0.offset) }.map(\.element)
    }

    static func collapsed(_ articles: [Article]) -> [Article] {
        let keep = survivingIndices(articles.map(\.sortValues))
        return articles.enumerated().filter { keep.contains($0.offset) }.map(\.element)
    }

    /// Indices that survive: every untitled row, plus the newest
    /// row of each title group. Survivors keep their input order.
    private static func survivingIndices(_ values: [ArticleSortValues]) -> Set<Int> {
        var winners: [String: Int] = [:]
        var keep: Set<Int> = []
        for (index, value) in values.enumerated() {
            let key = titleKey(value.title)
            if key.isEmpty {
                keep.insert(index)
                continue
            }
            guard let current = winners[key] else {
                winners[key] = index
                continue
            }
            let winner = values[current]
            let newDate = value.date ?? .distantPast
            let winnerDate = winner.date ?? .distantPast
            if newDate > winnerDate || (newDate == winnerDate && value.id > winner.id) {
                winners[key] = index
            }
        }
        return keep.union(winners.values)
    }
}
