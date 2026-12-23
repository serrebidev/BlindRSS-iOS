// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// Complete discussion threads (issue #5), ported from the desktop
/// reference (core/forum_sources.py and the Reddit/Lemmy thread code in
/// core/article_extractor.py, core/groups_io.py). Direct public links
/// from feeds or the open-URL flow are recognized per source, fetched
/// with plain unauthenticated HTTPS (no cookies ever sent), and parsed
/// into attributed posts and nested replies. Parent ID and depth stay
/// attached to every comment through the pipeline so the reader can
/// announce position and offer "jump to parent comment". A deleted or
/// removed comment whose replies remain renders as a short placeholder
/// in place; its replies keep their depth and position.
///
/// Any source that cannot be recognized or read returns nil here, and
/// the caller keeps the ordinary article extraction (see
/// ArticleReaderView and OpenArticleByURLView), exactly as on desktop.
enum ForumService {
    /// Hard bounds for every source. The fetch loops stop at these
    /// caps and the thread is flagged truncated so the reader can say
    /// so out loud instead of silently dropping the tail.
    static let maxComments = 500
    static let maxLemmyPages = 10
    static let lemmyPageSize = 50
    static let maxRedditMoreRequests = 20
    static let redditMoreBatchSize = 100
    static let maxDiscourseBatches = 5
    static let discourseBatchSize = 100
    static let maxHTMLPages = 10

    struct ThreadLine: Equatable, Sendable {
        var author: String
        var text: String
        /// 0 for top-level comments; grows with nesting.
        var depth: Int
        /// Source-native comment ID (bare, no t1_ prefix). Empty when
        /// the source gives no stable ID; the reader then keys by index.
        var id: String = ""
        /// Bare ID of the parent comment; empty for top-level comments
        /// and for flat sources (Groups.io, Google) that carry no
        /// reply structure.
        var parentID: String = ""
        /// Deleted or removed comment kept as a placeholder so its
        /// replies stay in place.
        var isDeleted: Bool = false
    }

    struct Thread: Equatable, Sendable {
        var title: String
        var body: String
        var comments: [ThreadLine]
        /// True when a page, item, or request cap cut the thread short.
        var truncated: Bool = false
        /// Human-readable source name, e.g. "Reddit".
        var sourceLabel: String = ""
        /// Author of the opening post, when the source reports it.
        var author: String = ""
    }

    /// Spoken when a cap cut a thread short, so the truncation is
    /// audible rather than silent.
    static var truncatedNote: String {
        "This discussion is truncated at \(maxComments) comments. Later comments are not shown."
    }

    // MARK: - Recognition

    enum DiscussionTarget: Equatable {
        case reddit(subreddit: String, postID: String)
        case lemmy(base: String, id: String)
        case discourse(origin: String, topicID: Int)
        case groupsIO(host: String, group: String, topicID: Int?, messageID: Int?)
        case googleGroups(canonicalURL: String)
        case googleSupport(urlString: String)

        var sourceLabel: String {
            switch self {
            case .reddit: return "Reddit"
            case .lemmy: return "Lemmy"
            case .discourse: return "Discourse"
            case .groupsIO: return "Groups.io"
            case .googleGroups: return "Google Groups"
            case .googleSupport: return "Google Help Community"
            }
        }
    }

    static func isDiscussionURL(_ urlString: String) -> Bool {
        recognize(urlString) != nil
    }

    /// Recognizes a direct public discussion link the way the desktop
    /// dispatch does. Lemmy and Discourse are decentralized or
    /// any-host candidates: recognition only earns a fetch attempt,
    /// and the fetch must validate (post_view / post_stream) before
    /// anything is treated as a thread.
    static func recognize(_ urlString: String) -> DiscussionTarget? {
        guard let url = URL(string: urlString),
              let host = url.host?.lowercased(),
              url.scheme == "http" || url.scheme == "https" else { return nil }
        let scheme = url.scheme ?? "https"
        let parts = url.path.split(separator: "/").map(String.init)

        // Reddit: /r/<sub>/comments/<post>[/<slug>[/<comment>]]
        if host == "reddit.com" || host.hasSuffix(".reddit.com"),
           parts.count >= 4, parts[0] == "r", parts[2] == "comments",
           (2...21).contains(parts[1].count),
           parts[1].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" }),
           !parts[3].isEmpty, parts[3].allSatisfy({ $0.isLetter || $0.isNumber }) {
            return .reddit(subreddit: parts[1], postID: parts[3])
        }

        // Google Groups thread (current and legacy hash forms).
        if host == "groups.google.com",
           let canonical = googleGroupsCanonical(from: url) {
            return .googleGroups(canonicalURL: canonical)
        }

        // Google Help Community: support.google.com/<product>/thread/<id>
        if host == "support.google.com",
           parts.count >= 3, parts[1] == "thread", !parts[2].isEmpty,
           parts[2].allSatisfy(\.isNumber) {
            return .googleSupport(urlString: urlString)
        }

        // Groups.io topic or single-message permalink.
        if host == "groups.io" || host.hasSuffix(".groups.io"),
           parts.count >= 4, parts[0] == "g" {
            if parts[2] == "topic" {
                let topicPart = parts.last ?? ""
                if !topicPart.isEmpty, topicPart.allSatisfy(\.isNumber),
                   let topicID = Int(topicPart) {
                    return .groupsIO(host: host, group: parts[1], topicID: topicID, messageID: nil)
                }
            }
            if parts[2] == "message", parts.count == 4,
               !parts[3].isEmpty, parts[3].allSatisfy(\.isNumber),
               let messageID = Int(parts[3]) {
                return .groupsIO(host: host, group: parts[1], topicID: nil, messageID: messageID)
            }
        }

        // Discourse: /t/<topic id> or /t/<slug>/<topic id>[/<post number>]
        if let topicID = discourseTopicID(pathParts: parts) {
            let port = url.port.map { ":\($0)" } ?? ""
            return .discourse(origin: "\(scheme)://\(host)\(port)", topicID: topicID)
        }

        // Lemmy: /post/<id> on any instance (legacy helper below).
        if let lemmy = lemmyPost(from: urlString) {
            return .lemmy(base: lemmy.base, id: lemmy.id)
        }
        return nil
    }

    /// Discourse topic ID from path components, mirroring the desktop
    /// `^/t/(?:[^/]+/)?<id>(/<post number>)?/?$` route.
    static func discourseTopicID(pathParts parts: [String]) -> Int? {
        guard parts.first == "t" else { return nil }
        if parts.count == 2, !parts[1].isEmpty, parts[1].allSatisfy(\.isNumber) {
            return Int(parts[1])
        }
        if parts.count == 3, !parts[2].isEmpty, parts[2].allSatisfy(\.isNumber),
           parts[2] != parts[1] || !parts[1].allSatisfy(\.isNumber) {
            // /t/<slug>/<id>: the ID is the third component (also the
            // /t/<id>/<post number> form, where desktop takes the
            // second component; either number routes to the topic
            // JSON, and validation there decides).
            return Int(parts[2]) ?? Int(parts[1])
        }
        if parts.count == 4, !parts[2].isEmpty, parts[2].allSatisfy(\.isNumber) {
            return Int(parts[2])
        }
        return nil
    }

    /// Canonical Google Groups thread URL, or nil for a group landing
    /// page (a subscription, not a thread) and for anything else.
    /// Port of normalize_google_groups_url restricted to threads.
    static func googleGroupsCanonical(from url: URL) -> String? {
        let groupNameOK: (String) -> Bool = { name in
            !name.isEmpty && name.allSatisfy { $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." || $0 == "-" }
        }
        // Legacy hash forms: #!topic/<group>/<conversation>
        if let fragment = url.fragment, !fragment.isEmpty {
            let decoded = fragment.removingPercentEncoding ?? fragment
            let bits = decoded.split(separator: "/").map(String.init)
            if bits.count == 3, bits[0] == "!topic", groupNameOK(bits[1]),
               !bits[2].isEmpty, bits[2].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
                return "https://groups.google.com/g/\(bits[1])/c/\(bits[2])"
            }
            // Other fragments are ordinary anchors; fall through to
            // the path check below.
        }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count >= 4, parts[0] == "g", parts[2] == "c" else { return nil }
        let group = (parts[1].removingPercentEncoding ?? parts[1])
        guard groupNameOK(group) else { return nil }
        let conversation = parts[3]
        guard !conversation.isEmpty,
              conversation.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) else { return nil }
        var canonical = "https://groups.google.com/g/\(group)/c/\(conversation)"
        if parts.count >= 6, parts[4] == "m", !parts[5].isEmpty,
           parts[5].allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "-" }) {
            canonical += "/m/\(parts[5])"
        }
        return canonical
    }

    /// A Lemmy post URL is /post/<id> on any Lemmy instance. Returns the
    /// instance base URL and the post id.
    static func lemmyPost(from urlString: String) -> (base: String, id: String)? {
        guard let url = URL(string: urlString), let host = url.host,
              url.scheme == "http" || url.scheme == "https" else { return nil }
        let parts = url.path.split(separator: "/").map(String.init)
        guard parts.count == 2, parts[0] == "post", !parts[1].isEmpty,
              parts[1].allSatisfy(\.isNumber) else { return nil }
        let port = url.port.map { ":\($0)" } ?? ""
        return ("\(url.scheme ?? "https")://\(host)\(port)", parts[1])
    }

    /// Depth of a Lemmy comment from its path ("0.123.456"): the first
    /// component is the root marker, so a top-level comment has depth 0.
    static func depth(ofPath path: String) -> Int {
        max(0, path.split(separator: ".").count - 2)
    }

    /// Parent comment ID from a Lemmy path: the component before the
    /// comment's own ID, or empty at the top level.
    static func parentID(ofPath path: String) -> String {
        let bits = path.split(separator: ".").map(String.init)
        guard bits.count >= 3 else { return "" }
        return bits[bits.count - 2]
    }

    // MARK: - Shared helpers

    /// String form of a JSON value used as an ID (number or string).
    static func idString(_ value: Any?) -> String {
        if let string = value as? String { return string }
        if let number = value as? NSNumber { return number.stringValue }
        if let int = value as? Int { return String(int) }
        return ""
    }

    static func jsonObject(_ data: Data) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    /// The comment with this ID, when the source carried IDs.
    static func comment(withID id: String, in thread: Thread) -> ThreadLine? {
        guard !id.isEmpty else { return nil }
        return thread.comments.first { $0.id == id }
    }

    /// The parent comment of a comment, by its retained parent ID.
    static func parent(of comment: ThreadLine, in thread: Thread) -> ThreadLine? {
        Self.comment(withID: comment.parentID, in: thread)
    }

    /// Every ancestor of a comment, nearest parent first. Cycle-safe:
    /// a malformed parent loop ends the walk instead of spinning.
    static func ancestors(of comment: ThreadLine, in thread: Thread) -> [ThreadLine] {
        var chain: [ThreadLine] = []
        var seen: Set<String> = [comment.id]
        var current = comment
        while let next = parent(of: current, in: thread),
              !seen.contains(next.id) {
            seen.insert(next.id)
            chain.append(next)
            current = next
        }
        return chain
    }

    /// The one spoken label every comment carries. Depth is announced
    /// on EVERY comment — the predictable choice from the issue
    /// discussion — so sequential VoiceOver reading never has to guess
    /// whether a reply is top-level or nested deep under a thread.
    /// Deleted comments keep their place with a short placeholder
    /// sentence; when the parent is loaded, its author is named so a
    /// reply deep in a busy thread keeps its context.
    static func spokenLabel(for comment: ThreadLine, in thread: Thread) -> String {
        let level = comment.depth > 0 ? "Reply, level \(comment.depth), " : "Comment, "
        var label: String
        if comment.isDeleted {
            label = "\(level)\(comment.text) by \(comment.author). Its replies below stay in place."
        } else {
            label = "\(level)\(comment.author): \(comment.text)"
        }
        if let parent = parent(of: comment, in: thread) {
            label += " Reply to a comment by \(parent.author)."
        }
        return label
    }

    /// Reader lines: the post body first (when the feed itself did not
    /// carry it), then each comment, indented by depth so VoiceOver
    /// users hear the thread structure in the spoken prefix.
    static func lines(for thread: Thread) -> [String] {
        var lines: [String] = []
        let body = thread.body.trimmingCharacters(in: .whitespacesAndNewlines)
        if !body.isEmpty { lines.append(body) }
        for comment in thread.comments {
            let indent = comment.depth > 0 ? String(repeating: "  ", count: comment.depth) : ""
            let level = comment.depth > 0 ? "Reply, level \(comment.depth), " : "Comment, "
            lines.append("\(indent)\(level)\(comment.author): \(comment.text)")
        }
        if thread.truncated { lines.append(truncatedNote) }
        return lines
    }

    /// The thread as reader blocks for the open-URL flow: title as a
    /// heading, body paragraphs, one block per comment carrying the
    /// same spoken label the reader view announces, and the spoken
    /// truncation note last when a cap cut the thread.
    static func readerBlocks(for thread: Thread) -> [ReaderBlock] {
        var blocks: [ReaderBlock] = []
        if !thread.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            blocks.append(ReaderBlock(isHeading: true, text: thread.title))
        }
        for paragraph in thread.body.components(separatedBy: "\n\n") {
            let text = paragraph.trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { blocks.append(ReaderBlock(isHeading: false, text: text)) }
        }
        for comment in thread.comments {
            blocks.append(ReaderBlock(isHeading: false, text: spokenLabel(for: comment, in: thread)))
        }
        if thread.truncated {
            blocks.append(ReaderBlock(isHeading: false, text: truncatedNote))
        }
        return blocks
    }

    /// Depth-first reading order rebuilt from parent IDs (used after
    /// Reddit `morechildren` expansion, whose flat response would
    /// otherwise scatter replies away from their parents). Encounter
    /// order is preserved within each parent; orphans keep their
    /// recorded depth and follow in encounter order.
    static func orderedByParent(_ comments: [ThreadLine]) -> [ThreadLine] {
        var children: [String: [Int]] = [:]
        for (index, comment) in comments.enumerated() {
            children[comment.parentID, default: []].append(index)
        }
        var ordered: [ThreadLine] = []
        var emitted: Set<Int> = []
        func emit(parentID: String, depth: Int) {
            for index in children[parentID] ?? [] where !emitted.contains(index) {
                emitted.insert(index)
                var placed = comments[index]
                placed.depth = depth
                ordered.append(placed)
                if !placed.id.isEmpty { emit(parentID: placed.id, depth: depth + 1) }
            }
        }
        emit(parentID: "", depth: 0)
        for (index, comment) in comments.enumerated() where !emitted.contains(index) {
            emitted.insert(index)
            ordered.append(comment)
        }
        return ordered
    }

    // MARK: - Lemmy (API v3 page numbers, v4 page_cursor)

    /// Parses the Lemmy post response into the post's title and body.
    static func parsePost(_ data: Data) -> (title: String, body: String)? {
        guard let root = jsonObject(data),
              let view = root["post_view"] as? [String: Any],
              let post = view["post"] as? [String: Any] else { return nil }
        let title = post["name"] as? String ?? ""
        var body = post["body"] as? String ?? ""
        if body.isEmpty, let link = post["url"] as? String, !link.isEmpty {
            body = link
        }
        return (title, body)
    }

    /// Post author display name from a parsed post response, when present.
    static func parsePostAuthor(_ data: Data) -> String {
        guard let root = jsonObject(data),
              let view = root["post_view"] as? [String: Any],
              let creator = view["creator"] as? [String: Any] else { return "" }
        return creator["display_name"] as? String ?? creator["name"] as? String ?? ""
    }

    /// Parses one Lemmy comment/list page. Removed and deleted
    /// comments keep a placeholder line (text unchanged from the
    /// original parser) with isDeleted set, so replies underneath
    /// keep their place and depth in the reader.
    static func parseComments(_ data: Data) -> [ThreadLine] {
        guard let root = jsonObject(data),
              let comments = root["comments"] as? [[String: Any]] else { return [] }
        return comments.compactMap { item in
            guard let comment = item["comment"] as? [String: Any] else { return nil }
            let creator = item["creator"] as? [String: Any]
            let author = creator?["display_name"] as? String
                ?? creator?["name"] as? String ?? "unknown"
            var text = comment["content"] as? String ?? ""
            var deleted = false
            if (comment["deleted"] as? Bool) == true { text = "[deleted]"; deleted = true }
            if (comment["removed"] as? Bool) == true { text = "[removed]"; deleted = true }
            guard !text.isEmpty else { return nil }
            let path = comment["path"] as? String ?? "0"
            return ThreadLine(author: author, text: text,
                              depth: depth(ofPath: path),
                              id: idString(comment["id"]),
                              parentID: parentID(ofPath: path),
                              isDeleted: deleted)
        }
    }

    /// Merges one Lemmy page into the accumulated comments, dropping
    /// IDs already seen and stopping at the comment cap. Returns the
    /// merged list and how many genuinely new comments arrived (the
    /// pagination loop stops when a page adds none).
    static func mergeLemmyPage(_ existing: [ThreadLine], _ page: [ThreadLine],
                               cap: Int? = nil) -> (merged: [ThreadLine], added: Int) {
        let cap = cap ?? maxComments
        var seen = Set(existing.map(\.id).filter { !$0.isEmpty })
        var merged = existing
        var added = 0
        for comment in page {
            guard merged.count < cap else { break }
            if !comment.id.isEmpty {
                guard !seen.contains(comment.id) else { continue }
                seen.insert(comment.id)
            }
            merged.append(comment)
            added += 1
        }
        return (merged, added)
    }

    /// Fetches a Lemmy post and its comments. Kept from the original
    /// reader; now paginated (v3 then v4, bounded) through the shared
    /// Lemmy fetch below.
    static func thread(base: String, postID: String) async -> Thread? {
        await lemmyThread(base: base, postID: postID)
    }

    static func lemmyThread(base: String, postID: String) async -> Thread? {
        await lemmyThread(base: base, postID: postID, fetch: { url in await data(from: url) })
    }

    /// Lemmy fetch with an injectable fetcher (tests drive the
    /// pagination bounds without network). Tries API v3 first (page
    /// numbers), then v4 (page_cursor), as on desktop; a version whose
    /// post or first comment page does not validate falls through to
    /// the next, and a later-page failure keeps the partial thread.
    static func lemmyThread(base: String, postID: String,
                            fetch: (URL) async -> Data?) async -> Thread? {
        for version in [3, 4] {
            if let thread = await lemmyThread(base: base, postID: postID,
                                              version: version, fetch: fetch) {
                return thread
            }
        }
        return nil
    }

    private static func lemmyThread(base: String, postID: String, version: Int,
                                    fetch: (URL) async -> Data?) async -> Thread? {
        let root = "\(base)/api/v\(version)"
        guard let postURL = makeURL("\(root)/post", query: [("id", postID)]) else { return nil }
        guard let postData = await fetch(postURL), let post = parsePost(postData) else { return nil }
        let author = parsePostAuthor(postData)

        var comments: [ThreadLine] = []
        var cursor = ""
        var truncated = false
        for page in 1...maxLemmyPages {
            var query: [(String, String)] = [
                ("post_id", postID), ("sort", "Old"),
                ("max_depth", "999"), ("limit", String(lemmyPageSize)),
            ]
            if version >= 4 {
                if !cursor.isEmpty { query.append(("page_cursor", cursor)) }
            } else {
                query.append(("page", String(page)))
            }
            guard let commentsURL = makeURL("\(root)/comment/list", query: query),
                  let pageData = await fetch(commentsURL) else {
                if page == 1 { return nil }
                truncated = true
                break
            }
            let pageComments = parseComments(pageData)
            if pageComments.isEmpty, page == 1,
               jsonObject(pageData)?["comments"] == nil { return nil }
            if pageComments.isEmpty, page > 1,
               jsonObject(pageData)?["comments"] == nil {
                // A later page that no longer parses as a comment list
                // is a failed page, not the end of the thread: what is
                // already fetched is partial (desktop/Android parity).
                truncated = true
                break
            }
            let result = mergeLemmyPage(comments, pageComments)
            comments = result.merged
            if comments.count >= maxComments { truncated = true; break }
            if pageComments.isEmpty || result.added == 0 { break }
            if version >= 4 {
                let next = jsonObject(pageData)?["next_page"] as? String ?? ""
                if next.isEmpty || next == cursor { break }
                cursor = next
                if page == maxLemmyPages { truncated = true }
            } else if pageComments.count < lemmyPageSize {
                break
            } else if page == maxLemmyPages {
                truncated = true
            }
        }
        return Thread(title: post.title, body: post.body, comments: comments,
                      truncated: truncated, sourceLabel: "Lemmy", author: author)
    }

    // MARK: - Reddit (.json, bounded morechildren, RSS fallback)

    /// Collector for one Reddit thread expansion: walks nested t1
    /// nodes depth-first, queues `more` children for bounded
    /// morechildren requests, and notes continue-this-thread parents.
    final class RedditCollector {
        var comments: [ThreadLine] = []
        var seenNames: Set<String> = []
        var pendingIDs: [String] = []
        var queuedIDs: Set<String> = []
        var pendingContinue: [String] = []
        var queuedContinue: Set<String> = []
        let postBareID: String
        init(postBareID: String) { self.postBareID = postBareID }

        func queueMore(_ data: [String: Any]) {
            let childIDs = (data["children"] as? [Any])?.map { idString($0) } ?? []
            let parentRaw = data["parent_id"] as? String ?? ""
            if idString(data["id"]) == "_" || childIDs.contains("_") {
                let parentBare = bareID(parentRaw)
                if !parentBare.isEmpty, parentBare != postBareID,
                   !queuedContinue.contains(parentBare) {
                    queuedContinue.insert(parentBare)
                    pendingContinue.append(parentBare)
                }
            }
            for childID in childIDs where childID != "_" && !childID.isEmpty {
                let name = "t1_\(childID)"
                if !queuedIDs.contains(childID), !seenNames.contains(name) {
                    queuedIDs.insert(childID)
                    pendingIDs.append(childID)
                }
            }
        }

        func visit(_ node: Any, depth: Int) {
            guard comments.count < maxComments,
                  let dict = node as? [String: Any],
                  let data = dict["data"] as? [String: Any] else { return }
            switch dict["kind"] as? String {
            case "more":
                queueMore(data)
            case "t1":
                let bare = idString(data["id"])
                let name = data["name"] as? String ?? (bare.isEmpty ? "" : "t1_\(bare)")
                guard !name.isEmpty else { return }
                if !seenNames.contains(name) {
                    seenNames.insert(name)
                    comments.append(redditLine(from: data, depth: depth))
                }
                if let replies = data["replies"] as? [String: Any],
                   let children = (replies["data"] as? [String: Any])?["children"] as? [Any] {
                    for child in children { visit(child, depth: depth + 1) }
                }
            default:
                return
            }
        }
    }

    /// Bare Reddit ID: strips the t1_/t3_ kind prefix.
    static func bareID(_ fullName: String) -> String {
        if fullName.hasPrefix("t1_") { return String(fullName.dropFirst(3)) }
        if fullName.hasPrefix("t3_") { return String(fullName.dropFirst(3)) }
        return fullName
    }

    /// Comment text from Reddit body_html (entity-escaped legacy form
    /// tolerated), falling back to the plain body field.
    static func redditText(from data: [String: Any]) -> String {
        var fragment = (data["body_html"] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        if fragment.hasPrefix("&lt;") { fragment = HTMLText.decodeEntities(fragment) }
        if !fragment.isEmpty {
            return HTMLText.plainText(from: fragment)
                .split(separator: "\n").map(String.init)
                .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                .joined(separator: "\n")
        }
        return data["body"] as? String ?? ""
    }

    static func redditLine(from data: [String: Any], depth: Int) -> ThreadLine {
        let author = (data["author"] as? String ?? "").trimmingCharacters(in: .whitespaces)
        var text = redditText(from: data)
        var deleted = false
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if author == "[deleted]" || trimmed == "[deleted]" || trimmed == "[removed]" {
            text = author == "[deleted]" && trimmed.isEmpty ? "[deleted]" : trimmed
            deleted = true
        }
        let parentRaw = data["parent_id"] as? String ?? ""
        let parentBare = bareID(parentRaw)
        return ThreadLine(author: author.isEmpty ? "[deleted]" : author,
                          text: text.isEmpty ? "[deleted]" : text,
                          depth: depth,
                          id: idString(data["id"]),
                          parentID: parentBare,
                          isDeleted: deleted)
    }

    struct RedditParse {
        var thread: Thread
        var pendingIDs: [String]
        var pendingContinue: [String]
        var linkID: String
    }

    /// Parses the two-listing Reddit thread payload
    /// (submission + comments) into a Thread plus the IDs still
    /// hiding behind `more` nodes. Parent IDs pointing at the
    /// submission itself become top-level ("").
    static func parseRedditThread(_ data: Data) -> RedditParse? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              root.count >= 2,
              let postListing = root[0] as? [String: Any],
              let postChildren = (postListing["data"] as? [String: Any])?["children"] as? [Any],
              let postNode = postChildren.first(where: { (($0 as? [String: Any])?["kind"] as? String) == "t3" }),
              let post = (postNode as? [String: Any])?["data"] as? [String: Any],
              let commentListing = root[1] as? [String: Any],
              let commentChildren = (commentListing["data"] as? [String: Any])?["children"] as? [Any]
        else { return nil }
        let postBareID = idString(post["id"])
        let linkID = post["name"] as? String ?? (postBareID.isEmpty ? "" : "t3_\(postBareID)")
        let collector = RedditCollector(postBareID: postBareID)
        for child in commentChildren { collector.visit(child, depth: 0) }
        // Top-level parent_id is the submission (t3_…): normalize to "".
        var comments = collector.comments.map { line -> ThreadLine in
            var line = line
            if line.parentID == postBareID { line.parentID = "" }
            return line
        }
        comments = orderedByParent(comments)
        var bodyHTML = (post["selftext_html"] as? String ?? "")
        if bodyHTML.hasPrefix("&lt;") { bodyHTML = HTMLText.decodeEntities(bodyHTML) }
        var body = bodyHTML.isEmpty ? (post["selftext"] as? String ?? "")
            : HTMLText.plainText(from: bodyHTML)
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
           let link = post["url_overridden_by_dest"] as? String, !link.isEmpty,
           let permalink = post["permalink"] as? String, !permalink.isEmpty,
           link != permalink && !link.hasSuffix(permalink) {
            body = link
        }
        let thread = Thread(title: post["title"] as? String ?? "Reddit thread",
                            body: body, comments: comments,
                            truncated: !collector.pendingIDs.isEmpty || !collector.pendingContinue.isEmpty,
                            sourceLabel: "Reddit",
                            author: post["author"] as? String ?? "")
        return RedditParse(thread: thread, pendingIDs: collector.pendingIDs,
                           pendingContinue: collector.pendingContinue, linkID: linkID)
    }

    /// Folds morechildren `things` into a collector visit. Each thing
    /// carries its own depth in the payload, used when nested replies
    /// are delivered as separate top-level things.
    static func visitRedditThings(_ things: [Any], into collector: RedditCollector) {
        for thing in things {
            let depth = ((thing as? [String: Any])?["data"] as? [String: Any])?["depth"] as? Int ?? 0
            collector.visit(thing, depth: depth)
        }
    }

    static func redditThread(subreddit: String, postID: String) async -> Thread? {
        await redditThread(subreddit: subreddit, postID: postID,
                           fetch: { url in await data(from: url, accept: "application/json") })
    }

    /// Reddit fetch with injectable fetcher: one .json request, then
    /// bounded morechildren batches (and continue-this-thread roots)
    /// until nothing is pending or a cap stops the expansion. When
    /// Reddit refuses unauthenticated JSON (its post-2026 posture),
    /// falls back to the comments RSS feed, flat like desktop's.
    static func redditThread(subreddit: String, postID: String,
                             fetch: (URL) async -> Data?) async -> Thread? {
        let base = "https://www.reddit.com/r/\(subreddit)/comments/\(postID)"
        let query: [(String, String)] = [("raw_json", "1"), ("limit", "500"),
                                         ("depth", "10"), ("sort", "confidence")]
        guard let url = makeURL("\(base).json", query: query),
              let data = await fetch(url),
              let parsed = parseRedditThread(data) else {
            return await redditRSSThread(subreddit: subreddit, postID: postID, fetch: fetch)
        }
        let collector = RedditCollector(postBareID: postID)
        collector.comments = parsed.thread.comments
        collector.pendingIDs = parsed.pendingIDs
        collector.queuedIDs = Set(parsed.pendingIDs)
        collector.pendingContinue = parsed.pendingContinue
        collector.queuedContinue = Set(parsed.pendingContinue)
        collector.seenNames = Set(parsed.thread.comments.map { "t1_\($0.id)" })

        var requests = 0
        var requested: Set<String> = []
        // A morechildren batch or continuation that fails to load loses
        // comments the initial parse already counted as pending; the
        // pending queues no longer show them once attempted, so the
        // failure is recorded here and folded into truncated below.
        var expansionFailed = false
        while (!collector.pendingIDs.isEmpty || !collector.pendingContinue.isEmpty),
              requests < maxRedditMoreRequests,
              collector.comments.count < maxComments {
            if collector.pendingIDs.isEmpty {
                let parent = collector.pendingContinue.removeFirst()
                requests += 1
                guard let contURL = makeURL("\(base)/_/\(parent).json", query: query),
                      let contData = await fetch(contURL),
                      let contParsed = parseRedditThread(contData) else { expansionFailed = true; continue }
                // Fold the continuation subtree in through a temp
                // collector walk of its comments is lossy (depths are
                // already set), so append unseen lines directly.
                for line in contParsed.thread.comments
                where !collector.seenNames.contains("t1_\(line.id)") {
                    collector.seenNames.insert("t1_\(line.id)")
                    collector.comments.append(line)
                }
                collector.pendingIDs.append(contentsOf: contParsed.pendingIDs.filter {
                    !collector.queuedIDs.contains($0) })
                collector.queuedIDs.formUnion(contParsed.pendingIDs)
                continue
            }
            var batch: [String] = []
            while !collector.pendingIDs.isEmpty, batch.count < redditMoreBatchSize {
                let childID = collector.pendingIDs.removeFirst()
                if requested.contains(childID) { continue }
                requested.insert(childID)
                batch.append(childID)
            }
            if batch.isEmpty { continue }
            requests += 1
            guard let moreURL = makeURL("https://www.reddit.com/api/morechildren.json",
                                        query: [("api_type", "json"), ("link_id", parsed.linkID),
                                                ("children", batch.joined(separator: ",")),
                                                ("limit_children", "false"), ("sort", "confidence"),
                                                ("raw_json", "1")]),
                  let moreData = await fetch(moreURL),
                  let moreRoot = jsonObject(moreData),
                  let things = ((moreRoot["json"] as? [String: Any])?["data"] as? [String: Any])?["things"] as? [Any]
            else { expansionFailed = true; break }
            visitRedditThings(things, into: collector)
        }
        var comments = collector.comments.map { line -> ThreadLine in
            var line = line
            if line.parentID == postID { line.parentID = "" }
            return line
        }
        comments = orderedByParent(comments)
        var thread = parsed.thread
        thread.comments = comments
        thread.truncated = !collector.pendingIDs.isEmpty || !collector.pendingContinue.isEmpty
            || expansionFailed || comments.count >= maxComments
        return thread
    }

    /// Flat RSS fallback for when Reddit refuses the JSON endpoint.
    /// Entries carry no parent or depth, so replies read in feed
    /// order at level 0 — the same limit as the desktop fallback.
    static func redditRSSThread(subreddit: String, postID: String,
                                fetch: (URL) async -> Data?) async -> Thread? {
        let rssString = "https://www.reddit.com/r/\(subreddit)/comments/\(postID)/.rss?limit=500"
        guard let url = URL(string: rssString), let data = await fetch(url),
              let feed = try? FeedParser.parse(data: data, sourceURL: url),
              !feed.entries.isEmpty else { return nil }
        var seen: Set<String> = []
        var comments: [ThreadLine] = []
        for entry in feed.entries {
            let identity = entry.guid.isEmpty ? entry.link : entry.guid
            if !identity.isEmpty {
                guard !seen.contains(identity) else { continue }
                seen.insert(identity)
            }
            let html = !entry.contentHTML.isEmpty ? entry.contentHTML : (entry.summaryHTML ?? "")
            let text = HTMLText.plainText(from: html)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            comments.append(ThreadLine(
                author: entry.author.isEmpty ? "[deleted]" : entry.author,
                text: text, depth: 0, id: identity))
            if comments.count >= maxComments { break }
        }
        guard !comments.isEmpty else { return nil }
        return Thread(title: feed.title.isEmpty ? "Reddit thread" : feed.title,
                      body: "", comments: comments,
                      truncated: comments.count >= maxComments,
                      sourceLabel: "Reddit", author: comments.first?.author ?? "")
    }

    // MARK: - Discourse (/t/<id>.json + posts.json batches)

    struct DiscoursePost: Equatable {
        var id: String
        var number: Int
        var author: String
        var cookedHTML: String
        var replyToNumber: Int
    }

    static func parseDiscoursePosts(_ data: Data) -> (title: String, posts: [DiscoursePost], streamIDs: [String])? {
        guard let root = jsonObject(data) else { return nil }
        let stream = root["post_stream"] as? [String: Any]
        // posts.json batches answer with post_stream.posts on most
        // instances and a bare posts list on others (desktop accepts
        // both); the topic payload always carries post_stream.
        let rawPosts = (stream?["posts"] as? [[String: Any]])
            ?? (root["posts"] as? [[String: Any]])
        guard let rawPosts else { return nil }
        let title = root["title"] as? String ?? ""
        let streamIDs = (stream?["stream"] as? [Any])?.map { idString($0) } ?? []
        var posts: [DiscoursePost] = []
        for raw in rawPosts {
            let username = (raw["username"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let display = (raw["name"] as? String ?? "").trimmingCharacters(in: .whitespaces)
            let author = !display.isEmpty ? display : (username.isEmpty ? "Unknown author" : "@\(username)")
            posts.append(DiscoursePost(
                id: idString(raw["id"]),
                number: (raw["post_number"] as? NSNumber)?.intValue ?? 0,
                author: author,
                cookedHTML: raw["cooked"] as? String ?? "",
                replyToNumber: (raw["reply_to_post_number"] as? NSNumber)?.intValue ?? 0))
        }
        return (title, posts, streamIDs)
    }

    /// Builds a thread from Discourse posts: post 1 is the opening
    /// body, the rest are comments in post-number order with depth
    /// derived from the reply_to chain (cycle-safe, unknown parents
    /// at level 0) so jump-to-parent has a real chain to walk.
    static func discourseThread(title: String, posts: [DiscoursePost],
                                truncated: Bool = false) -> Thread? {
        let sorted = posts.sorted { $0.number < $1.number }
        guard let first = sorted.first else { return nil }
        let idByNumber: [Int: String] = Dictionary(uniqueKeysWithValues: sorted.map { ($0.number, $0.id) })
        func depth(of post: DiscoursePost) -> Int {
            var depth = 0
            var seen: Set<Int> = [post.number]
            var parentNumber = post.replyToNumber
            while parentNumber > 0, let parentID = idByNumber[parentNumber],
               !parentID.isEmpty, !seen.contains(parentNumber), depth < 64 {
                seen.insert(parentNumber)
                depth += 1
                parentNumber = sorted.first(where: { $0.number == parentNumber })?.replyToNumber ?? 0
            }
            return depth
        }
        var comments: [ThreadLine] = []
        for post in sorted.dropFirst() {
            let text = HTMLText.plainText(from: post.cookedHTML)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            comments.append(ThreadLine(
                author: post.author, text: text, depth: depth(of: post),
                id: post.id,
                parentID: post.replyToNumber > 0 ? (idByNumber[post.replyToNumber] ?? "") : ""))
            if comments.count >= maxComments { break }
        }
        return Thread(title: title.isEmpty ? "Discourse topic" : title,
                      body: HTMLText.plainText(from: first.cookedHTML)
                          .trimmingCharacters(in: .whitespacesAndNewlines),
                      comments: comments,
                      truncated: truncated || comments.count >= maxComments,
                      sourceLabel: "Discourse", author: first.author)
    }

    static func discourseThread(origin: String, topicID: Int) async -> Thread? {
        await discourseThread(origin: origin, topicID: topicID,
                              fetch: { url in await data(from: url, accept: "application/json") })
    }

    /// Discourse fetch: the topic JSON must validate as a topic
    /// (post_stream with posts) or the candidate URL falls back to
    /// ordinary extraction. Remaining stream IDs are fetched in
    /// bounded posts.json batches.
    static func discourseThread(origin: String, topicID: Int,
                                fetch: (URL) async -> Data?) async -> Thread? {
        guard let firstURL = makeURL("\(origin)/t/\(topicID).json", query: [("print", "true")]),
              let firstData = await fetch(firstURL),
              jsonObject(firstData)?["post_stream"] != nil,
              let first = parseDiscoursePosts(firstData) else { return nil }
        var posts = first.posts
        var seen = Set(posts.map(\.id).filter { !$0.isEmpty })
        let wanted = first.streamIDs.filter { !seen.contains($0) }
        var truncated = false
        var batches = 0
        var offset = 0
        while offset < wanted.count {
            guard batches < maxDiscourseBatches, posts.count < maxComments else {
                truncated = true
                break
            }
            let batch = Array(wanted[offset..<min(offset + discourseBatchSize, wanted.count)])
            batches += 1
            offset += batch.count
            guard let batchURL = makeURL("\(origin)/t/\(topicID)/posts.json",
                                         query: batch.map { ("post_ids[]", $0) }),
                  let batchData = await fetch(batchURL),
                  let parsedBatch = parseDiscoursePosts(batchData) else { break }
            for post in parsedBatch.posts where !post.id.isEmpty && !seen.contains(post.id) {
                seen.insert(post.id)
                posts.append(post)
            }
            if offset < wanted.count, batches >= maxDiscourseBatches { truncated = true }
        }
        // A batch that failed, or answered without some of its posts,
        // leaves stream IDs unfetched; the thread is partial however
        // the loop ended (desktop/Android parity: any unfetched
        // stream ID truncates, including a failed final batch).
        if wanted.contains(where: { !seen.contains($0) }) { truncated = true }
        if truncated || offset < wanted.count { truncated = true }
        return discourseThread(title: first.title, posts: posts, truncated: truncated)
    }

    // MARK: - Small HTML block helpers (Groups.io, Google Groups)

    static func regexMatches(_ pattern: String, in html: String) -> [NSTextCheckingResult] {
        guard let regex = try? NSRegularExpression(pattern: pattern,
                                                   options: [.caseInsensitive, .dotMatchesLineSeparators])
        else { return [] }
        return regex.matches(in: html, range: NSRange(html.startIndex..., in: html))
    }

    static func capture(_ match: NSTextCheckingResult, group: Int, in html: String) -> String {
        guard group < match.numberOfRanges,
              let range = Range(match.range(at: group), in: html) else { return "" }
        return String(html[range])
    }

    /// Class attribute tokens of one opening tag, if it has a class.
    static func classTokens(ofTag tag: String) -> [String] {
        for match in regexMatches("class\\s*=\\s*\"([^\"]*)\"|class\\s*=\\s*'([^']*)'", in: tag) {
            let value = capture(match, group: 1, in: tag) + capture(match, group: 2, in: tag)
            return value.split(separator: " ").map(String.init)
        }
        return []
    }

    /// Balanced `<div>[…]</div>` blocks whose class list contains the
    /// token, outermost first. Nested same-token blocks are returned
    /// only once (the outer block already contains them).
    static func divBlocks(in html: String, classToken: String) -> [String] {
        let tokens = regexMatches("<div\\b[^>]*>|</div\\s*>", in: html)
        var blocks: [String] = []
        var index = 0
        while index < tokens.count {
            let open = tokens[index]
            let openRange = Range(open.range, in: html)
            let isClose = openRange != nil && html[openRange!].hasPrefix("</")
            guard !isClose, let range = openRange else { index += 1; continue }
            let tag = String(html[range])
            guard classTokens(ofTag: tag).contains(classToken),
                  !tag.hasSuffix("/>") else { index += 1; continue }
            var depth = 1
            var cursor = index + 1
            var endIndex: String.Index?
            while cursor < tokens.count {
                let tokenRange = Range(tokens[cursor].range, in: html)
                if let tokenRange {
                    let tokenText = String(html[tokenRange])
                    if tokenText.hasPrefix("</") {
                        depth -= 1
                        if depth == 0 { endIndex = tokenRange.upperBound; break }
                    } else if !tokenText.hasSuffix("/>") {
                        depth += 1
                    }
                }
                cursor += 1
            }
            guard let end = endIndex else { break }
            blocks.append(String(html[range.lowerBound..<end]))
            index = cursor + 1
        }
        return blocks
    }

    /// Inner HTML of the first balanced div carrying the class token.
    static func firstDivInner(in html: String, classToken: String) -> String? {
        guard let block = divBlocks(in: html, classToken: classToken).first,
              let openEnd = block.range(of: ">"),
              let closeStart = block.range(of: "</div", options: [.backwards, .caseInsensitive])
        else { return nil }
        // The block's own closing tag is its last </div>; inner is
        // everything between its opening tag and that close.
        return String(block[openEnd.upperBound..<closeStart.lowerBound])
    }

    /// Removes every balanced div carrying the class token (quoted
    /// history in Google Groups messages).
    static func removingDivs(in html: String, classToken: String) -> String {
        var result = html
        for block in divBlocks(in: html, classToken: classToken) {
            if !block.isEmpty { result = result.replacingOccurrences(of: block, with: "") }
        }
        return result
    }

    /// Plain text of the first element (any tag) carrying the class
    /// token, whitespace-collapsed for author and title lines.
    static func elementText(in html: String, classToken: String) -> String {
        if let inner = firstDivInner(in: html, classToken: classToken) {
            return collapsedText(inner)
        }
        for match in regexMatches("<span\\b[^>]*>", in: html) {
            guard let range = Range(match.range, in: html),
                  classTokens(ofTag: String(html[range])).contains(classToken) else { continue }
            let rest = html[range.upperBound...]
            guard let close = rest.range(of: "</span>", options: .caseInsensitive) else { return "" }
            return collapsedText(String(rest[..<close.lowerBound]))
        }
        return ""
    }

    /// First `<tag>…</tag>` inner text, tags stripped.
    static func elementText(in html: String, tag: String) -> String {
        guard let match = regexMatches("<\(tag)\\b[^>]*>(.*?)</\(tag)>", in: html).first else { return "" }
        return collapsedText(capture(match, group: 1, in: html))
    }

    static func collapsedText(_ html: String) -> String {
        HTMLText.plainText(from: html)
            .split(whereSeparator: { $0.isWhitespace })
            .map(String.init).joined(separator: " ")
    }

    /// GMT date label for epoch seconds, matching the desktop
    /// "%Y-%m-%d %H:%M UTC" rendering.
    static func utcLabel(epochSeconds: Double) -> String {
        guard epochSeconds > 0 else { return "" }
        let formatter = DateFormatter()
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd HH:mm 'UTC'"
        return formatter.string(from: Date(timeIntervalSince1970: epochSeconds))
    }

    // MARK: - Groups.io (public HTML topic pages, bounded Next Page)

    /// Parses one Groups.io topic page: title plus messages in page
    /// order. Topics are flat email threads (desktop renders them
    /// flat too), so depth and parent are empty; message IDs from
    /// permalinks deduplicate pages. The "Next Page" href is returned
    /// separately for the bounded fetch loop.
    static func parseGroupsIOTopic(html: String) -> (title: String, messages: [ThreadLine], nextURLString: String) {
        let title = elementText(in: html, tag: "h1")
        var messages: [ThreadLine] = []
        for block in divBlocks(in: html, classToken: "expanded-message") {
            guard let bodyInner = firstDivInner(in: block, classToken: "user-content") else { continue }
            let text = HTMLText.plainText(from: bodyInner)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var messageID = ""
            for match in regexMatches("href\\s*=\\s*\"[^\"]*/message/([0-9]+)[^\"]*\"", in: block) {
                messageID = capture(match, group: 1, in: block)
                break
            }
            let author = elementText(in: block, classToken: "user-chip-name")
            messages.append(ThreadLine(
                author: author.isEmpty ? "Unknown author" : author,
                text: text, depth: 0, id: messageID, parentID: ""))
        }
        var next = ""
        for match in regexMatches("<a\\b[^>]*href\\s*=\\s*\"([^\"]+)\"[^>]*>\\s*Next Page\\s*</a>", in: html) {
            next = capture(match, group: 1, in: html)
            break
        }
        return (title, messages, next)
    }

    /// First topic URL linked from a Groups.io message page, resolved
    /// against the page URL (desktop's message-to-topic hop).
    static func groupsIOTopicURL(fromHTML html: String, base: URL) -> String? {
        for match in regexMatches("href\\s*=\\s*\"([^\"]*topic/[^\"]*)\"", in: html) {
            let href = capture(match, group: 1, in: html)
            guard let resolved = URL(string: href, relativeTo: base)?.absoluteURL,
                  let target = recognize(resolved.absoluteString),
                  case .groupsIO(_, _, let topicID, _) = target, topicID != nil else { continue }
            return resolved.absoluteString
        }
        return nil
    }

    static func groupsIOThread(host: String, group: String, topicID: Int?, messageID: Int?) async -> Thread? {
        await groupsIOThread(host: host, group: group, topicID: topicID, messageID: messageID,
                             fetchText: { url in await fetchText(from: url, accept: "text/html") })
    }

    /// Groups.io fetch over plain HTTPS, mirroring the desktop HTML
    /// path: topic pages in Next Page order up to the page cap.
    /// (Desktop additionally prefers an API key when one is saved;
    /// this app holds no Groups.io key, so public HTML is the path,
    /// and member-only topics simply fail back to article extraction.)
    static func groupsIOThread(host: String, group: String, topicID: Int?, messageID: Int?,
                               fetchText: (URL) async -> (String, URL)?) async -> Thread? {
        var startURLString = ""
        if let topicID {
            startURLString = "https://\(host)/g/\(group)/topic/\(topicID)"
        } else if let messageID {
            let messageURLString = "https://\(host)/g/\(group)/message/\(messageID)"
            guard let messageURL = URL(string: messageURLString),
                  let (html, finalURL) = await fetchText(messageURL) else { return nil }
            guard let topicURL = groupsIOTopicURL(fromHTML: html, base: finalURL ?? messageURL)
            else { return nil }
            startURLString = topicURL
        }
        guard let startURL = URL(string: startURLString) else { return nil }

        var messages: [ThreadLine] = []
        var seenIDs: Set<String> = []
        var title = ""
        var nextURL: URL? = startURL
        var visited: Set<String> = []
        var truncated = false
        while let url = nextURL {
            guard visited.count < maxHTMLPages, !visited.contains(url.absoluteString) else {
                truncated = true
                break
            }
            visited.insert(url.absoluteString)
            guard let (html, finalURL) = await fetchText(url) else {
                // A page after the first failing to load leaves the
                // thread partial. The first page failing still returns
                // nil below, through the empty-messages guard.
                if !messages.isEmpty { truncated = true }
                break
            }
            let page = parseGroupsIOTopic(html: html)
            if title.isEmpty { title = page.title }
            for message in page.messages {
                if !message.id.isEmpty {
                    guard !seenIDs.contains(message.id) else { continue }
                    seenIDs.insert(message.id)
                }
                messages.append(message)
                if messages.count >= maxComments { truncated = true; break }
            }
            if messages.count >= maxComments { truncated = true; break }
            if page.nextURLString.isEmpty {
                nextURL = nil
            } else if let resolved = URL(string: page.nextURLString,
                                          relativeTo: finalURL ?? url)?.absoluteURL {
                nextURL = resolved
                if visited.count >= maxHTMLPages { truncated = true }
            } else {
                nextURL = nil
            }
        }
        guard !messages.isEmpty else { return nil }
        return Thread(title: title.isEmpty ? "Groups.io topic" : title, body: "",
                      comments: messages, truncated: truncated,
                      sourceLabel: "Groups.io", author: messages.first?.author ?? "")
    }

    // MARK: - Google Groups thread pages (server-rendered HTML)

    /// True when a Google Groups page is the sign-in wall. Desktop
    /// can ride imported browser cookies; this app never sends
    /// account cookies, so such threads fail back to article
    /// extraction instead of pretending to be empty.
    static func googleGroupsPermissionDenied(html: String) -> Bool {
        let text = collapsedText(html).lowercased()
        return text.contains("you don't have permission to access this content")
            || text.contains("you don\u{2019}t have permission to access this content")
    }

    /// Parses one server-rendered Google Groups conversation:
    /// messages in page order with author headings, quoted-history
    /// blocks removed. Flat like desktop (the page carries no reply
    /// parentage), so depth stays 0.
    static func parseGoogleGroupsThread(html: String) -> (title: String, messages: [ThreadLine])? {
        guard !googleGroupsPermissionDenied(html: html) else { return nil }
        var title = elementText(in: html, tag: "title")
        title = title.replacingOccurrences(of: " - Google Groups", with: "")
            .trimmingCharacters(in: .whitespaces)
        if title.isEmpty { title = "Google Groups conversation" }
        var messages: [ThreadLine] = []
        for block in divBlocks(in: html, classToken: "eH2Xlc") {
            // Desktop's order: the region element carrying
            // aria-labelledby, otherwise the ptW7te body node.
            var bodyHTML = ""
            if let match = regexMatches("<div\\b[^>]*aria-labelledby[^>]*>", in: block).first,
               let range = Range(match.range, in: block) {
                bodyHTML = balancedDivInner(from: range.lowerBound, in: block) ?? ""
            }
            if bodyHTML.isEmpty {
                bodyHTML = firstDivInner(in: block, classToken: "ptW7te") ?? ""
            }
            guard !bodyHTML.isEmpty else { continue }
            bodyHTML = removingDivs(in: bodyHTML, classToken: "gmail_quote")
            bodyHTML = removingDivs(in: bodyHTML, classToken: "wqmMgb")
            let text = HTMLText.plainText(from: bodyHTML)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            var messageID = ""
            for match in regexMatches("data-message-id\\s*=\\s*\"([^\"]+)\"", in: block) {
                messageID = capture(match, group: 1, in: block)
                break
            }
            let author = elementText(in: block, tag: "h3")
            messages.append(ThreadLine(
                author: author.isEmpty ? "Unknown author" : author,
                text: text, depth: 0, id: messageID, parentID: ""))
            if messages.count >= maxComments { break }
        }
        return (title, messages)
    }

    /// Inner HTML of the div whose opening tag starts at `start`,
    /// balanced over nested divs.
    static func balancedDivInner(from start: String.Index, in html: String) -> String? {
        let tokens = regexMatches("<div\\b[^>]*>|</div\\s*>", in: html)
        var depth = 0
        var openEnd: String.Index?
        for token in tokens {
            guard let range = Range(token.range, in: html), range.lowerBound >= start else { continue }
            let text = String(html[range])
            if text.hasPrefix("</") {
                depth -= 1
                if depth == 0, let openEnd {
                    return String(html[openEnd..<range.lowerBound])
                }
                if depth < 0 { return nil }
            } else {
                if depth == 0 { openEnd = range.upperBound }
                if !text.hasSuffix("/>") { depth += 1 }
            }
        }
        return nil
    }

    static func googleGroupsThread(canonicalURL: String) async -> Thread? {
        await googleGroupsThread(canonicalURL: canonicalURL,
                                 fetchText: { url in await fetchText(from: url, accept: "text/html") })
    }

    static func googleGroupsThread(canonicalURL: String,
                                   fetchText: (URL) async -> (String, URL)?) async -> Thread? {
        guard let url = makeURL(canonicalURL, query: [("hl", "en")]),
              let (html, _) = await fetchText(url),
              let parsed = parseGoogleGroupsThread(html: html),
              !parsed.messages.isEmpty else { return nil }
        return Thread(title: parsed.title, body: "", comments: parsed.messages,
                      truncated: parsed.messages.count >= maxComments,
                      sourceLabel: "Google Groups",
                      author: parsed.messages.first?.author ?? "")
    }

    // MARK: - Google Help Community (embedded thread_view JSON)

    /// Decodes a JavaScript single-quoted string body (the escapes
    /// Python's ast.literal_eval resolves on desktop: \xNN, \uNNNN,
    /// \n, \' and friends).
    static func decodeJavaScriptString(_ body: String) -> String {
        var result = ""
        var index = body.startIndex
        while index < body.endIndex {
            let char = body[index]
            guard char == "\\" else {
                result.append(char)
                index = body.index(after: index)
                continue
            }
            let next = body.index(after: index)
            guard next < body.endIndex else { break }
            let escape = body[next]
            index = body.index(after: next)
            switch escape {
            case "n": result.append("\n")
            case "t": result.append("\t")
            case "r": result.append("\r")
            case "b": result.append("\u{08}")
            case "f": result.append("\u{0C}")
            case "v": result.append("\u{0B}")
            case "0": result.append("\0")
            case "x", "u":
                let digits = escape == "x" ? 2 : 4
                var hex = ""
                while hex.count < digits, index < body.endIndex {
                    hex.append(body[index])
                    index = body.index(after: index)
                }
                if let value = UInt32(hex, radix: 16), let scalar = UnicodeScalar(value) {
                    result.append(Character(scalar))
                }
            default:
                result.append(escape)
            }
        }
        return result
    }

    /// Epoch label for Google Help timestamps (seconds, millis, or
    /// micros since epoch), empty when unusable.
    static func supportTimeLabel(_ value: Any?) -> String {
        var seconds: Double = 0
        if let number = value as? NSNumber { seconds = number.doubleValue }
        else if let string = value as? String { seconds = Double(string) ?? 0 }
        if seconds > 10_000_000_000_000 { seconds /= 1_000_000 }
        else if seconds > 10_000_000_000 { seconds /= 1000 }
        return utcLabel(epochSeconds: seconds)
    }

    static func nestedArray(_ value: Any?, _ index: Int) -> Any? {
        (value as? [Any]).flatMap { index >= 0 && index < $0.count ? $0[index] : nil }
    }

    /// String at a chain of array indexes, or "Unknown author".
    static func nestedString(_ value: Any?, _ indexes: Int...) -> String {
        var current = value
        for index in indexes { current = nestedArray(current, index) }
        return (current as? String) ?? "Unknown author"
    }

    /// Decodes a Google Help Community page's embedded complete
    /// conversation (`var thread_view='…';` JSON at desktop's indexes).
    static func parseGoogleSupportThread(html: String) -> Thread? {
        guard let match = regexMatches("var\\s+thread_view='((?:\\\\.|[^'])*)';", in: html).first
        else { return nil }
        let encoded = capture(match, group: 1, in: html)
        let decoded = decodeJavaScriptString(encoded)
        guard let raw = try? JSONSerialization.jsonObject(with: Data(decoded.utf8)) as? [Any],
              let topic = nestedArray(raw, 1) as? [Any] else { return nil }
        let title = (topic.count > 8 ? topic[8] as? String : nil) ?? "Google Support thread"
        let bodyHTML = topic.count > 12 ? (topic[12] as? String ?? "") : ""
        let opAuthor = nestedString(raw, 3, 0, 0, 0)
        let body = HTMLText.plainText(from: bodyHTML).trimmingCharacters(in: .whitespacesAndNewlines)

        var comments: [ThreadLine] = []
        if let wrappers = nestedArray(nestedArray(raw, 39), 0) as? [Any] {
            for wrapper in wrappers {
                guard let post = nestedArray(wrapper, 0) as? [Any], post.count > 3,
                      let replyHTML = post[3] as? String else { continue }
                let text = HTMLText.plainText(from: replyHTML)
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { continue }
                let replyAuthor = nestedString(wrapper, 2, 0, 0)
                let meta = post.first as? [Any]
                let replyID = meta.flatMap { $0.first }.map { idString($0) } ?? ""
                comments.append(ThreadLine(
                    author: replyAuthor.isEmpty ? "Unknown author" : replyAuthor,
                    text: text, depth: 0,
                    id: replyID.isEmpty ? String(comments.count + 2) : replyID,
                    parentID: ""))
                if comments.count >= maxComments { break }
            }
        }
        guard !body.isEmpty || !comments.isEmpty else { return nil }
        return Thread(title: title, body: body, comments: comments,
                      truncated: comments.count >= maxComments,
                      sourceLabel: "Google Help Community",
                      author: opAuthor)
    }

    static func googleSupportThread(urlString: String) async -> Thread? {
        await googleSupportThread(urlString: urlString,
                                  fetchText: { url in await fetchText(from: url, accept: "text/html") })
    }

    static func googleSupportThread(urlString: String,
                                    fetchText: (URL) async -> (String, URL)?) async -> Thread? {
        guard let url = URL(string: urlString),
              let (html, _) = await fetchText(url) else { return nil }
        return parseGoogleSupportThread(html: html)
    }

    // MARK: - Dispatch

    /// Loads the complete thread for a recognized discussion URL.
    /// Returns nil for unrecognized URLs and for sources that cannot
    /// be read unauthenticated, so callers fall back to ordinary
    /// article extraction and lose nothing.
    static func thread(forURLString urlString: String) async -> Thread? {
        guard let target = recognize(urlString) else { return nil }
        return await thread(for: target)
    }

    static func thread(for target: DiscussionTarget) async -> Thread? {
        switch target {
        case .reddit(let subreddit, let postID):
            return await redditThread(subreddit: subreddit, postID: postID)
        case .lemmy(let base, let id):
            return await lemmyThread(base: base, postID: id)
        case .discourse(let origin, let topicID):
            return await discourseThread(origin: origin, topicID: topicID)
        case .groupsIO(let host, let group, let topicID, let messageID):
            return await groupsIOThread(host: host, group: group,
                                        topicID: topicID, messageID: messageID)
        case .googleGroups(let canonical):
            return await googleGroupsThread(canonicalURL: canonical)
        case .googleSupport(let urlString):
            return await googleSupportThread(urlString: urlString)
        }
    }

    // MARK: - Network (plain HTTPS, no cookies, polite UA, bounded)

    static func makeURL(_ string: String, query: [(String, String)]) -> URL? {
        guard var components = URLComponents(string: string) else { return nil }
        if !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.0, value: $0.1) }
        }
        return components.url
    }

    private static func data(from url: URL, accept: String = "*/*") async -> Data? {
        await fetchRaw(from: url, accept: accept)?.0
    }

    private static func fetchText(from url: URL, accept: String = "text/html") async -> (String, URL)? {
        guard let (data, finalURL) = await fetchRaw(from: url, accept: accept) else { return nil }
        return (String(decoding: data, as: UTF8.self), finalURL)
    }

    private static func fetchRaw(from url: URL, accept: String) async -> (Data, URL)? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.httpShouldHandleCookies = false
        request.setValue("BlindRSS-iOS/1.0", forHTTPHeaderField: "User-Agent")
        request.setValue(accept, forHTTPHeaderField: "Accept")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (data, response.url ?? url)
    }
}
