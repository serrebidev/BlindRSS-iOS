// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import XCTest

/// Sky News podcast resolution (desktop core/sky.py parity, ported
/// for the December sync backlog): Podfollow link extraction and
/// validation, series feed discovery, title matching, the capped
/// article-page fallback selection, and the resolver end to end
/// against fixture fetches. Live Sky is not reachable from the test
/// environment, so every case is fixture-proven only.
final class SkyPodcastTests: XCTestCase {

    private func entry(title: String = "Story",
                       link: String = "https://news.sky.com/story/x-123",
                       content: String = "", summary: String? = nil,
                       mediaURL: String? = nil, mediaType: String? = nil) -> ParsedEntry {
        ParsedEntry(guid: "g-\(title)-\(link)", title: title, link: link, contentHTML: content,
                    summaryHTML: summary, author: "", dateRaw: "", date: nil,
                    mediaURL: mediaURL, mediaType: mediaType, chapterURL: nil)
    }

    // MARK: Podfollow link extraction

    func testPodfollowURLFindsAndValidatesLinks() {
        XCTAssertEqual(
            SkyPodcast.podfollowURL("<p>Listen on <a href=\"https://podfollow.com/the-daily\">Podfollow</a></p>"),
            "https://podfollow.com/the-daily")
        XCTAssertEqual(
            SkyPodcast.podfollowURL("https://www.podfollow.com/show/view"),
            "https://www.podfollow.com/show/view")
        // Trailing sentence punctuation is not part of the address.
        XCTAssertEqual(
            SkyPodcast.podfollowURL("Find it at https://podfollow.com/show."),
            "https://podfollow.com/show")
        // Entity-escaped query separators decode before matching.
        XCTAssertEqual(
            SkyPodcast.podfollowURL("https://podfollow.com/show?a=1&amp;b=2"),
            "https://podfollow.com/show?a=1&b=2")
        // Plain HTTP, lookalike hosts, and other hosts never qualify:
        // the link comes from untrusted feed text.
        XCTAssertNil(SkyPodcast.podfollowURL("http://podfollow.com/show"))
        XCTAssertNil(SkyPodcast.podfollowURL("https://evilpodfollow.com/show"))
        XCTAssertNil(SkyPodcast.podfollowURL("https://example.com/podfollow.com/show"))
        XCTAssertNil(SkyPodcast.podfollowURL("no link here"))
    }

    func testPodcastFeedURLPrefersWebFeedThenPcast() {
        let jsonLD = """
        {"@type":"PodcastSeries","webFeed":"https://feeds.example.com/series.xml"}
        """
        XCTAssertEqual(SkyPodcast.podcastFeedURL(jsonLD), "https://feeds.example.com/series.xml")
        XCTAssertEqual(SkyPodcast.podcastFeedURL("<a href=\"pcast://feeds.example.com/series.xml\">Subscribe</a>"),
                       "https://feeds.example.com/series.xml")
        XCTAssertNil(SkyPodcast.podcastFeedURL("<html><body>no feed link</body></html>"))
        // An insecure webFeed is not a feed address.
        XCTAssertNil(SkyPodcast.podcastFeedURL("{\"webFeed\":\"http://feeds.example.com/series.xml\"}"))
    }

    // MARK: Episode matching

    func testMatchEpisodeRequiresOneExactAudioMatch() {
        let episodes = [
            SkyEpisode(title: "The Daily: Monday\u{2019}s News", mediaURL: "https://audio.example.com/mon.mp3", mediaType: "audio/mpeg"),
            SkyEpisode(title: "The Daily: Tuesday", mediaURL: "https://audio.example.com/tue.mp3", mediaType: "audio/mpeg"),
        ]
        // Curly quotes, case, and whitespace normalize away.
        let match = SkyPodcast.matchEpisode(targetTitle: "  the daily: monday's news ", episodes: episodes)
        XCTAssertEqual(match?.url, "https://audio.example.com/mon.mp3")
        XCTAssertEqual(match?.type, "audio/mpeg")
        XCTAssertNil(SkyPodcast.matchEpisode(targetTitle: "The Daily: Wednesday", episodes: episodes))
        // Two episodes with the same normalized title are ambiguous.
        let twins = episodes + [SkyEpisode(title: "The Daily: Monday's News", mediaURL: "https://audio.example.com/dup.mp3", mediaType: "audio/mpeg")]
        XCTAssertNil(SkyPodcast.matchEpisode(targetTitle: "The Daily: Monday's News", episodes: twins))
        // A matching title whose enclosure is not audio attaches nothing.
        let video = [SkyEpisode(title: "Clip", mediaURL: "https://cdn.example.com/clip.mp4", mediaType: "video/mp4")]
        XCTAssertNil(SkyPodcast.matchEpisode(targetTitle: "Clip", episodes: video))
        // An undeclared type on an audio extension still counts as audio.
        let bare = [SkyEpisode(title: "Bare", mediaURL: "https://cdn.example.com/bare.m4a", mediaType: nil)]
        XCTAssertEqual(SkyPodcast.matchEpisode(targetTitle: "Bare", episodes: bare)?.type, "audio/mpeg")
    }

    // MARK: Fallback selection and desired media

    func testArticleFallbackIndexesGatingAndCap() {
        let image = "https://images.sky.com/thumb.jpg"
        let podcastItem = entry(title: "Sky News Daily Podcast",
                                summary: "Today's episode of the podcast.",
                                mediaURL: image, mediaType: "image/jpeg")
        let plainNews = entry(title: "Storm hits coast", summary: "Weather warning issued.",
                              mediaURL: image, mediaType: "image/jpeg")
        let linkedItem = entry(title: "Another Podcast",
                               summary: "Hear it on https://podfollow.com/series today.",
                               mediaURL: image, mediaType: "image/jpeg")
        let otherHost = entry(title: "A podcast", link: "https://example.com/story/1",
                              summary: "podcast", mediaURL: image, mediaType: "image/jpeg")
        let alreadyAudio = entry(title: "Sky podcast", summary: "podcast",
                                 mediaURL: "https://audio.example.com/a.mp3", mediaType: "audio/mpeg")
        let batch = [plainNews, podcastItem, linkedItem, otherHost, alreadyAudio]
        XCTAssertEqual(SkyPodcast.articleFallbackIndexes(batch), [1])
        // Seven qualifying items still fetch at most five article pages.
        let many = (0..<7).map { entry(title: "Podcast \($0)", summary: "podcast",
                                        mediaURL: image, mediaType: "image/jpeg") }
        XCTAssertEqual(SkyPodcast.articleFallbackIndexes(many), [0, 1, 2, 3, 4])
        XCTAssertEqual(SkyPodcast.articleFallbackIndexes(many, maxFetches: 0), [])
    }

    func testDesiredMedia() {
        let resolved = SkyPodcast.desiredMedia(mediaURL: "https://images.sky.com/t.jpg", mediaType: "image/jpeg",
                                               resolved: ("https://audio.example.com/e.mp3", "audio/mpeg"))
        XCTAssertEqual(resolved.url, "https://audio.example.com/e.mp3")
        XCTAssertEqual(resolved.type, "audio/mpeg")
        // Unresolved image enclosure is dropped: a thumbnail is not a
        // playable episode.
        let dropped = SkyPodcast.desiredMedia(mediaURL: "https://images.sky.com/t.jpg", mediaType: "image/jpeg",
                                              resolved: nil)
        XCTAssertNil(dropped.url)
        XCTAssertNil(dropped.type)
        // A non-image enclosure is left exactly as it was.
        let kept = SkyPodcast.desiredMedia(mediaURL: "https://cdn.example.com/v.mp4", mediaType: "video/mp4",
                                           resolved: nil)
        XCTAssertEqual(kept.url, "https://cdn.example.com/v.mp4")
        XCTAssertEqual(kept.type, "video/mp4")
    }

    func testIsCandidate() {
        XCTAssertTrue(SkyPodcast.isCandidate(entry(
            summary: "On https://podfollow.com/series now", mediaURL: nil, mediaType: nil)))
        XCTAssertTrue(SkyPodcast.isCandidate(entry(
            mediaURL: "https://images.sky.com/t.jpg", mediaType: "image/jpeg")))
        XCTAssertFalse(SkyPodcast.isCandidate(entry(
            link: "https://example.com/story/1", mediaURL: "https://images.sky.com/t.jpg", mediaType: "image/jpeg")))
        XCTAssertFalse(SkyPodcast.isCandidate(entry(
            mediaURL: "https://audio.example.com/a.mp3", mediaType: "audio/mpeg")))
        XCTAssertFalse(SkyPodcast.isCandidate(entry(mediaURL: nil, mediaType: nil)))
    }

    // MARK: Resolver end to end

    private static let podfollowPage = """
    <html><head><script type="application/ld+json">
    {"@context":"https://schema.org","@type":"PodcastSeries","webFeed":"https://feeds.example.com/sky-series.xml"}
    </script></head><body>series page</body></html>
    """

    private static let seriesFeed = """
    <?xml version="1.0" encoding="UTF-8"?>
    <rss version="2.0"><channel><title>Sky Series</title>
    <link>https://news.sky.com</link><description>series</description>
    <item><title>The Daily Podcast: Monday</title><link>https://news.sky.com/story/a-1</link>
    <guid>ep1</guid><enclosure url="https://audio.example.com/ep1.mp3" type="audio/mpeg" length="10"/></item>
    <item><title>The Daily Podcast: Tuesday</title><link>https://news.sky.com/story/a-2</link>
    <guid>ep2</guid><enclosure url="https://audio.example.com/ep2.mp3" type="audio/mpeg" length="10"/></item>
    </channel></rss>
    """

    func testResolverResolvesFromSummaryHintAndCachesSeries() async {
        var fetched: [String] = []
        let pages: [String: String] = [
            "https://podfollow.com/sky-series": Self.podfollowPage,
            "https://feeds.example.com/sky-series.xml": Self.seriesFeed,
        ]
        let resolver = SkyResolver(fetch: { url in fetched.append(url); return pages[url] })
        let hint = "<p>Listen on <a href=\"https://podfollow.com/sky-series\">Podfollow</a></p>"
        let monday = await resolver.resolve(articleURL: "https://news.sky.com/story/x-1",
                                            title: "The Daily Podcast: Monday", htmlHint: hint)
        XCTAssertEqual(monday?.url, "https://audio.example.com/ep1.mp3")
        XCTAssertEqual(monday?.type, "audio/mpeg")
        let tuesday = await resolver.resolve(articleURL: "https://news.sky.com/story/x-2",
                                             title: "The Daily Podcast: Tuesday", htmlHint: hint)
        XCTAssertEqual(tuesday?.url, "https://audio.example.com/ep2.mp3")
        // Podfollow page and series feed were each fetched once for
        // both resolutions.
        XCTAssertEqual(fetched.filter { $0 == "https://podfollow.com/sky-series" }.count, 1)
        XCTAssertEqual(fetched.filter { $0 == "https://feeds.example.com/sky-series.xml" }.count, 1)
        // A title the series does not carry resolves to nothing.
        let missing = await resolver.resolve(articleURL: "https://news.sky.com/story/x-3",
                                             title: "The Daily Podcast: Friday", htmlHint: hint)
        XCTAssertNil(missing)
    }

    func testResolverFallsBackToArticlePageAndH1() async {
        let articlePage = """
        <html><body><h1>The Daily Podcast: Monday</h1>
        <p>Hear it on <a href="https://podfollow.com/sky-series">Podfollow</a>.</p></body></html>
        """
        let pages: [String: String] = [
            "https://news.sky.com/story/x-9": articlePage,
            "https://podfollow.com/sky-series": Self.podfollowPage,
            "https://feeds.example.com/sky-series.xml": Self.seriesFeed,
        ]
        let resolver = SkyResolver(fetch: { url in pages[url] })
        // No hint and no title: the article page supplies both the
        // Podfollow link and, from its h1, the episode title.
        let resolved = await resolver.resolve(articleURL: "https://news.sky.com/story/x-9", title: "")
        XCTAssertEqual(resolved?.url, "https://audio.example.com/ep1.mp3")
    }

    func testResolverFailuresDegradeToNil() async {
        let dead = SkyResolver(fetch: { _ in nil })
        let hint = "<a href=\"https://podfollow.com/sky-series\">Podfollow</a>"
        let unresolved = await dead.resolve(articleURL: "https://news.sky.com/story/x-1",
                                            title: "The Daily Podcast: Monday", htmlHint: hint)
        XCTAssertNil(unresolved)
        // Non-Sky addresses never resolve and never fetch.
        var fetchCount = 0
        let counting = SkyResolver(fetch: { _ in fetchCount += 1; return "" })
        let other = await counting.resolve(articleURL: "https://example.com/story/1",
                                           title: "Anything", htmlHint: hint)
        XCTAssertNil(other)
        XCTAssertEqual(fetchCount, 0)
    }
}
