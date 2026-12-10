// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// Feed-discovery sources and locale handling (#19), porting the desktop
/// Find a Podcast or RSS Feed source box (gui/dialogs.py _SOURCE_CHOICES).
/// Only directories this app already queries are listed: Apple Podcasts,
/// gPodder, fyyd, Podverse, NewsBlur, Feedly, Reddit, Lemmy, Mastodon,
/// Bluesky, PieFed, Groups.io, Feedspot, the constructed Google News and
/// Bing News query feeds, YouTube video search, feedsearch.dev, and the
/// built-in website scan. Desktop-only sources with no iOS provider
/// (PodcastIndex, SoundCloud, Mixcloud, NewsAPI) are not offered, and the
/// Awesome RSS catalogue stays a browse-only link because it is indexed
/// by country and topic, not searchable by term without fetching every
/// OPML file.
///
/// Locale reaches only providers with a real geographical parameter:
/// Apple Podcasts takes `country` (and `lang`), and Google News takes
/// `hl`/`gl`/`ceid` (desktop core/discovery.py google_news_url). Every
/// other provider is queried exactly as before.
enum DiscoverSource: String, CaseIterable, Identifiable, Sendable {
    case all = "__all__"
    case allPodcasts = "__all_podcast__"
    case allRSS = "__all_rss__"
    case applePodcasts = "apple"
    case gpodder
    case fyyd
    case podverse
    case feedly
    case newsblur
    case googleNews = "googlenews"
    case bingNews = "bingnews"
    case youtube
    case reddit
    case lemmy
    case mastodon
    case bluesky
    case piefed
    case groupsIO = "groupsio"
    case feedspot
    case feedsearch
    case websiteScan = "blindrss"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .all: return "All sources"
        case .allPodcasts: return "All podcast sources"
        case .allRSS: return "All RSS feed sources"
        case .applePodcasts: return "Apple Podcasts"
        case .gpodder: return "gPodder"
        case .fyyd: return "fyyd"
        case .podverse: return "Podverse"
        case .feedly: return "Feedly"
        case .newsblur: return "NewsBlur"
        case .googleNews: return "Google News"
        case .bingNews: return "Bing News"
        case .youtube: return "YouTube"
        case .reddit: return "Reddit"
        case .lemmy: return "Lemmy"
        case .mastodon: return "Mastodon"
        case .bluesky: return "Bluesky"
        case .piefed: return "PieFed"
        case .groupsIO: return "Groups.io"
        case .feedspot: return "Feedspot"
        case .feedsearch: return "Feedsearch"
        case .websiteScan: return "Website scan"
        }
    }

    /// Podcast directories (desktop _PODCAST_SOURCE_KEYS, minus the
    /// SoundCloud and Mixcloud providers iOS does not have).
    static let podcastSources: [DiscoverSource] = [.applePodcasts, .gpodder, .fyyd, .podverse]

    /// RSS feed directories searched by name (desktop _RSS_SOURCE_KEYS,
    /// minus providers iOS does not have). Feedly stays in the combined
    /// groups as it was before #19; on the desktop it is explicit-only.
    static let rssSources: [DiscoverSource] = [
        .newsblur, .feedly, .googleNews, .bingNews, .youtube, .reddit,
        .lemmy, .mastodon, .bluesky, .piefed, .groupsIO, .feedspot,
    ]

    /// Address-based providers, used when the query is a URL.
    static let addressSources: [DiscoverSource] = [.feedsearch, .websiteScan]

    /// Sources a by-name search runs for this selection.
    func nameSources() -> [DiscoverSource] {
        switch self {
        case .all: return Self.podcastSources + Self.rssSources
        case .allPodcasts: return Self.podcastSources
        case .allRSS: return Self.rssSources
        case .feedsearch, .websiteScan: return []
        default: return [self]
        }
    }

    /// Sources a pasted-URL search runs for this selection. A podcast or
    /// RSS group (or All sources) means both address-based providers, the
    /// behaviour before #19; a single other source has no URL mode, so it
    /// falls back to both rather than searching nothing.
    func urlSources() -> [DiscoverSource] {
        switch self {
        case .feedsearch, .websiteScan: return [self]
        default: return Self.addressSources
        }
    }

    /// Whether the chosen locale changes this source's query. Only Apple
    /// Podcasts (`country`/`lang`) and Google News (`hl`/`gl`/`ceid`)
    /// take a real geographical parameter.
    var supportsLocale: Bool {
        switch self {
        case .applePodcasts, .googleNews: return true
        default: return false
        }
    }

    var selectionSupportsLocale: Bool {
        nameSources().contains(where: \.supportsLocale)
    }
}

/// A discovery country and language (desktop discovery_country and
/// discovery_language in core/config.py). Values are normalized to a
/// two-letter upper-case country and a lower-case primary language
/// subtag; anything unusable falls back to the device locale, which is
/// what the app used before #19.
struct DiscoverLocale: Equatable, Sendable {
    var country: String
    var language: String

    /// The device locale as a discovery locale.
    static var device: DiscoverLocale {
        let locale = Locale.current
        return DiscoverLocale(
            country: locale.region?.identifier ?? "US",
            language: locale.language.languageCode?.identifier ?? "en")
    }

    /// Two upper-case letters, or nil when the stored value is unusable.
    static func normalizedCountry(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard value.count == 2, value.allSatisfy({ $0.isLetter && $0.isASCII }) else { return nil }
        return value
    }

    /// Lower-case primary language subtag ("en", "pt" from "pt-BR"), or
    /// nil when unusable.
    static func normalizedLanguage(_ raw: String) -> String? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let primary = value.split(separator: "-").first.map(String.init) ?? ""
        guard (2...3).contains(primary.count),
              primary.allSatisfy({ $0.isLetter && $0.isASCII }) else { return nil }
        return primary
    }

    /// The stored picker choices resolved against the device locale.
    /// An empty stored value means "device default".
    static func resolve(storedCountry: String, storedLanguage: String,
                        device: DiscoverLocale = .device) -> DiscoverLocale {
        DiscoverLocale(
            country: normalizedCountry(storedCountry) ?? device.country,
            language: normalizedLanguage(storedLanguage) ?? device.language)
    }

    /// Picker choices: common countries. The device country is always
    /// resolvable even when it is not listed here.
    static let countryChoices: [(code: String, name: String)] = [
        ("US", "United States"), ("CA", "Canada"), ("GB", "United Kingdom"),
        ("AU", "Australia"), ("NZ", "New Zealand"), ("IE", "Ireland"),
        ("DE", "Germany"), ("FR", "France"), ("ES", "Spain"),
        ("IT", "Italy"), ("NL", "Netherlands"), ("SE", "Sweden"),
        ("NO", "Norway"), ("DK", "Denmark"), ("FI", "Finland"),
        ("PL", "Poland"), ("JP", "Japan"), ("KR", "South Korea"),
        ("IN", "India"), ("BR", "Brazil"), ("MX", "Mexico"),
        ("ZA", "South Africa"), ("NG", "Nigeria"), ("EG", "Egypt"),
    ]

    /// Picker choices: common languages, by primary subtag.
    static let languageChoices: [(code: String, name: String)] = [
        ("en", "English"), ("fr", "French"), ("de", "German"),
        ("es", "Spanish"), ("pt", "Portuguese"), ("it", "Italian"),
        ("nl", "Dutch"), ("sv", "Swedish"), ("no", "Norwegian"),
        ("da", "Danish"), ("fi", "Finnish"), ("pl", "Polish"),
        ("ja", "Japanese"), ("ko", "Korean"), ("hi", "Hindi"),
        ("ar", "Arabic"),
    ]
}

/// Pure query construction for the locale-aware providers, so the exact
/// URLs are unit-tested without the network.
enum DiscoverQuery {
    /// iTunes Search API podcast search. `country` is the documented
    /// storefront parameter; `lang` takes values like "en_us".
    static func applePodcastsURL(term: String, locale: DiscoverLocale) -> URL? {
        var components = URLComponents(string: "https://itunes.apple.com/search")
        components?.queryItems = [
            URLQueryItem(name: "term", value: term),
            URLQueryItem(name: "entity", value: "podcast"),
            URLQueryItem(name: "country", value: locale.country),
            URLQueryItem(name: "lang", value: "\(locale.language)_\(locale.country.lowercased())"),
            URLQueryItem(name: "limit", value: "25"),
        ]
        return components?.url
    }

    /// Google News RSS search feed for a term in the chosen locale:
    /// hl=<language>-<country>, gl=<country>, ceid=<country>:<language>,
    /// the desktop google_news_url shape.
    static func googleNewsURL(term: String, locale: DiscoverLocale) -> URL? {
        var components = URLComponents(string: "https://news.google.com/rss/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "hl", value: "\(locale.language)-\(locale.country)"),
            URLQueryItem(name: "gl", value: locale.country),
            URLQueryItem(name: "ceid", value: "\(locale.country):\(locale.language)"),
        ]
        return components?.url
    }

    /// Bing News RSS search feed. The desktop constructs it without a
    /// locale parameter, so none is added here.
    static func bingNewsURL(term: String) -> URL? {
        var components = URLComponents(string: "https://www.bing.com/news/search")
        components?.queryItems = [
            URLQueryItem(name: "q", value: term),
            URLQueryItem(name: "format", value: "rss"),
        ]
        return components?.url
    }
}

/// One source's search outcome, success or labelled failure, so a failed
/// directory never loses the other directories' results (#19).
struct SourceFailure: Identifiable, Equatable, Sendable, Error {
    var source: DiscoverSource
    var message: String
    var id: String { source.rawValue }
}

/// Everything one discovery search gathered: merged results with their
/// source labels kept, plus one failure entry per source that failed.
struct DiscoveryOutcome: Sendable {
    var podcasts: [PodcastService.SearchResult] = []
    var feeds: [PodcastService.FeedResult] = []
    var videos: [YouTubeService.VideoResult] = []
    var failures: [SourceFailure] = []

    var resultCount: Int { podcasts.count + feeds.count + videos.count }
}

/// What a single source produced during a search.
enum SourcePayload: Sendable {
    case podcasts([PodcastService.SearchResult])
    case feeds([PodcastService.FeedResult])
    case videos([YouTubeService.VideoResult])
}

enum DiscoverySearch {
    /// Merges per-source outcomes in source order: feed results are
    /// de-duplicated by URL (first source wins, as before #19), source
    /// labels are filled in from the producing source, and failures are
    /// kept alongside the successful results. Pure, so it is tested
    /// without the network.
    static func aggregate(
        _ entries: [(source: DiscoverSource, result: Result<SourcePayload, SourceFailure>)]
    ) -> DiscoveryOutcome {
        var outcome = DiscoveryOutcome()
        var seenURLs = Set<String>()
        for entry in entries {
            switch entry.result {
            case .failure(let failure):
                outcome.failures.append(failure)
            case .success(.podcasts(let podcasts)):
                outcome.podcasts += podcasts
            case .success(.videos(let videos)):
                outcome.videos += videos
            case .success(.feeds(let feeds)):
                for feed in feeds {
                    guard seenURLs.insert(feed.url).inserted else { continue }
                    var copy = feed
                    if copy.source.isEmpty { copy.source = entry.source.title }
                    outcome.feeds.append(copy)
                }
            }
        }
        return outcome
    }

    /// Runs one discovery search across the selected sources at once.
    /// A URL query uses the address-based sources; a name query uses the
    /// by-name sources. Every source reports its own success or failure.
    static func search(term: String, selection: DiscoverSource,
                       locale: DiscoverLocale) async -> DiscoveryOutcome {
        let trimmed = term.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return DiscoveryOutcome() }
        if PodcastService.looksLikeURL(trimmed),
           let page = URL(string: trimmed.hasPrefix("http") ? trimmed : "https://\(trimmed)") {
            return await searchURLPage(page, selection: selection)
        }
        let sources = selection.nameSources()
        let entries = await withTaskGroup(
            of: (DiscoverSource, Result<SourcePayload, SourceFailure>).self
        ) { group in
            for source in sources {
                group.addTask {
                    (source, await runNameSource(source, term: trimmed, locale: locale))
                }
            }
            var collected: [(DiscoverSource, Result<SourcePayload, SourceFailure>)] = []
            for await entry in group { collected.append(entry) }
            return collected
        }
        // Restore selection order so sections read the same every time.
        let order = Dictionary(sources.enumerated().map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
        let ordered = entries.sorted {
            (order[$0.0] ?? 0) < (order[$1.0] ?? 0)
        }
        return aggregate(ordered)
    }

    private static func failure(_ source: DiscoverSource, _ error: Error) -> SourceFailure {
        SourceFailure(source: source, message: error.localizedDescription)
    }

    private static func runNameSource(
        _ source: DiscoverSource, term: String, locale: DiscoverLocale
    ) async -> Result<SourcePayload, SourceFailure> {
        do {
            switch source {
            case .applePodcasts:
                return .success(.podcasts(try await PodcastService.searchPodcasts(term: term, locale: locale)))
            case .gpodder:
                return .success(.feeds(try await PodcastService.searchFeeds(term: term)))
            case .fyyd:
                return .success(.feeds(try await DirectorySearch.searchFyyd(term: term)))
            case .podverse:
                return .success(.feeds(try await DirectorySearch.searchPodverse(term: term)))
            case .feedly:
                return .success(.feeds(try await DirectorySearch.searchFeedly(term: term)))
            case .newsblur:
                return .success(.feeds(try await DirectorySearch.searchNewsBlur(term: term)))
            case .reddit:
                return .success(.feeds(try await DirectorySearch.searchReddit(term: term)))
            case .lemmy:
                return .success(.feeds(try await DirectorySearch.searchLemmy(term: term)))
            case .mastodon:
                return .success(.feeds(try await DirectorySearch.searchMastodon(term: term)))
            case .bluesky:
                return .success(.feeds(try await DirectorySearch.searchBluesky(term: term)))
            case .piefed:
                return .success(.feeds(try await DirectorySearch.searchPieFed(term: term)))
            case .groupsIO:
                return .success(.feeds(try await DirectorySearch.searchGroupsIO(term: term)))
            case .feedspot:
                return .success(.feeds(try await DirectorySearch.searchFeedspot(term: term)))
            case .googleNews:
                return .success(.feeds(DirectorySearch.constructedNewsResults(term: term, locale: locale).filter { $0.source == "Google News" }))
            case .bingNews:
                return .success(.feeds(DirectorySearch.constructedNewsResults(term: term, locale: locale).filter { $0.source == "Bing News" }))
            case .youtube:
                // YouTube video search reports an empty list on failure
                // (YouTubeService.searchVideos); there is no error to
                // label, so it counts as a successful empty result.
                return .success(.videos(await YouTubeService.searchVideos(term: term)))
            case .all, .allPodcasts, .allRSS, .feedsearch, .websiteScan:
                return .success(.feeds([]))
            }
        } catch {
            return .failure(failure(source, error))
        }
    }

    private static func searchURLPage(_ page: URL, selection: DiscoverSource) async -> DiscoveryOutcome {
        let sources = selection.urlSources()

        func loadFeedsearch() async -> Result<SourcePayload, SourceFailure> {
            guard sources.contains(.feedsearch) else { return .success(.feeds([])) }
            do {
                var found = try await PodcastService.searchFeedsearch(siteURL: page.absoluteString)
                for index in found.indices where found[index].source.isEmpty {
                    found[index].source = "Feedsearch"
                }
                return .success(.feeds(found))
            } catch {
                return .failure(SourceFailure(source: .feedsearch, message: error.localizedDescription))
            }
        }

        // The website scan reports an empty list on failure, so it has
        // no labelled failure to show.
        func loadScan() async -> [PodcastService.FeedResult] {
            guard sources.contains(.websiteScan) else { return [] }
            let discovered = await FullTextService.discoverFeeds(pageURL: page)
            return discovered.map {
                PodcastService.FeedResult(title: $0.title, url: $0.url.absoluteString,
                                          website: page.absoluteString, source: "Website scan")
            }
        }

        async let feedsearchResult = loadFeedsearch()
        async let scanResult = loadScan()
        var entries: [(DiscoverSource, Result<SourcePayload, SourceFailure>)] = []
        entries.append((.feedsearch, await feedsearchResult))
        entries.append((.websiteScan, .success(.feeds(await scanResult))))
        return aggregate(entries)
    }
}
