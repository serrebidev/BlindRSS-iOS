// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// One host's fivefilters site-config rules (ftr-site-config format):
/// the XPath patterns that name the article body directly, the
/// furniture to strip before extraction, and the single-page /
/// next-page links for split articles. Only the directives the app
/// applies are kept; the XPath subset the patterns may use is
/// FTREngine's, in HTMLText.swift.
struct FTRRule {
    var body: [String] = []
    var strip: [String] = []
    var stripIDOrClass: [String] = []
    var singlePageLink: [String] = []
    var nextPageLink: [String] = []
}

/// Parses the rules envelope: one section per host, introduced by a
/// "# host: <domain>" line ("# host: *" is the global section, whose
/// strip rules apply to every host), holding that host's fivefilters
/// directives verbatim. The same text ships in the repo as
/// ftr_rules.txt — the file the app downloads to update its rules —
/// and is embedded below as the bundled copy.
enum FTRRuleParser {
    static func parse(_ text: String) -> [String: FTRRule] {
        var rules: [String: FTRRule] = [:]
        var host: String?
        for rawLine in text.components(separatedBy: "\n") {
            let line = rawLine.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#") {
                if line.lowercased().hasPrefix("# host:") {
                    host = line.dropFirst("# host:".count).trimmingCharacters(in: .whitespaces).lowercased()
                }
                continue
            }
            guard let current = host, !line.isEmpty,
                  let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            guard !value.isEmpty else { continue }
            var rule = rules[current] ?? FTRRule()
            switch name {
            case "body": rule.body.append(value)
            case "strip": rule.strip.append(value)
            case "strip_id_or_class": rule.stripIDOrClass.append(value)
            case "single_page_link": rule.singlePageLink.append(value)
            case "next_page_link": rule.nextPageLink.append(value)
            default: continue
            }
            rules[current] = rule
        }
        return rules
    }
}

/// The live rule set: an updated ftr_rules.txt in Application Support
/// when one has been downloaded, the bundled copy otherwise. The
/// global section's strip rules merge into every host's rule.
enum FTRRuleStore {
    /// Tests substitute the whole rule text here.
    static var testText: String?

    private static let lock = NSLock()
    private static var cachedSource: String?
    private static var cachedRules: [String: FTRRule]?

    static func rules(for host: String) -> FTRRule? {
        let all = allRules()
        var found: FTRRule?
        var candidate = host.lowercased()
        while true {
            if let rule = all[candidate] { found = rule; break }
            guard let dot = candidate.firstIndex(of: ".") else { break }
            candidate = String(candidate[candidate.index(after: dot)...])
        }
        guard var rule = found else { return nil }
        if let global = all["*"] {
            rule.strip += global.strip.filter { !rule.strip.contains($0) }
            rule.stripIDOrClass += global.stripIDOrClass.filter { !rule.stripIDOrClass.contains($0) }
        }
        return rule
    }

    static func allRules() -> [String: FTRRule] {
        let source = currentText()
        lock.lock()
        defer { lock.unlock() }
        if cachedSource == source, let cachedRules { return cachedRules }
        let parsed = FTRRuleParser.parse(source)
        cachedSource = source
        cachedRules = parsed
        return parsed
    }

    private static func currentText() -> String {
        if let testText { return testText }
        if let data = try? Data(contentsOf: overrideURL()),
           let text = String(data: data, encoding: .utf8),
           FTRRuleParser.parse(text).count >= 10 {
            return text
        }
        return SiteRulesData.bundledText
    }

    private static func overrideURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("BlindRSS/ftr_rules.txt")
    }

    /// Best-effort daily refresh of the rules from the repo, so site
    /// fixes ship without an app update. A failed or implausible
    /// download changes nothing.
    static func refreshIfStale() {
        let key = "ftrRulesLastCheck"
        let now = Date().timeIntervalSince1970
        guard now - UserDefaults.standard.double(forKey: key) > 24 * 3600 else { return }
        UserDefaults.standard.set(now, forKey: key)
        Task.detached {
            guard let url = URL(string: "https://raw.githubusercontent.com/serrebidev/BlindRSS-iOS/main/ftr_rules.txt"),
                  let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let text = String(data: data, encoding: .utf8),
                  FTRRuleParser.parse(text).count >= 10 else { return }
            let target = overrideURL()
            try? FileManager.default.createDirectory(at: target.deletingLastPathComponent(),
                                                     withIntermediateDirectories: true)
            try? text.write(to: target, atomically: true, encoding: .utf8)
        }
    }
}

/// The bundled rules, generated from ftr_rules.txt by
/// tools/sync_site_rules.py — do not edit between the markers by hand.
enum SiteRulesData {
    // GENERATED-RULES-BEGIN
    static let bundledText = #"""
# BlindRSS iOS site rules, in fivefilters ftr-site-config format.
# One section per host ('# host: <domain>'), directives verbatim
# from fivefilters/ftr-site-config (CC0) unless noted. The app
# downloads this file to update its bundled rules; edit it here,
# then run tools/sync_site_rules.py to refresh the bundled copy.

# host: *
strip: //*[contains(@class, 'google-dfp-ad-wrapper')]
strip_id_or_class: sharedaddy
strip_id_or_class: i-amphtml-replaced-content

# host: abc.net.au
body: //article/div[@data-component="ArticleWeb"]
strip: //aside
strip: //button
strip: //header/div[contains(@class, 'Headline_meta')]
strip: //div[contains(@class, 'ArticleWeb_publishedDate')]
strip: //div[contains(@class, 'ArticleWeb_shareBottom')]/self::div | //div[contains(@class, 'ArticleWeb_shareBottom')]/following-sibling::*
strip: //div[contains(@aria-label, 'media') and contains(@aria-label, 'embed')]
prune: no

# host: aljazeera.com
body: //td[@id='tdTextContent']
strip_id_or_class: Skyscrapper_Body
strip: //table[ tbody/tr/td/object ]
prune: no

# host: apnews.com
prune: no
body: //div[contains(@class, 'Page-lead')] | //div[contains(@class, 'RichTextStoryBody')]

# host: arstechnica.com
body: //article[1]
strip: //header//h1 | //header//h1/following-sibling::div[contains(@class, 'md:')] | //header//h1/preceding-sibling::div
strip: //div[@class='author-mini-bio']/self::* | //div[@class='author-mini-bio']/following-sibling::*
strip: //div[contains(@class, 'story-tools')]/self::* | //div[contains(@class, 'story-tools')]/following-sibling::*
strip: //svg
strip_id_or_class: view-comments
strip_id_or_class: pswp-caption-content
strip_id_or_class: related-stories
strip_id_or_class: text-settings-dropdown-story
prune: no
tidy: no

# host: axios.com
body: //main[@id='main-content']
strip: //h1[@data-cy="story-headline"]/parent::div
strip: //div[@data-cy="social-share-bottom"] | //div[@data-cy="social-share-bottom"]/following-sibling::*
prune: no

# host: bbc.co.uk
body: //article[contains(@class, "-ArticleWrapper")]
body: (//div[contains(@class, 'article__body-content')])[1]
body: (//div[@id="story-body"])[1]
body: //div[contains(@class, "videoInStory") or @id="meta-information"]
body: //div[contains(@class, 'hrecipe')]//div[@id='subcolumn-1']
strip: //article//header
strip: //div[contains(@class, "CommentsWrapper")]
strip: //*[contains(@class, 'VisuallyHidden')]
strip: //svg
strip: //div[contains(@class, "story-feature") and not(contains(@class, 'full-width'))]
strip: //span[@class="story-date"]
strip: //div[@class="warning"]//p
strip: //div[@id='page-bookmark-links-head']
strip: //object
strip: //div[contains(@class, "bbccom_advert_placeholder")]
strip: //div[contains(@class, "embedded-hyper")]
strip: //div[contains(@class, 'market-data')]
strip: //a[contains(@class, 'hidden')]
strip: //div[contains(@class, 'hypertabs')]
strip: //div[contains(@class, 'related')]
strip: //form[@id='comment-form']
strip: //div[contains(@class, 'comment-introduction')]
strip: //div[contains(@class, 'share-tools')]
strip: //div[@id='also-related-links']
strip: //div[contains(concat(' ',normalize-space(@class),' '),' drop-capped ')]
strip: //section[@data-component="tag-list"]
strip: //section[@data-component="see-alsos"]
strip: //figcaption
strip_id_or_class: image-and-copyright-container
strip_id_or_class: article-body__pull-quote
strip: //aside[contains(@class, 'sp-pullout')]
strip: //section[contains(@class, 'LinksWrapper')]
strip_id_or_class: share-help
strip_id_or_class: comments_module
tidy: no
prune: no
body: //div[contains(concat(' ',normalize-space(@class),' '),' LongArticle-body ')]

# host: bbc.com
body: //main[1]//article[1]
body: //main[1]
strip: //section[@data-component='headline-block']
strip: //section[@data-component='byline-block']
strip: //section[@data-component='links-block']
strip: //section[@data-component='tags']/self::* | //section[@data-component='tags']/following-sibling::*
strip_id_or_class: dotcom-mpu_mid
strip: //main[1]//header[1]
strip: //nav
body: //article[contains(@class, "-ArticleWrapper")]
body: //article[@class='article__body'] | (//div[contains(@class, 'article__body-content')])[1]
body: (//div[@id="story-body"])[1]
body: //div[contains(@class, "videoInStory") or @id="meta-information"]
strip: //div[contains(@class, 'MediaPlayerWrapper') and not(.//iframe)]
body: //div[contains(@class, 'hrecipe')]//div[@id='subcolumn-1']
strip: //article//header
strip: //div[contains(@class, "CommentsWrapper")]
strip: //*[contains(@class, 'VisuallyHidden')]
strip: //*[@data-testid='byline-role' or @data-testid='drawer-background' or @data-testid='main-footer']
strip: //*[@data-analytics_group_name='More' or @data-analytics_group_name='Related']
strip: //svg
strip: //button
strip: //div[contains(@class, "story-feature") and not(contains(@class, 'full-width'))]
strip: //span[@class="story-date"]
strip: //div[@class="warning"]//p
strip: //div[@id='page-bookmark-links-head']
strip: //object
strip: //div[contains(@class, "bbccom_advert_placeholder")]
strip: //div[contains(@class, "embedded-hyper")]
strip: //div[contains(@class, 'market-data')]
strip: //a[contains(@class, 'hidden')]
strip: //div[contains(@class, 'hypertabs')]
strip: //div[contains(@class, 'related')]
strip: //form[@id='comment-form']
strip: //div[contains(@class, 'comment-introduction')]
strip: //div[contains(@class, 'share-tools')]
strip: //div[@id='also-related-links']
strip: //div[contains(concat(' ',normalize-space(@class),' '),' drop-capped ')]
strip: //section[@data-component="tag-list"]
strip: //section[@data-component="see-alsos"]
strip: //div[@data-component="tag-list-block"]
strip: //div[@data-component="links-block"]
strip: //figcaption
strip_id_or_class: image-and-copyright-container
strip_id_or_class: article-body__pull-quote
strip: //aside[contains(@class, 'sp-pullout')]
strip: //section[contains(@class, 'LinksWrapper')]
strip_id_or_class: share-help
strip_id_or_class: comments_module
tidy: no
prune: no

# host: bloomberg.com
body: //article[1]
strip_id_or_class: inline-newsletter
strip_id_or_class: terminal-tout-container
strip_id_or_class: lede
strip_id_or_class: postr-recirc
strip_id_or_class: left-column
strip_id_or_class: touts-v2
strip_id_or_class: eyebrow
strip_id_or_class: social-share
strip_id_or_class: icon-button
strip_id_or_class: outlined-button
strip: //div[contains(@class, 'Byline_bylineWrapper')]
strip: //div[contains(@class, 'gridLayout_topContent_')]
strip: //div[contains(@class, 'gridLayout_leftContent_')]
strip: //div[contains(@class, 'gridLayout_rightContent_')]
strip: //div[contains(@class, 'styles_bookmarkSpeech_')]
strip: //div[contains(@class, 'Image_imageOverlay')]
strip: //div[contains(@class, 'loatingCopyLink')]
strip: //div[contains(@class, 'AuthorBio_')]
strip: //div[contains(@class, 'styles_bookmarkBottom_')]
strip: //div[contains(@class, 'styles_shareFeedbackWrapper_')]
strip: //div[contains(@class, 'styles_toutWrapper_')]
strip: //div[contains(@class, 'InlineRecirc_')]
strip: //h3[contains(text(), 'ore from Bloomberg')] | //h3[contains(text(), 'ore from Bloomberg')]/following-sibling::*
strip_id_or_class: first-paragraph-image__credit
strip: //aside
prune: no

# host: cnet.com
body: //article
strip_id_or_class: image-credit
strip_id_or_class: noAutolink
strip_id_or_class: related
strip_id_or_class: sponsor
strip_id_or_class: sharebarWrapper
strip_id_or_class: collections-topics-and-tags
prune: no
tidy: no

# host: cnn.com
body: //section[contains(@class, 'body')]
body: //div[contains(concat(' ',normalize-space(@class),' '),' article__content ')]
body: //section[contains(@class, 'body-text')]
strip_id_or_class: highlights
strip_id_or_class: video-inline_carousel
strip_id_or_class: video-inline_carousel__wrapper
strip_id_or_class: headline__options
strip_id_or_class: related-content__link

# host: dw.com
body: //div[contains(concat(' ',normalize-space(@class),' '), ' content-area ')]
strip_id_or_class: slideshow
strip_id_or_class: gallery

# host: economist.com
body: //main[@id='content']/article[1]
body: //div[@itemprop="text"]
body: //div[@class='main-content']
body: //article[contains(@class, 'resp-node')]
strip: //aside
strip: //section[contains(@class, 'css-u7urgs')]/div
strip: //section[contains(@class, 'css-u7urgs')]/h1
strip: //section[contains(@class, 'css-1sh6d1o')]/div
strip: //section[contains(@class, 'css-1sh6d1o')]/h1
strip: //time/parent::div/parent::div
strip: //*[@id='article-tags']/parent::div | //*[@id='article-tags']/parent::div/following-sibling::*
strip: //div[@data-optimizely='related-articles-section']
strip: //div[@data-test-id="sharing-modal"]/parent::div
prune: no
tidy: no
strip_id_or_class: tp-regwall
strip_id_or_class: newsletter-form--inline
strip_id_or_class: layout-article-links
strip_id_or_class: layout-sticky-rail
strip_id_or_class: article__aside
strip_id_or_class: _newsletterContentPromo
strip_id_or_class: article-audio-player__cta

# host: engadget.com
body: //div[contains(@class, 'o-article_block')]
strip_id_or_class: engadget-article-footer
strip_id_or_class: right-ads-rail
prune: no

# host: france24.com
body: //article[contains(concat(' ',normalize-space(@class),' '),' article-long ')]//div[contains(concat(' ',normalize-space(@class),' '),' bd ')]

# host: ft.com
body: //div[contains(concat(' ',normalize-space(@class),' '),' article__content-body ')]
body: //article[@id='article-body'] | //div[@class='main-image']
body: //div[@id='storyContent']
prune: no
tidy: no
strip_id_or_class: shareArt
strip_id_or_class: promobox
strip_id_or_class: n-content-pullquote__content
strip_id_or_class: in-article-advert
strip_id_or_class: flourish-disclaimer
strip: //a[contains(@href, '/newsletter')]/ancestor::*[@class='n-content-layout']
strip: //aside
strip: //experimental

# host: huffpost.com
body: //div[contains(@class, 'entry__text')]
body: //section[@id='entry-body']
strip_id_or_class: promo-modal
strip_id_or_class: evaluate-test-inline-promo
strip_id_or_class: app-download-interstitial
strip_id_or_class: entry-inline-subscription-module
strip_id_or_class: teads-entry-placement
prune: no

# host: independent.co.uk
body: //div[@id='main']//div[contains(concat(' ',normalize-space(@class),' '),' body-content ')]
body: //div[@id='main']
strip_id_or_class: mobile-only
strip_id_or_class: gallery-btn
strip_id_or_class: RelatedArtTag
strip_id_or_class: syndication-btn
strip_id_or_class: inline-related
strip_id_or_class: inline-prompt
strip_id_or_class: sub-message
strip: //svg
strip: //aside
strip: //amp-carousel
strip: //amp-lightbox
strip_id_or_class: icon-chevron
strip: //h5[contains(., 'READ MORE:')]
strip: //h5[contains(., 'Read more:')]
strip: //div[contains(@id, 'playinc-article-component')]
tidy: no

# host: latimes.com
body: //div[contains(@class, 'page-article-body-inner')]
body: //div[contains(@class, 'page-article-body')]
strip_id_or_class: google-dfp-ad-wrapper
strip_id_or_class: promo-large
prune: no

# host: macrumors.com
body: //div[@class='content']
strip_id_or_class: commentsContainer
strip_id_or_class: linkback

# host: mashable.com
body: //article
strip: //div[@class='ytm-gallery-box']
strip: //div[contains(@class, 'adsense')]
strip: //aside[contains(@class, 'social')]
strip_id_or_class: article-topics

# host: medium.com
body: //article
strip: //button
strip: //svg
strip: //article//img[contains(@src, '?q=20') or contains(@src, 'max/34/')]
strip: //article//img[not(@src)]
strip: //header[contains(@class, 'pw-post-byline-header')]
strip: //h1[contains(@class, 'pw-post-title')]
strip_id_or_class: speechify-ignore
strip: //a[@rel='noopener  ugc nofollow']/parent::div
strip: //footer/self::footer | //footer/following-sibling::*
strip: //article//img[@src]/following-sibling::*[1][self::div and @class='ftr-noscript']
tidy: no
prune: no

# host: metro.co.uk
body: //article
strip: //aside
strip: //header
strip: //div[contains(@class, 'metro-email-signup')]
strip_id_or_class: metro-email-signup-recpatcha_text
strip_id_or_class: metro-email-signup-news-sub-heading
strip: //div[@id='article-below-content']/following-sibling::text() | //div[@id='article-below-content']/following-sibling::* | //div[@id='article-below-content']/self::*

# host: nationalpost.com
body: //article[contains(@class, 'article-content')]
body: //article
strip_id_or_class: ad__section-border
strip_id_or_class: article-meta
strip_id_or_class: visually-hidden
strip_id_or_class: article-comment
strip_id_or_class: story-v2-right-rail
strip_id_or_class: list-widget-trending
strip: //header[contains(@class, 'identity-intro')]/parent::*
strip: //section[contains(@class, 'more-topic')]
strip: //section[contains(@class, 'newsletter-widget')]/parent::div
strip: //nav
prune: no
tidy: no

# host: npr.org
body: //div[@id='primaryaudio']//*[@class='duration' or @class='download' or contains(@class, 'photo')] | //div[@id='storytext' or @id='supplementarycontent' or contains(@class, 'transcript')]
strip_id_or_class: enlarge_measure
strip_id_or_class: enlarge_html
strip: //a[contains(@class, 'enlargeicon')]
strip: //div[contains(@class, 'bookedition')]
strip: //div[@class='textsize']
strip: //ul[@class='genres']
strip: //span[@class='bull']
strip_id_or_class: secondary
strip_id_or_class: con1col
strip: //h3[@class='conheader']
strip: //button
strip_id_or_class: hide-caption
strip_id_or_class: toggle-caption
prune: no
strip://div[@class="ecommercepop"]
strip://span[@class="bull"]
strip://span[@class="purchaseLink"]
strip://div[@class="enlarge_html"]
strip://div[@class="enlarge_measure"]
strip://div[@class="container con1col small"]
strip://a[contains(@class, "enlargebtn")]
strip://div[contains(@class, "bucketwrap internallink")]

# host: nytimes.com
body: //section[@name="articleBody"] | //p[@id="article-summary"] | //header/figure[contains(@class, 'sizeMedium')]
body: //div[contains(concat(' ',normalize-space(@class),' '),' story-body ')]
body://div[@id="article"]
body://*[@itemprop="articleBody"]
body: //div[contains(concat(' ',normalize-space(@class),' '),' g-body-article-container ')]
body: //article[@id='story']
body: //article[1]
strip: //*[@data-scp="removed"]
strip_id_or_class:articleTools
strip_id_or_class:readerscomment
strip: //div[contains(@class, "doubleRule")]
strip: //div[contains(@class, "articleInline")]//h6
strip_id_or_class:enlargeThis
strip_id_or_class:pageLinks
strip_id_or_class:memberTools
strip_id_or_class:articleExtras
strip_id_or_class:singleAd
strip_id_or_class:byline
strip_id_or_class:dateline
strip_id_or_class:articleheadline
strip_id_or_class:articleBottomExtra
strip_id_or_class:shareTools
strip_id_or_class:story-meta
strip_id_or_class:related-coverage
strip_id_or_class:ad-header
strip_id_or_class:bottom-ad
strip_id_or_class:advert_item
strip_id_or_class:burst-app
strip://a[contains(@href, 'nytimes.com/adx/')]
strip: //nyt_byline
strip: //span[contains(@class, 'slideshow') or contains(@class, 'video')]
strip: //p[@class='caption']//a[contains(., 'More Photos')]
strip_id_or_class: ResponsiveAd
strip: //figure//span[.='Image' or .='Video']
strip: //div[@aria-labelledby="modal-title"]
strip: //button
strip: //div[starts-with(@id, 'story-ad-')]
strip: //aside
strip: //div[@data-test-id="RecommendedNewsletter"]
strip: //div[@data-test-id="share-tools"]
strip: //div[@role="complementary"]
strip: //section[contains(@role, "complementary")]
strip: //video
strip: //span/span[contains(text(), 'Credit')]
strip: //span/span/span[contains(text(), 'Credit')]
strip: //img[contains(@class, 'post-screenshot')]
strip: //section[@data-testid="inline-interactive"]
strip_id_or_class: sponsor-wrapper
strip: //*[@aria-hidden="true" and not(./parent::figcaption)]
strip: //*[@data-testid="share-tools"]
strip: //*[contains(@id, '-recirc')]
strip: //div[contains(@style, "visibility: hidden")]//picture
strip: //div[contains(@style, "visibility: hidden")]//div[@data-testid="lazyimage-container"]
strip: //div[@data-testid="inline-message"]
strip_id_or_class: robots-nocontent
strip_id_or_class: hidden
strip_id_or_class: NYT_MAIN_CONTENT_1_REGION
strip_id_or_class: related-links-block
strip_id_or_class: g-LABELS
prune: no
tidy: no
single_page_link: //link[contains(@href, 'pagewanted=all')]
strip://h6[@class = 'kicker']

# host: reuters.com
body: //main[@id='main-content']//div[contains(@class, 'masthead')] | //main[@id='main-content']//article
body: //main[@id='main-content']/article[1]/div[1]
body: //div[@id='articleImage' or @id='frame_fd1fade'] | //span[@id='article-text'] | //div[@class='pageNavigation']
body: //article[@itemtype="http://schema.org/NewsArticle"]
body: //article[contains(concat(' ',normalize-space(@class),' '),' content-view ')]
strip_id_or_class: article-meta
strip_id_or_class: related-items
strip_id_or_class: related-container
strip_id_or_class: share-in-article-container
strip_id_or_class: meta-container
strip_id_or_class: hidden-md-up
strip_id_or_class: carousel-indicators
strip_id_or_class: foocrsl-indicators
strip_id_or_class: hidden-sm-up
strip_id_or_class: other-stories-container
strip: //svg
strip: //nav
strip: //aside
strip: //header
strip: //li[@class='next']
strip: //span[@class='articleLocation']
strip: //div[contains(@class, 'registration-prompt')]
strip: //*[@data-testid="toolbar-container" or @data-testid="ArticleToolbar" or @data-testid="LicenceContentButton" or @data-testid="promo-box" or @data-testid="ResponsiveAdSlot"]
strip: //a//span[contains(., 'opens new tab')]
strip: //a[contains(@class, 'caption__license')]
strip: //div[contains(@class, 'author-bio__')]
strip: //p[contains(@class, '_promo-box_')]
strip: //div[@data-testid="SocialIcon"]
strip: //div[@data-testid="AuthorBio"]
strip: //a[contains(@href, '/about-us/trust-principles')]/parent::*
strip: //div[contains(@class, 'article-module__read-next')]
strip: //*[@aria-hidden="true"]
prune: no
tidy: no

# host: slate.com
body: //div[@itemprop="mainEntityOfPage"]
body: //article//section[contains(@class, 'content')]
strip: //aside[contains(@class, 'in-article-recirc')]
prune: no
strip_id_or_class: image__src
strip_id_or_class: slate-megaphone
strip_id_or_class: social-share
strip_id_or_class: slate-kicker-promo
strip_id_or_class: tablet-ad
strip_id_or_class: slate-ad

# host: smh.com.au
body: //article[1]
strip: //aside
strip: //header
strip: //ul[@class='social sponsored cfix']
strip: //div[contains(@class, 'hiddenVisually')]
strip: //dd[@class='updated dtstamp']
strip: //h3[@class='authorName']
strip: //ul[@class='social  cfix']
strip: //div[contains(@id, 'adspot')]
strip: //div[contains(@class, 'overlayPlayCountdown')]
strip: //div[@class='fdVideoWof']//span[@class='gone']
strip: //button[contains(text(), 'Normal text size')]/ancestor::section
strip_id_or_class: noPrint

# host: standard.co.uk
body: //div[@id='frameInner']/article
strip: //button
strip: //svg
strip: //aside
strip: //div[@data-island-hydrate-component="BylineWithSocial"]
strip: //div[@data-island-hydrate-component="Byline"]
strip_id_or_class: next-article-element
strip_id_or_class: icon-placeholder
strip_id_or_class: article-bottom
strip_id_or_class: social-share
strip_id_or_class: sc-buvPDS
strip_id_or_class: sc-bJBgwP
strip_id_or_class: sc-bkSUFG
strip_id_or_class: sc-erUUZj
strip_id_or_class: sc-cnVHiu
strip_id_or_class: sc-jxOSlx
strip_id_or_class: sc-xyOoZ
strip_id_or_class: sc-ilJxFg
strip_id_or_class: sc-jSCfdx
strip_id_or_class: sc-doohEh
strip_id_or_class: readMoreVariants
prune: no

# host: techcrunch.com
body: //div[@class='article-entry text']
strip_id_or_class: module-crunchbase
strip_id_or_class: aside aside-related-articles
body: //div[@id="singlentry"]
prune: no

# host: telegraph.co.uk
body: //div[@itemprop="articleBody"]
body: //div[@data-js="article-body"] | //div[@data-test="article-lead-asset"]
strip: //picture/img[position()>1]
prune: no
tidy: no

# host: theatlantic.com
body: //article[@id='main-article']
body: //div[@id='main-article']
body: //article[contains(@class, 'ArticleLayout_article')]
body: //div[@itemprop='articleBody']
body: //div[@class='articleText']
body: //div[@class='articleContent']
body: //div[@id='article']
prune: no
strip_id_or_class: share-social
strip_id_or_class: c-article-writer__social
strip_id_or_class: c-nudge__container
strip_id_or_class: ad-boxinjector-m-wrapper
strip: //header
strip: //gpt-ad
strip: //div[contains(@class, 'ArticleBio_social')]
strip: //*[contains(@class, 'ArticleRecirc')]
strip: //*[contains(@class, 'ArticleRelatedContentModule')]
strip: //aside[contains(@class, 'Pullquote')]
strip: //div[@class='moreOnBoxWithImages']
strip: //p[contains(., 'This article available online at:')]
strip: //p[contains(., 'This article available online at:')]/following::*
strip: //div[@class='earthbox']
strip: //aside[@role="complementary"]
strip: //p[contains(@id, 'injected-recirculation-link')]
strip: //div[contains(@class, 'ArticleAudio_')]

# host: theguardian.com
body: //figure[.//picture[@itemProp="contentUrl"]] | //div[contains(@class, 'article-body')]
strip: //article//div[contains(@class, 'content__secondary-column')]
strip: //aside
strip: //article//div[contains(@class, 'block-share')]
strip: //div[@class='submeta']
strip: //span[contains(@class, 'inline-expand-image')]
strip: //article//div[@class='kindleWidget']
strip: //article//div[@class='email-subscription']
strip: //article//script
strip: //article//figure[contains(@class, 'element-audio')]
strip: //article//a[contains(@style, 'display: none')]
strip: //article/div[@class='paidfor-band']
strip: //header
strip: //div[@class='content__main-column']
strip: //div[contains(@class, 'content-footer')]
strip: //footer
strip: //form
strip: //div[starts-with(@id, "qanda-")]
strip: //button
strip: //div[contains(@class, 'ad-slot-container')]
strip: //figure[contains(@data-spacefinder-type, "NewsletterSignup")]
strip: //figure[@data-atom-type="qanda" or @data-atom-type="profile"]
strip_id_or_class: sign-in-gate
strip_id_or_class: js-ad-slot
strip: //div[@data-print-layout="hide"]
strip_id_or_class: hide-on-mobile
strip_id_or_class: reveal-caption
strip_id_or_class: readerquestions
strip_id_or_class: submeta
strip_id_or_class: site-message
strip_id_or_class: contributions__epic
strip_id_or_class: youtube-media-atom__overlay
strip: //figcaption
strip: //svg
strip: //gu-island/parent::figure
strip: //gu-island
strip: //figure//button
strip: //article//div[contains(@class, 'content__meta-container')]
strip: //iframe[@srcdoc]
prune: no
tidy: no

# host: theverge.com
body: //div[contains(@class, 'c-entry-content') or contains(@class, 'c-entry-hero__image')]
body: //article
body: //div[contains(concat(' ',normalize-space(@class),' '),' l-col__main ')]
strip: //aside
strip: //nav
strip_id_or_class: gallery
strip_id_or_class: article-meta
strip_id_or_class: story-navigation
strip_id_or_class: slegend
strip_id_or_class: related-product-meta
strip_id_or_class: comments
strip_id_or_class: ui-jump-list
strip_id_or_class: pullquote
strip_id_or_class: m-ad
strip_id_or_class: social-sharing
strip_id_or_class: m-video-entry__excerpt
strip_id_or_class: hidden
strip_id_or_class: m-article__follow-bar
strip_id_or_class: m-article__share-buttons
strip_id_or_class: l-col__sidebar
strip_id_or_class: c-river
strip_id_or_class: chorus-ad-placement
strip_id_or_class: c-related-list
strip_id_or_class: sr-only
strip_id_or_class: tly2fw0
strip_id_or_class: _1o1f7ku8
strip_id_or_class: _1ymtmqpm
strip_id_or_class: e-image__meta
strip: //*[@id="content"]/div[1]/ul
strip: //li[contains(concat(' ',normalize-space(@class),' '),' inline ')]
strip_id_or_class: duet--article--date-and-comments
strip_id_or_class: duet--article--disclaimer
strip_id_or_class: duet--article--article-byline
strip: //div[contains(concat(' ',normalize-space(@class),' '),' grow ')]
strip: //div[contains(@class, 'duet--media--content-warning')]/img
strip: //div[@aria-label="Zoom"]/img
strip_id_or_class: duet--recirculation--related-list
strip_id_or_class: duet--article--article-pullquote
strip: //a[contains(@href, '/pages/how-we-rate')]

# host: usatoday.com
body: //div[contains(@itemprop, 'articleBody')]
strip_id_or_class: share-tools

# host: vox.com
body: //div[contains(concat(' ',normalize-space(@class),' '),' c-entry-content ')]
strip_id_or_class: c-read-more

# host: washingtonpost.com
body: //div[contains(@class, 'meteredContent')]
body: //div[contains(@class, 'article-body')]
body: //body[@id='print_facet']//div[@id='content']
strip://div[@class="relative primary-slot padding-top img-border gallery-container photo-wrapper"]
strip://div[@id="wp-column six end"]
strip://div[@id='article-side-rail']
strip://div[@class="module component todays-paper-module curved"]
strip://div[@class="module component live-qa curved img-border"]
strip://div[@class="module component newsletter-signup curved"]
strip://div[@class="module featured-stories component curved img-border"]
strip://h3[@property="dc.creator"]
strip: //div[@data-qa="article-body-ad"]
strip: //p[a[@data-qa="interstitial-link"]]
strip: //strong[contains(., 'Read more consumer tech reviews and analysis')]
strip: //strong[contains(., 'Read more tech reviews and advice from')]
strip: //strong[contains(., 'Read more tech advice and analysis from')]
strip: //strong[contains(., 'Read more:')]
strip: //strong[contains(., 'More from PostEverything:')]
strip: //em[contains(., 'You might also like:')]
strip: //div[@data-testid="core-carousel-container" or @aria-roledescription="carousel"]
strip_id_or_class: carousel
strip_id_or_class: toolbar
strip_id_or_class: module
strip_id_or_class: tooltip
strip_id_or_class: powa-wrapper
strip_id_or_class: powa-blurb-wrapper
strip_id_or_class: sr-only
strip: //div[contains(@class, 'hide-for-print')]/div[@data-qa='inline-magnet']/parent::div
strip: //svg
strip: //button
prune: no
tidy: no
single_page_link: concat(substring-before(//link[@rel="canonical"]/@href, "_story.html"), "_print.html?noredirect=on")

# host: wired.com
body: //article[contains(@class, 'main-content')]
body: //div[contains(@class, 'ArticlePageChunks-fwcPjP')]
body: //div[contains(concat(' ',normalize-space(@class),' '),' ArticlePageContentBackGround-cNiFNN ')]
body: //div[@id='container']
strip: //aside
strip: //button
strip: //div[contains(@class, 'RecircMostPopularWrapper')]
strip: //header//h1
strip: //div[@data-testid='ContentHeaderRubric']
strip: //div[contains(@class, 'SocialIconsWrapper')]
strip: //div[starts-with(@class, 'AdWrapper')]
strip: //div[contains(@class, 'ContentAdWrapper')]/parent::div
prune: no
tidy: no

# host: zdnet.com
body: //div[@class="content-1 entry space-1 clear"]
body: //div[@class="storyBody"]
strip_id_or_class: shortcodeGalleryWrapper
"""#
    // GENERATED-RULES-END
}
