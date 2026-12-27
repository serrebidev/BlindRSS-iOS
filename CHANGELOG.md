# Changelog

## 0.1.43

- Turkish localization: the interface is now translated into Turkish (1,827 strings in the string catalog, including VoiceOver labels and hints), following the desktop edition's Turkish catalog so terms match across editions. Turkish appears automatically when the device language is Turkish; nothing changes for other languages.

## 0.1.42

- Sky News podcast items are now playable. A Sky item whose summary links its Podfollow series page resolves to the matching episode audio in that series feed (an exact title match only, so the wrong episode is never attached), and a podcast-shaped item without the link falls back to its article page, at most five page fetches per feed refresh. A Sky item that cannot be resolved no longer carries its thumbnail image as a playable enclosure, so it stops offering a Play or Download action that could only fail. This is the iOS edition of the desktop and Android Sky resolution.
- Discussion threads now say when they are truncated whenever part of the thread could not be loaded: a Lemmy page that stops parsing as a comment list, a Discourse batch that fails or answers without some of its posts (including a failed final batch), a Reddit expansion that fails, or a Groups.io page after the first that fails to load. Before, each of those quietly showed a partial thread as if it were complete. Threads that load in full are unchanged.

## 0.1.41

- This American Life episodes no longer open with the show's subscription pitch and no longer end with its transcripts and privacy sign-off. The pitch ("Become a This American Life Partner to listen ad-free and receive regular bonus episodes.", plus its seasonal extra sentence) and the sign-off ("Transcripts are available at thisamericanlife.org / This American Life privacy policy. / Learn more about sponsor message choices.") are stripped from the episode show notes; the episode description and the act summaries around them stay.

## 0.1.40

- The article list no longer stalls with a large unread backlog (issue #25, reported by kieranlittle667, who profiled it). Sorting used to read every sort field of every article on every redraw, through the database layer: with thousands of unread articles in a large Miniflux library that was tens of thousands of reads on the main thread, most of them for tie-break fields the sort never reached, because a date whose value is unique never needs them. The sort now reads only the field being sorted by, and reads the tie-break fields just for the articles whose primary values actually tie. The list also no longer walks every result a second time to re-check the feed and read-state scope the database query already applied before fetching. The displayed order is unchanged, including the locale-aware title and ID tie-breaks, and search, category, and media filtering work as before.

## 0.1.39

- Short Wave and The Indicator articles no longer break for their podcast pitches. Short Wave skips its question invite, NPR+ line, and Spotify and Apple Podcasts line in the middle of the article. The Indicator skips its Connect block (newsletter, social accounts, Planet Money book and game merch) and its NPR+ subscription line. Hidden Brain articles no longer open with "Skip to content" and "Skip to footer". Reporting and production credits around those blocks stay.

## 0.1.38

- New setting, off by default: "Notify about an article title only once, even when several feeds carry the same story or a feed reports it as new again" (Settings, Library, with the other notification settings). When it is on, a title that has already raised a notification is not notified again: the same story carried by two subscriptions, or reported as new a second time, raises one notification, and repeat copies do not add to the new-article count either. Titles are compared ignoring case and extra whitespace, an article with no title is remembered by its id, and the last 2,000 notified titles are remembered on this device. Articles from a hosted account (Miniflux, Inoreader, and the like) still always count toward the count notification, because a hosted sync does not hand the notifier their titles. This is the iOS edition of the desktop Python edition's notify_new_articles_once setting (Python PR #160).

## 0.1.37

- New setting, off by default: "Show repeated article titles only once, keeping the newest copy" (Settings, Reading). When it is on, the article list collapses rows that share a title — republished stories, the same story carried by two subscriptions, one entry returned under several ids — down to a single row, the newest copy. Titles are compared ignoring case and extra whitespace, articles with no title are never collapsed, and nothing is deleted: the hidden copies are still in the library and come back when the setting is turned off. This is the iOS edition of the desktop Python edition's collapse_duplicate_titles setting (Python PR #159).

## 0.1.36

BlindRSS opens much faster on a large library.

- Since 0.1.33 the app prepared a row for every article in the list before its first screen could respond, so a big library could leave it looking stuck at launch. Only the rows on screen are prepared now, as in 0.1.30.
- The unread and favorite counts and the article categories in the feed list are now worked out in the background. VoiceOver leaves a count out until it is known, then speaks it as before, and counts still update after you read, favorite, or refresh.
- Sorting an article list reads each article once instead of at every comparison.
- Verification note: with 20,000 test articles on an iPhone 17 Pro simulator, the time until the app responds fell from about 45 seconds to about 6. The full unit test suite passes on a local iOS simulator. It has not been timed on a real iPhone, and a very large library still takes a few seconds to open.

## 0.1.35

A new RSS Log, so a feed that never arrived or keeps failing can be found instead of guessed at.

- Settings, Diagnostics, RSS Log shows what importing, refreshing, and full-text recovery did, newest first under day headings. Every entry speaks its time, category, outcome, feed, reason, and address as one VoiceOver element. Filter to failures only or to one category, share or export the entries shown as plain text for a bug report, or clear the log behind a confirmation. It keeps the newest 500 entries and 30 days, on this device only.
- OPML import no longer skips failures silently. It used to announce only "import complete" however many feeds died on the way in; now every feed gets a log line with its title, address, and outcome or exact reason, and completion announces how many imported, how many were already subscribed, and how many failed, pointing at the log. YouTube Takeout import gets the same audit, an OPML file with no feeds in it says so, and bulk imports no longer announce every single feed.
- Refresh failures are logged too: a dead or refusing feed server, a hosted account sync failure, and a feed whose address cannot even be parsed, which previously refreshed never and said nothing. The same failure on every five-minute refresh is one counted line per day instead of hundreds, and a refresh with no internet connection is one line total, so neither can push an import audit out of the log. Full-text recovery failures, a site refusing the request or a page nothing could be pulled from, are logged the same way; "the feed already has the full article" is an answer, not a failure, and stays out.
- Passwords, tokens, signed parameters, and cookies are removed from addresses and error messages before anything is logged, so a shared log never carries a private feed credential. Harmless parameters like a YouTube channel identifier stay, so the feed is still identifiable. One honest limit: a secret baked into a feed address path itself, as some private podcast feeds do, cannot be told from an ordinary path, so check a log before sharing it publicly if you subscribe to private feeds.
- A latent crash found by the new tests is fixed: automatic podcast archive recovery runs in the background after a refresh, and a feed deleted in between could trap it; detached feeds are skipped now.
- Verification note: the full unit test suite, including twelve new synthetic tests for the sanitizer, bounds, coalescing, export, and the real import, refresh, offline, and full-text paths against fake responses, passes on a local iOS simulator at this exact version. A device VoiceOver pass over the new screen has not been verified yet.

## 0.1.34

Category rename and delete in Settings now change your hosted account too, not just this device.

- With Miniflux, Inoreader, The Old Reader, or BazQux signed in, renaming a category renames the whole branch on the provider first and checks the provider's answer before anything changes here. Deleting a category asks first, keeps every feed, and moves its feeds to Uncategorized on the provider and on this device. Miniflux deletes a category together with its feeds, so BlindRSS moves every feed out first, including feeds this device has not mirrored, and only removes the category after a fresh feed list proves it is empty.
- Failures are announced with exactly what happened. A refused, stale, or unverified change leaves your library as it was and restores the provider where it can, verified against a fresh subscription list for Google Reader providers. Categories holding feeds from an account that is not signed in are refused rather than changed locally, and hosted Uncategorized cannot be renamed or deleted from here; move its feeds one by one. Inoreader folder names cannot contain slashes, so nested category names are refused for Inoreader folders before anything is sent. Empty Google Reader folders with no subscriptions are not visible to the app and stay as they are. Local-only categories work exactly as before.
- Verification note: the full unit test suite, including twelve new fake-provider tests for Miniflux, Inoreader, The Old Reader, and BazQux rename, delete, failure, and rollback paths, passes on a local iOS simulator at this exact version. A real-account round trip and a device VoiceOver pass have not been verified yet, and the hosted subscriptions issue stays open until they are.

## 0.1.33

The big parity release: hosted accounts, YouTube, podcasts, discussions and the library itself all grow up, with VoiceOver first throughout.

- Hosted accounts: Inoreader OAuth sign-in with token refresh (bring your own Inoreader App ID and App Key, registered with the blindrss://inoreader/oauth redirect; pasted tokens still work). Load older articles from a hosted feed or account view a page at a time, without losing read or favorite state, and paging progress survives sync. Add, unsubscribe, rename and recategorize subscriptions on the server itself, with failures announced and your library left exactly as it was.
- Library: permanently deleted articles stay deleted across refresh, hosted sync, archive recovery and relaunch. Nested categories keep their full path, so Tech / News and Video / News are different folders in the feed list and in OPML, with branch export. Back up and restore the whole local library through Files; secrets never enter the backup, so accounts sign in again after a restore. Sort articles by date, title, feed, author or read status in either direction. Individual article notifications with a configurable burst cap and summary. Discover gains source and locale controls, and one directory failing no longer hides the rest.
- Reading: complete discussion threads for Reddit, Discourse, Lemmy, Groups.io, Google Groups and Google Help Community, with nesting depth announced, deleted parents kept in place, and a Jump to parent VoiceOver action. Automatic article translation into a target language you choose, original always one control away. YouTube gets language-matched captions with fallbacks, structured chapters, and comment threads with replies.
- YouTube and podcasts: opt-in sync of your YouTube subscriptions into a chosen category as ordinary local feeds, recommendations as a normal feed with persistent state, and backfill of older channel uploads beyond the RSS window. Podcast back catalogs recover automatically from archive snapshots, arriving read and quiet; credentialed, tokenised or private feed URLs are never sent to the archive. Embedded MP3 and M4A chapters reach the player's chapter controls. Google Cast transport from the player, with confirmed handoff at your timestamp and downloads or protected episodes through a scoped temporary relay.
- Verification note: app build and 344 unit tests, including fake-provider, fixture and privacy-gating tests, pass in the pipeline and on a local simulator. Real-account, real-device VoiceOver and physical Chromecast verification is still in progress, and the related issues stay open until it is done.

## 0.1.32

- Hosted accounts stay in step both ways. Reading, marking unread, mark-all-read, favorites and opening an article now send the change to Miniflux, Inoreader, The Old Reader or BazQux in the background, and anything the server did not accept is kept and retried at the start of every sync instead of being lost. Refresh also brings server read and favorite changes back field by field, without overwriting a change you made here that is still waiting to go up.
- The Old Reader and BazQux can be signed in with your email and password. The password is exchanged once for a sign-in token and never stored, and a rejected sign-in keeps the account that was already working. Pasted tokens and Miniflux setups are unchanged; Inoreader OAuth sign-in is still to come.
- Hosted sign-in tokens live in the Keychain on this device only, not in app settings. Inoreader, The Old Reader and BazQux are pinned to their official secure addresses, so one service's token can never be sent to another, and a self-hosted Miniflux must use a secure connection with no password embedded in its address. Saving an account checks it works before replacing the old one.
- Full-text recovery is tighter: embedded passwords are stripped from article addresses before any recovery service sees them, intranet and local names are refused however they are spelled, Miniflux, Wayback and podcast-tag lookups share the same 90-second budget as the rest of full text, and a large bot-check page is recognised as a gate instead of being read as an article.
- Verification note: this release's app build and unit tests, including fake-provider sync and sign-in tests, run in the release pipeline. A real-account sync pass and VoiceOver on a real device have not yet been verified.

## 0.1.31

- Full text finds the whole story more often. Articles whose body is published as JSON-LD, pages with no paragraph markup, and sites covered by the bundled fivefilters rules now extract properly instead of coming back empty or partial.
- The Android Authority "add us as a preferred source on Google Search" promo is no longer read as part of the article. Only the exact promo wording in short heading, paragraph or list blocks is removed; ordinary mentions of Google Search and everything around them stay.
- When more than one copy of an article is available - the feed body, Miniflux, the publisher page - BlindRSS scores the copies and reads the most complete one, instead of taking the first copy that passed a simple length check. The reader also starts fetching the full text as soon as you open the article, while the feed body stays on screen.
- Your reading settings now apply to full text the same way they apply to feed text, including link and image description preferences. Tables read one row at a time with the cells together, and header rows are announced as headings.
- Full-text fetching is bounded. One shared 90-second budget covers the direct page, single-page and AMP variants, pagination (at most 3 pages, never revisiting a page) and fallbacks, and both AWS WAF challenge pages are recognised as gates instead of being read as articles. Third-party recovery services are off by default (Settings, Reading, off unless you turn it on) and only ever receive public article URLs with query and tracking parts stripped; if recovery is off, refused or fails, the feed text is kept.
- An offline benchmark of the built-in extractor against Defuddle and the Rust edition's extractor (six saved articles, twenty runs each) found no reason to switch engines: Defuddle missed paragraphs, dropped a heading and was about forty times slower, so the native VoiceOver reader is unchanged.
- Verification note: this release's app build and unit tests run in the release pipeline. VoiceOver heading and paragraph navigation on a real device has not yet been verified.

## 0.1.30

- Asking for a summary of articles from the last hour works now. Ask Your Library sent time-scoped questions to the library search tool, which finds articles by what they say, not by when they arrived, so the question failed instead of answering. BlindRSS now answers it from the articles that actually arrived in the window — the last hour, the last few hours, today — through the same on-device path as a briefing, and when nothing arrived in the window it says so plainly instead of failing.
- Article previews in the list: each row now shows the start of the article's text under its title and feed, and VoiceOver reads it after the article's info, so you can tell what an article is about without opening it. The preview uses only text the app already has and is worked out once per article, so the list stays as fast as 0.1.29 made it. Turn previews off in Settings, Reading, "Article previews in the list".

## 0.1.29

Same three fixes as 0.1.28, which never published: its release build failed because the reader's new prepare-once call sat in the view body as a plain statement, which SwiftUI's view builder rejects. That call now binds the prepared text in the view body and the build passes. 0.1.28's tag stays unused.

## 0.1.28

Three fixes from a hands-on report.

- Summarize no longer crashes the app. On builds without Apple's Private Cloud Compute entitlement, attempting the cloud model can crash outright instead of failing cleanly, so the cloud is now only attempted on builds that carry the entitlement; every other build answers on-device. Entitled builds keep trying the cloud first, with the 20-second cap and backoff from 0.1.20.
- Backing out of an article is no longer laggy. The reader was re-processing the article's full HTML every time the screen updated — including during the back transition itself. The text is now prepared once per article, and article rows no longer reload text the app already has.
- Podcasts play again. Episodes served over plain HTTP were rejected by the player because the app had never allowed HTTP media loads; media may now load over HTTP, while feed fetching keeps the strict secure-connection rules. The player also reports failures honestly instead of announcing "Playing" when nothing is playing, and says so when an episode has no playable audio.


## 0.1.27

- Add Feed moves existing subscriptions such as Good Vibes into the named category while keeping their episode history. Miniflux sync also applies category changes made on another device.

## 0.1.26

- Articles with an embedded video or audio clip no longer read the clip's web address in the middle of the text. WordPress sites such as Windows Latest put a bare link to the .mp4 file inside the video player as a fallback, and the feed text read it out as a line of its own. It is now skipped on every site.

## 0.1.25

Full text catches up with desktop BlindRSS:

- Site rules: Sky News drops its related-stories widgets (the trailing "More from Sky News" list and the one in the middle of a story); 9to5Mac, 9to5Google, 9to5Toys and The Post Millennial lose their trailing promotions; Rebel News drops the author profile box; The Register reads the story instead of its Most Popular rail; How-To Geek style quizzes are no longer read out as article text.
- Blocked or unreadable pages: when a site refuses the app or answers with a bot check, full text now tries Sky's Google Translate route, the Jina and Smry readers, then the newest Wayback Machine copy, and never shows a bot-check page as the article.
- Podcast episodes whose link is the MP3 itself now read the show notes or transcript from the file's ID3 tag, without downloading the audio.

## 0.1.24

Report a problem from the app: Settings, About takes a title and a description, then Report an issue on GitHub opens GitHub's new issue page with both filled in and your BlindRSS version and device added. Sign in on GitHub and press Create.

## 0.1.22

Player seek options: fixed Back 60 seconds / Forward 60 seconds buttons and a Jump to Time sheet (hours:minutes:seconds, minutes:seconds or seconds), alongside the user-configurable seek interval in Settings and a new custom-seek stepper (5 to 600 seconds).

## 0.1.21

Faster opening, especially with a large library.

- The feed list no longer walks every article of every feed to work out its unread and favorite counts, and no longer walks them all again to find the browsable categories. Both are now counted and fetched in the store with only the columns they need. The old way pulled the full text of every article in the library into memory on the main thread before the first screen settled — the bigger the library, the slower the app was to open.
- The article list's query is scoped to the view or feed it shows and fetches only the columns its rows and filters use. Article text now loads per row, for the rows on screen, instead of the whole library up front.
- The startup refresh waits a few seconds after launch before it begins, so its work no longer competes with the first screens. It still runs at every launch when Refresh on Startup is on, and the interval schedule is unchanged.


## 0.1.20

Private Cloud Compute is attempted again — bounded, so it can never take a feature down with it.

- 0.1.19 stopped attempting the cloud entirely on builds without Apple's entitlement. That was the wrong shape: these apps are headed for the App Store, where an approved build should use the bigger model. The cloud is now tried first whenever it reports available, exactly as designed in 0.1.18 — with the two guards whose absence made 0.1.18 fail. Each attempt is capped at 20 seconds: without the entitlement the attempt can hang for minutes, and Siri kills an intent at about 30 seconds, so the old unbounded try-first never reached its own fallback. And a failed attempt backs off before the cloud is tried again — a week on a build without the entitlement, where the attempt can only fail until the build changes; a minute on an entitled build, where a failure is just offline or quota. Either way, the on-device model answers every request the cloud doesn't.
- Settings describes this build's cloud state in those terms, and the Use Private Cloud Compute switch is back for every build — turning it off keeps everything on the device, as before.


## 0.1.19

Apple Intelligence fixes, from an audit of why the features could all fail at once on iOS 27.

- Private Cloud Compute is no longer attempted on builds that cannot use it. Apple grants that server model only to approved App Store apps through an entitlement; sideloaded builds (AltStore) don't carry it, but the app tried the cloud first on every request anyway — and without the entitlement those attempts error, hang, or rate-limit in ways that look exactly like a dead feature, delaying or sinking the on-device answer behind them. The app now checks its own provisioning profile once: no entitlement, no cloud attempt, everything runs on the device model immediately. Settings says this plainly where the cloud switch used to be.
- The Apple Intelligence sections no longer vanish when the system reports the device as not eligible. That report is sometimes wrong (it has been seen on eligible iPhone 17 hardware), and a missing section reads as a broken app. The reader's Apple Intelligence section, the list's Summarize action, Brief Me, and the Settings switch now stay visible on any system that can run the features, and the reader shows the exact status — ready, Apple Intelligence off, model still downloading, or reported not eligible — at the top of the section.


## 0.1.18

The iOS 27 Apple Intelligence features, and full text for news video pages. The app is now built with Xcode 27; it still runs on iOS 17, and each feature appears only where the system supports it.

- Full text for video pages. Some news links are a video with a one-line caption and no written article (for example Reuters wire videos on The Globe and Mail). Fetch Full Text used to report that the feed already had the full article. Now the app finds the page's video, downloads its smallest version, and transcribes its soundtrack on the device (iOS 26 speech recognition, in the page's language). The reader shows the caption, then a Video transcript heading and the transcript in paragraphs. The video also becomes the article's media, so Play, Download, and the play queue work on it. Summarize and the other Apple Intelligence actions use the transcript too. On older systems the reader says the article is a video and offers Play.
- Describe Images (iOS 27): Apple Intelligence describes each picture in an article for VoiceOver, using the page's alt text as a hint and reading text inside the image with Apple's on-device OCR tool. Also available from Siri: "Describe the images in BlindRSS".
- Ask Your Library (iOS 27): ask a question about all your articles ("what did my feeds say about the trade talks this week?"). Apple Intelligence searches the articles BlindRSS puts in Spotlight and answers, naming the articles it used. It's in the feed list's More menu, and Siri can run it: "Ask BlindRSS".
- Private Cloud Compute (iOS 27): when Apple allows the app to use its larger server model, long articles are summarized in one pass and library questions get stronger answers. Your data stays private. If it isn't available, you're offline, or today's limit is used up, everything falls back to the on-device model. Settings shows its status, has a switch, and offers Apple's option for a higher daily limit. Apple grants this only to approved apps, so builds installed through AltStore use the on-device model.
- Search BlindRSS for a topic with Siri or Apple Intelligence: the app opens All Articles with the search filled in.
- Siri now knows which article you're on in a list as well as in the reader (onscreen awareness, iOS 18.4 and later).
- Spotlight entries now include the start of each article and its date, so recent articles can be found by what they say, not only their title.
- Refresh Feeds from Siri or Shortcuts keeps running past the 30-second limit on iOS 27 and reports its progress, so large libraries finish.
- Create Image (Image Playground, iOS 18.1 and later): makes an illustration from the article's ideas, with a Share Created Image button.
- Apple Intelligence errors from iOS 27's new error type are spoken clearly, and context overflows there also trigger the automatic smaller-chunk retry.

## 0.1.17

Apple Intelligence. Everything runs privately on your device with Apple's on-device model; there is no account, key, or cloud service. Needs iOS 26 on an Apple Intelligence device with Apple Intelligence turned on. On anything else the app works as before, and Settings, Apple Intelligence and Siri says exactly why the features are missing (device not supported, Apple Intelligence off, or the model still downloading).

- Reader: a new Apple Intelligence section with Summarize, Key Points, and an Ask about this article box. Answers appear under their own heading, one line per point, and VoiceOver speaks them when they arrive. Feeds that send only a teaser get their full article recovered first, and YouTube videos include their transcript, so summaries cover the whole piece.
- Article lists: Brief Me (in the toolbar's more menu) gives a short spoken briefing of the newest unread articles in the list, grouped by topic. Every article row has a new VoiceOver action, Summarize with Apple Intelligence; reorder it in Settings, Article Actions.
- Siri and Shortcuts, no setup needed: "Brief me with BlindRSS", "Summarize an article in BlindRSS", "Ask BlindRSS about an article", "How many unread articles in BlindRSS", "Refresh BlindRSS", "Add a feed to BlindRSS", and "Open an article in BlindRSS". They also appear in the Shortcuts app and can go on the Action button. Brief Me falls back to reading the headlines when the model cannot run.
- Siri onscreen awareness (iOS 18.2 and later): the open article is shared with Siri, so requests about "this article" act on it.
- Spotlight finds your recent articles by title and feed (iOS 18 and later); choosing one opens it in BlindRSS. Visual intelligence (iOS 26) offers articles whose titles match what the camera or a screenshot shows.
- Writing Tools work on selected article text (iOS 18 and later).
- Translate now tries Apple's on-device translation first when both languages are downloaded on the device, then falls back to the public translation services as before.
- Long articles are handled in pieces: the on-device model has a small context window, so long text is condensed section by section and then answered, and the pieces shrink automatically if a language needs more room. News about crime, war, or politics is summarized rather than refused, using Apple's content-transformation guardrails for summarizing text you supply.

## 0.1.16

Full text, made reliable — and read aloud in the article list.

- Full-text recovery was rebuilt after an Al Jazeera article arrived incomplete. The extractor now follows Mozilla Readability's approach (researched against the current extraction landscape; no maintained native Swift port exists with a comparable track record, so the mechanics were ported into the app's own extractor): after the best-scoring container is chosen, its qualifying siblings are read too — a standfirst block, body sections in separate wrappers — because news stories are routinely split across sibling containers. The old step that shrank the result to a "tightest inner wrapper" is gone; it could silently cut the end of a story. Promo, navigation, and related boxes stay out, and unit tests pin the behaviour.
- When a hosted account's server extraction comes back thin, the app now also fetches the page directly and keeps the longer result, instead of accepting a partial article.
- The article list now reads the full text at the end of each item's announcement. Rows fetch their article's full text in the background as they appear; when VoiceOver lands on a row, the announcement ends with the complete article. If the fetch finishes while a row is focused, the full text is announced then. The reader shares the same cache, so an article opened from the list is already loaded in full.


## 0.1.15

The app now uses the whole screen on every iPhone and iPad.

- Root cause of the letterboxing on iPhone 17 Pro: the app shipped without a declared launch screen. iOS only runs an app at the device's native resolution when it declares one; without it, the app was scaled into a smaller compatibility canvas with unused screen around it. The app now declares a launch screen (the Info.plist `UILaunchScreen` configuration Apple recommends for SwiftUI apps), so it renders at native size on everything from iPhone SE to the largest Pro Max, and on every iPad.
- The article reader, video page, and mini-player no longer cap their content at a fixed 700-point width. They are fluid and fill the window at any size — iPhone landscape and iPad included — and keep adapting if the window is resized (Split View, Stage Manager).
- A unit test now guards the launch screen declaration, so losing it fails CI instead of quietly shrinking the app again.


## 0.1.14

YouTube account sign-in, from a source audit of SmartTube (recorded in AUDIT.md): SmartTube signs in with the OAuth device-code flow of YouTube's own TV app — no Google Cloud project, no personal API credential — so BlindRSS now does the same, implemented fresh in Swift.

- Sign In to YouTube lives in Settings, YouTube Account. The app shows a short code; you enter it on YouTube's activation page (the app links to it) and sign in there — your password is never typed into BlindRSS. The app polls until YouTube confirms, then keeps only a refresh token, stored in the Keychain. Sign Out removes it.
- Two new sources appear in Search Feeds and Podcasts while signed in: YouTube Subscriptions (the latest videos from your subscriptions) and YouTube Recommendations (your account's home feed). Videos open with the player, stream playback, SponsorBlock skipping, and transcripts, exactly like Video Search results.
- How it works, briefly: the sign-in uses the TV client identity YouTube ships in its own TV web app. Like SmartTube, the app reads the current TV client values from that web app at sign-in time rather than hardcoding a personal credential, so nothing belongs to any individual account and no setup is needed.


## 0.1.13

Research round: the 0.1.12 "not ported" list was re-examined item by item (web and code-host research recorded in AUDIT.md), and everything the research unlocked is now ported.

- YouTube streams: videos now resolve to native streams (YouTubeKit, a maintained Swift extractor) and play in the app's own player with resume, speed, and chapters — Play Stream in the reader — and can be downloaded for offline listening with Download Stream. The embedded web player remains for watching.
- SponsorBlock: sponsor, intro, outro, and other community-marked segments are skipped automatically during stream playback (Settings, Player, on by default), announced as they are skipped.
- Video Search: Discover searches YouTube videos by name; a result opens with its player, stream playback, and transcript.
- Google Cast: the player gains a Google Cast button beside AirPlay. It uses Google's default media receiver, so no account or developer registration is needed; starting a Cast session sends the current episode to the device and pauses local playback.
- Article translation: the reader's Translate button translates the article into your device language through public keyless translation services (Lingva, with LibreTranslate mirrors as fallback). No API key or account. Show Original switches back.
- Lemmy threads: a Lemmy post article gains a Thread section — Load Thread fetches its comments from the instance's public API, indented by reply depth.
- SoundCloud and Mixcloud subscriptions: pasting a SoundCloud profile subscribes through SoundCloud's native RSS for that artist; pasting a Mixcloud profile subscribes to their uploads through Mixcloud's public API.
- Awesome RSS catalogue: Discover can browse the curated Awesome RSS collection by country (25) and topic (41); each list downloads only when opened, and its feeds subscribe with one tap.
- Interface translations: the app now ships the desktop's 15 translations as an Apple String Catalog (converted from the gettext catalogs by tools/po2xcstrings.py). Interface text that matches the desktop app — buttons, titles, settings — follows your device language. A few iOS-only strings and spoken announcements remain English for now.
- Still blocked, with the evidence in AUDIT.md: YouTube account sign-in and recommendations (needs an OAuth client id from a Google Cloud project registered by the owner), Reddit comment threads (Reddit shut down unauthenticated access in 2026; its API needs a registered app), Rumble/Odysee stream extraction (no maintained Swift path), and DLNA/Kodi casting (the desktop's separate Caster engine).


## 0.1.12

Desktop parity release: BlindRSS for iOS now matches the desktop app (v2.5.x) on everything portable to iOS.

- Discovery searches every keyless desktop directory at once: Apple Podcasts and gPodder, plus fyyd, Podverse, Feedly, NewsBlur, Reddit, Lemmy, Mastodon, Bluesky, PieFed, Groups.io, Feedspot, and Google News and Bing News search feeds, grouped by directory.
- Pasting a profile or community page into Add Feed subscribes to its feed: Mastodon and Bluesky profiles, subreddits and Reddit users, Lemmy and Kbin communities, Groups.io groups, GitHub repositories, and YouTube channels, playlists, and channel pages.
- YouTube Takeout import in Settings, Subscriptions: subscriptions, playlists, and watched channels from a Google Takeout ZIP become subscriptions, like the desktop importer.
- YouTube videos gain a Transcript section in the reader: captions as readable paragraphs, no account needed.
- Filter Rules grew the desktop's full action set: mark read, favorite, delete, do not notify, move to a category, label, and stop processing further rules, combined per rule in order.
- Persistent Searches: named searches saved in Settings appear in the feed list's new Searches section, and the app restores your last feed or view at launch like the desktop. Categories are browsable from the feed list and can be renamed or deleted in Settings.
- Article retention: optionally remove articles older than 7, 30, 90, 180, or 365 days (favorites are never removed), and refreshes no longer bring back articles past the cutoff.
- Delete behaviour is now a setting: move to Deleted Articles (as before), delete permanently, or move to a category; deleting asks first unless you turn the confirmation off.
- Per-feed notifications: each feed's properties can mute its new-article notifications, and feeds show their published description there; Reset Title restores the feed's own title.
- Home is cleaner: feed rows no longer expose a per-feed Refresh action or an accidental full-swipe Refresh. Refresh one feed deliberately from its Feed Properties; the global Refresh All remains in the More menu on iPhone and the toolbar on iPad.
- Reader presentation options (desktop Reading settings): bullet markers on lists, Quote markers on quotations, link targets read after link text, and image alt text, all off by default as on the desktop. Search can be limited to titles.
- New Settings tools: a built-in User Guide, Open Article by URL, Open Media URL, and Site Cookies (import a browser's cookies.txt for sites that need a sign-in). Cmd+1 to Cmd+5 switch library views on a keyboard, and every feed now keeps its published description.

## 0.1.11

- On iPhone, Add Feed and More now sit right at the top of the feed list, under the status bar. 0.1.10 left a blank band above them.

## 0.1.10

- On iPhone, Add Feed and More are now large buttons at the top of the feed list, before the Feeds heading, so VoiceOver reaches them first and they are easier to tap. More holds Refresh All and Settings. iPad keeps them in the sidebar toolbar.

## 0.1.9

- The mini player now starts compact, one row high: the episode title and time, Back, Play or Pause, and Forward. Before, it took about a fifth of an iPhone screen on every view, and more while typing a search. All player controls, at the end of the row, shows every control as before: Stop, speed, chapters, AirPlay, and More player controls. Fewer player controls shrinks it again, and the app remembers the choice. Swiping up or down on the title still seeks, and the two-finger double tap still plays and pauses.
- On iPad and in landscape, articles and the player now stay at a readable width, centered, instead of stretching lines and buttons across the whole screen.
- YouTube videos in the reader now fill the width at 16:9, instead of a fixed short strip.

## 0.1.8

- Fix article actions not following the chosen order. iOS also lists a row's touch swipe actions in the VoiceOver Actions rotor, ahead of the row's own actions. So Delete, Favorite, Mark Read, Play, and Share came first, and most actions were offered twice. While VoiceOver is on, rows now offer only their own actions, in the order from Settings, Article Actions: Open in Browser, Download Media, and Copy Link first by default. Touch swipes are unchanged when VoiceOver is off.
- The same duplicate actions are gone from feeds, the play queue, deleted articles, smart folders, and filter rules.

## 0.1.7

- Feeds now refresh automatically. Settings, Refresh automatically offers Never, every 5, 10, or 30 minutes, every hour, every 2 hours, or every day. The default is every 5 minutes, as on the desktop.
- Automatic refreshes are quiet. They speak only when there are new articles, for example "12 new articles.", instead of announcing every feed.
- When the app is closed, iOS Background App Refresh refreshes on the same schedule. iOS picks the exact time: never sooner than the interval, often later, and not at all if Background App Refresh is off for BlindRSS. New articles raise a notification when Notifications for new articles is on.
- Fix podcasts stopping when the screen locks or you leave the app. No earlier build declared background audio: the setting meant to do it was one Xcode ignores. Background audio and background refresh are now declared in the app's Info.plist.
- Fix Refresh on startup. The setting was saved but never used, so the app did not refresh when it opened.
- Only one Refresh All runs at a time. Pulling to refresh during an automatic refresh says "Refresh already in progress." instead of fetching every feed twice.
- Article actions now start with Open in Browser, then Download Media, then Copy Link. The order can be changed in Settings, Article Actions, with Move Up, Move Down, and Move to Top on each action, dragging in Edit mode, and Reset to Default Order.
- Share is now a VoiceOver action too, matching the touch swipe. Play, Add to Play Queue, and Download Media only appear on articles with audio.

## 0.1.6

- Fix updating and installing from AltStore. AltStore said "The data couldn't be read because it isn't in the correct format", because every BlindRSS build so far was unsigned. Builds are now signed with the owner's certificate, as Accessible IPTV builds are, and a release build fails instead of publishing an unsigned app.
- The equalizer now works on streamed episodes, not only downloads. It matches the desktop: ten bands from 31.25 Hz to 16 kHz, a preamp, gains from -20 to +20 dB, the desktop's built-in presets, and presets you save and delete. Open it from More player controls, Equalizer.
- Skip Silence now works on streamed episodes too, and is on by default as on the desktop. Quiet parts of 0.7 seconds or more play quickly until sound returns. Turn it off under More player controls or in the Equalizer.
- Downloads now play in the mini player with every player control, instead of a separate download player.

## 0.1.5

- The podcast player is now the mini player at the bottom of the screen, with every control of the desktop player. It no longer opens over the app. Controls: a position slider, back and forward by the seek interval, Play or Pause, Stop, speed, chapters, AirPlay, and More player controls.
- Speed goes from 0.5x to 4x like the desktop. Swipe up or down on Playback speed to change it by a tenth. The menu has Faster, Slower, Normal Speed, and presets.
- Chapters: swipe up or down on Chapters to move to the next or previous chapter. The menu adds Open Chapter Link and the chapter list, with the current chapter checked. The progress value names the current chapter.
- More player controls: Volume Up and Volume Down in 5 percent steps, Play Next in Queue, the new Play Previous in Queue, Open Play Queue, and Sleep Timer.
- Double tapping an article with audio now plays it, as activating it does on the desktop. The reader still opens with its notes.
- Stop now saves your position.

## 0.1.4

- Fix Fetch Full Text. It used to strip the tags from the whole web page, so it read menus, footers, cookie notices, and related links. It never picked out the article. It now finds the article the way BlindRSS for Android does, and keeps only its headings and paragraphs.
- Miniflux articles get their full text from your Miniflux server first. The server's extractor also works on sites that block apps.
- Pages are now requested the way Safari requests them. The old app name was blocked by many news sites, and the error page text was shown as the article. When a site refuses, the app now says so, with the HTTP code.
- Pages that are not in UTF-8 now load. Before, they failed with a message saying the feed text was already complete.
- The reader now shows each paragraph and heading as its own VoiceOver item. Swipe moves by paragraph, and the Headings rotor works in articles. Before, the whole article was one item.
- Web punctuation like &#8217; and &rsquo; is now shown as the real character, not read out as code.
- On iPad, choosing another article no longer keeps the previous article's full text.

## 0.1.3

- Fix feeds, Unread, All Articles, and the other library views not opening on iPhone. The sidebar rows were buttons that changed state, but on iPhone the split view only moves to the next screen when its list selection changes, so nothing opened. All Articles was already the default, so tapping it changed nothing at all. Rows now use list selection.
- Fix articles not opening in the reader, for the same reason. Opening an article still marks it read, now without a spoken "Marked as read" each time.
- Choosing a different feed or view now starts with no article open, instead of jumping back to the previous article.

## 0.1.2

- Fix high CPU use that 0.1.1 did not solve. The feed list rebuilt unread counts for the whole library about three times per feed on every update, so a 698-feed account did thousands of full-library passes each time anything changed. Counts are now built once per update.
- Refresh All no longer fetches every Miniflux or Google Reader feed URL directly. Hosted feeds refresh through the account, so a large account is a few requests instead of hundreds, and articles are no longer duplicated by refresh.
- Refresh saves every 25 feeds instead of after each one, and only writes article fields that actually changed, so unchanged articles stop re-rendering the lists.
- The main window no longer loads the whole library just to restore the play queue. The article list filters once per update instead of five times. Feed dates parse with shared formatters, and chapter loading fetches one article instead of the whole table.

## 0.1.1

- Fix Miniflux sync never finishing with large accounts. Sync used to fetch entries feed by feed (698 sequential requests on the reference account). It now uses the global entries endpoint, newest 2,000 entries in pages of 500, with progress announcements.
- Bare server addresses like rss.example.com now get https:// automatically.
- Sync failures are shown and announced instead of failing silently.
- Lower CPU use in Miniflux sync, refresh, and adding feeds: constant-time article lookups instead of linear scans, JSON decoding and feed parsing off the main thread, 8 feeds refreshed at once, and single-pass unread counts in lists. Details in docs/CPU-AUDIT.md.

## 0.1.0

First iOS release. Native SwiftUI port of BlindRSS for desktop.

- RSS, Atom, and JSON Feed subscriptions with categories, stored locally with SwiftData.
- All, Unread, Read, and Favorites views. Mark read and unread, mark all read, favorites, delete with restore snapshots, and per-feed error tracking.
- OPML import and export.
- Podcasting fully supported: enclosures stream or download, Podcasting 2.0 chapters (JSON documents and inline feed chapters), resume playback with the desktop 10-second rewind and last-minute completion rule, a persistent play queue that auto-advances and survives restarts, lock-screen and headphone remote controls, background audio, volume, speed presets (0.5x to 3x), a sleep timer, auto-download with a configurable limit, one combined Search Feeds and Podcasts (Apple Podcasts plus gPodder by name, feed detection and feedsearch for pasted URLs), and Wayback Podcast Archive recovery with batch download.
- Hosted providers: Miniflux, Inoreader, The Old Reader, and BazQux sync in Settings, Online Account.
- Smart Folders, Filter Rules, Deleted Articles with restore, feed properties, article media filter and sorting, copy link.
- Downloads with offline playback, a five-band equalizer player, and silence skipping. Full-text recovery and feed discovery from web page URLs.
- YouTube articles with embedded playback and chapters from description timestamps. AirPlay output picker. Notifications for new articles.
- VoiceOver first: every touch swipe action is duplicated as a VoiceOver action on the same row. Articles offer Read, Mark Read or Unread, Favorite, Play, Add to Play Queue, Open in Browser, and Delete. Feeds offer Open, Refresh, Mark All Read, and Delete.
- Rotors for Headings, Unread, Favorites, With Audio, and Chapters. Magic Tap toggles playback anywhere. Player progress and speed are adjustable by VoiceOver swipe.
- Refresh, deletion, and playback changes are announced to VoiceOver.
