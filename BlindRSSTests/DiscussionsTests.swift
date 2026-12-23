// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import XCTest

/// Issue #5 discussion threads: recognition dispatch, per-source
/// parsers, parent/depth retention, deleted-parent placeholders,
/// bounded pagination, and the ordinary-extraction fallback paths.
final class DiscussionsTests: XCTestCase {
    private final class Counter {
        var value = 0
    }

    // MARK: Recognition and fallback

    func testRecognizesEveryDiscussionSource() {
        XCTAssertEqual(ForumService.recognize("https://www.reddit.com/r/swift/comments/abc123/a_title_here/"),
                       .reddit(subreddit: "swift", postID: "abc123"))
        XCTAssertEqual(ForumService.recognize("https://old.reddit.com/r/swift/comments/abc123"),
                       .reddit(subreddit: "swift", postID: "abc123"))
        XCTAssertEqual(ForumService.recognize("https://lemmy.world/post/42"),
                       .lemmy(base: "https://lemmy.world", id: "42"))
        XCTAssertEqual(ForumService.recognize("https://meta.discourse.example/t/hello-topic/77"),
                       .discourse(origin: "https://meta.discourse.example", topicID: 77))
        XCTAssertEqual(ForumService.recognize("https://meta.discourse.example/t/77/12"),
                       .discourse(origin: "https://meta.discourse.example", topicID: 12))
        XCTAssertEqual(ForumService.recognize("https://groups.io/g/podcasts/topic/a-subject/12345"),
                       .groupsIO(host: "groups.io", group: "podcasts", topicID: 12345, messageID: nil))
        XCTAssertEqual(ForumService.recognize("https://groups.io/g/podcasts/message/678"),
                       .groupsIO(host: "groups.io", group: "podcasts", topicID: nil, messageID: 678))
        XCTAssertEqual(ForumService.recognize("https://groups.google.com/g/podcasts/c/abcDEF_1-2"),
                       .googleGroups(canonicalURL: "https://groups.google.com/g/podcasts/c/abcDEF_1-2"))
        XCTAssertEqual(ForumService.recognize("https://groups.google.com/g/podcasts/c/abc/m/msg123"),
                       .googleGroups(canonicalURL: "https://groups.google.com/g/podcasts/c/abc/m/msg123"))
        XCTAssertEqual(ForumService.recognize("https://groups.google.com/#!topic/podcasts/abc"),
                       .googleGroups(canonicalURL: "https://groups.google.com/g/podcasts/c/abc"))
        XCTAssertEqual(ForumService.recognize("https://support.google.com/accounts/thread/12345/what-is-this"),
                       .googleSupport(urlString: "https://support.google.com/accounts/thread/12345/what-is-this"))
    }

    func testUnrecognizedURLsFallBackToOrdinaryExtraction() {
        XCTAssertNil(ForumService.recognize("https://example.com/news/story-1"))
        XCTAssertNil(ForumService.recognize("https://www.reddit.com/r/swift/"))
        XCTAssertNil(ForumService.recognize("https://groups.google.com/g/podcasts"))
        XCTAssertNil(ForumService.recognize("https://example.com/post/abc"))
        XCTAssertNil(ForumService.recognize("not a url"))
        XCTAssertFalse(ForumService.isDiscussionURL("https://example.com/t/"))	// no topic id
        // A JSON payload that is not a Discourse topic never parses
        // as one, so the caller keeps ordinary article extraction.
        XCTAssertNil(ForumService.parseDiscoursePosts(Data(#"{"hello":"world"}"#.utf8)))
        XCTAssertNil(ForumService.parseRedditThread(Data(#"{"nope":true}"#.utf8)))
        XCTAssertNil(ForumService.parseGoogleSupportThread(html: "<html><body>plain page</body></html>"))
    }

    // MARK: Lemmy nesting, deep thread, deleted parent

    func testLemmyDeepTwoPersonThreadKeepsParentChain() {
        var items: [String] = []
        var path = "0"
        for level in 1...10 {
            path += ".\(level)"
            let author = level % 2 == 1 ? "amy" : "bob"
            items.append("{\"comment\":{\"id\":\(level),\"content\":\"turn \(level)\",\"path\":\"\(path)\"},\"creator\":{\"name\":\"\(author)\"}}")
        }
        let json = "{\"comments\":[\(items.joined(separator: ","))]}"
        let comments = ForumService.parseComments(Data(json.utf8))
        XCTAssertEqual(comments.count, 10)
        XCTAssertEqual(comments.map(\.depth), Array(0...9))
        XCTAssertEqual(comments.map(\.parentID), ["", "1", "2", "3", "4", "5", "6", "7", "8", "9"])
        let thread = ForumService.Thread(title: "T", body: "", comments: comments)
        let deepest = comments[9]
        XCTAssertEqual(ForumService.ancestors(of: deepest, in: thread).map(\.id),
                       ["9", "8", "7", "6", "5", "4", "3", "2", "1"])
        // Jump-to-parent target from the deepest reply is its direct parent.
        XCTAssertEqual(ForumService.parent(of: deepest, in: thread)?.id, "9")
        let label = ForumService.spokenLabel(for: deepest, in: thread)
        XCTAssertTrue(label.contains("level 9"), label)
        XCTAssertTrue(label.contains("Reply to a comment by amy"), label)
    }

    func testLemmyDeletedIntermediateKeepsRepliesInPlace() {
        let json = """
        {"comments":[
          {"comment":{"id":1,"content":"top","path":"0.1"},"creator":{"name":"amy"}},
          {"comment":{"id":2,"content":"gone","path":"0.1.2","deleted":true},"creator":{"name":"bob"}},
          {"comment":{"id":3,"content":"still here","path":"0.1.2.3"},"creator":{"name":"amy"}},
          {"comment":{"id":4,"content":"also here","path":"0.1.2.3.4"},"creator":{"name":"bob"}}
        ]}
        """
        let comments = ForumService.parseComments(Data(json.utf8))
        XCTAssertEqual(comments.count, 4)
        XCTAssertTrue(comments[1].isDeleted)
        XCTAssertEqual(comments[1].text, "[deleted]")
        XCTAssertEqual(comments.map(\.depth), [0, 1, 2, 3])
        let thread = ForumService.Thread(title: "T", body: "", comments: comments)
        // Replies below the deleted comment keep place, depth and chain.
        XCTAssertEqual(ForumService.parent(of: comments[2], in: thread)?.id, "2")
        XCTAssertEqual(ForumService.ancestors(of: comments[3], in: thread).map(\.id), ["3", "2", "1"])
        let deletedLabel = ForumService.spokenLabel(for: comments[1], in: thread)
        XCTAssertTrue(deletedLabel.contains("[deleted]"), deletedLabel)
        XCTAssertTrue(deletedLabel.contains("stay in place"), deletedLabel)
        let replyLabel = ForumService.spokenLabel(for: comments[2], in: thread)
        XCTAssertTrue(replyLabel.contains("level 2"), replyLabel)
        XCTAssertTrue(replyLabel.contains("Reply to a comment by bob"), replyLabel)
    }

    func testLemmyPaginationStopsAtTheBound() async {
        let counter = Counter()
        let fetch: (URL) async -> Data? = { url in
            let string = url.absoluteString
            if string.contains("/post?") {
                return Data(#"{"post_view":{"post":{"id":9,"name":"T","body":"B"},"creator":{"name":"op"}}}"#.utf8)
            }
            guard string.contains("/comment/list") else { return nil }
            counter.value += 1
            let page = counter.value
            // Every page is full (50) with fresh IDs, forever; the
            // page cap must stop the loop at 10 pages / 500 comments.
            var items: [String] = []
            for index in 1...50 {
                let id = (page - 1) * 50 + index
                items.append("{\"comment\":{\"id\":\(id),\"content\":\"c\(id)\",\"path\":\"0.\(id)\"},\"creator\":{\"name\":\"u\"}}")
            }
            return Data("{\"comments\":[\(items.joined(separator: ","))]}".utf8)
        }
        let thread = await ForumService.lemmyThread(base: "https://lemmy.example", postID: "9", fetch: fetch)
        XCTAssertEqual(thread?.comments.count, ForumService.maxComments)
        XCTAssertEqual(counter.value, ForumService.maxLemmyPages)
        XCTAssertEqual(thread?.truncated, true)
        XCTAssertTrue(ForumService.lines(for: thread!).contains(ForumService.truncatedNote))
    }

    func testLemmyMergeDeduplicatesAcrossPages() {
        let first = ForumService.parseComments(Data(
            #"{"comments":[{"comment":{"id":1,"content":"a","path":"0.1"},"creator":{"name":"u"}}]}"#.utf8))
        let dupe = ForumService.parseComments(Data(
            #"{"comments":[{"comment":{"id":1,"content":"a","path":"0.1"},"creator":{"name":"u"}},{"comment":{"id":2,"content":"b","path":"0.2"},"creator":{"name":"u"}}]}"#.utf8))
        let merged = ForumService.mergeLemmyPage(first, dupe)
        XCTAssertEqual(merged.merged.map(\.id), ["1", "2"])
        XCTAssertEqual(merged.added, 1)
    }

    // MARK: Reddit nesting, many replies, morechildren queue

    private func redditComment(id: String, author: String, parent: String,
                               body: String, replies: String = "") -> String {
        let repliesJSON = replies.isEmpty ? "\"\"" : "{\"data\":{\"children\":[\(replies)]}}"
        return """
        {"kind":"t1","data":{"id":"\(id)","name":"t1_\(id)","author":"\(author)",\
        "parent_id":"\(parent)","body":"\(body)","depth":0,"replies":\(repliesJSON)}}
        """
    }

    func testRedditPopularCommentWithDozensOfDirectReplies() {
        let replies = (1...30).map { index in
            redditComment(id: "r\(index)", author: "fan\(index)", parent: "t1_pop", body: "reply \(index)")
        }.joined(separator: ",")
        let popular = redditComment(id: "pop", author: "op2", parent: "t3_post1",
                                    body: "popular take", replies: replies)
        let json = """
        [{"data":{"children":[{"kind":"t3","data":{"id":"post1","name":"t3_post1",\
        "title":"Big thread","author":"op","selftext":"opening words","permalink":"/r/swift/comments/post1/big/"}}]}},\
        {"data":{"children":[\(popular)]}}]
        """
        guard let parsed = ForumService.parseRedditThread(Data(json.utf8)) else {
            return XCTFail("Reddit payload did not parse")
        }
        XCTAssertEqual(parsed.thread.title, "Big thread")
        XCTAssertEqual(parsed.thread.body, "opening words")
        XCTAssertEqual(parsed.thread.author, "op")
        XCTAssertEqual(parsed.thread.comments.count, 31)
        XCTAssertEqual(parsed.thread.comments[0].depth, 0)
        XCTAssertEqual(parsed.thread.comments[0].parentID, "")
        XCTAssertEqual(Set(parsed.thread.comments.dropFirst().map(\.depth)), [1])
        XCTAssertEqual(Set(parsed.thread.comments.dropFirst().map(\.parentID)), ["pop"])
        let thread = parsed.thread
        let label = ForumService.spokenLabel(for: thread.comments[1], in: thread)
        XCTAssertTrue(label.contains("level 1"), label)
        XCTAssertTrue(label.contains("Reply to a comment by op2"), label)
    }

    func testRedditDeletedParentAndMoreQueue() {
        let child = redditComment(id: "kid", author: "amy", parent: "t1_del", body: "still readable")
        let deleted = redditComment(id: "del", author: "[deleted]", parent: "t3_post1",
                                    body: "[deleted]", replies: child)
        let more = "{\"kind\":\"more\",\"data\":{\"id\":\"m1\",\"parent_id\":\"t3_post1\",\"children\":[\"later1\",\"later2\"]}}"
        let json = """
        [{"data":{"children":[{"kind":"t3","data":{"id":"post1","name":"t3_post1","title":"T","author":"op","selftext":""}}]}},\
        {"data":{"children":[\(deleted),\(more)]}}]
        """
        guard let parsed = ForumService.parseRedditThread(Data(json.utf8)) else {
            return XCTFail("Reddit payload did not parse")
        }
        XCTAssertEqual(parsed.pendingIDs, ["later1", "later2"])
        XCTAssertEqual(parsed.thread.comments.count, 2)
        XCTAssertTrue(parsed.thread.comments[0].isDeleted)
        XCTAssertEqual(parsed.thread.comments[1].depth, 1)
        XCTAssertEqual(parsed.thread.comments[1].parentID, "del")
        XCTAssertEqual(parsed.thread.comments[1].text, "still readable")
        XCTAssertTrue(parsed.thread.truncated)
    }

    func testOrderedByParentRestoresReadingOrderAfterFlatExpansion() {
        // morechildren delivers this flat and out of order.
        let flat = [
            ForumService.ThreadLine(author: "cy", text: "deep", depth: 0, id: "3", parentID: "2"),
            ForumService.ThreadLine(author: "bob", text: "mid", depth: 0, id: "2", parentID: "1"),
            ForumService.ThreadLine(author: "amy", text: "top", depth: 0, id: "1", parentID: ""),
            ForumService.ThreadLine(author: "dan", text: "other", depth: 0, id: "4", parentID: ""),
        ]
        let ordered = ForumService.orderedByParent(flat)
        XCTAssertEqual(ordered.map(\.id), ["1", "2", "3", "4"])
        XCTAssertEqual(ordered.map(\.depth), [0, 1, 2, 0])
    }

    // MARK: Discourse reply chain and bounded batches

    func testDiscourseReplyChainDepthsAndParents() {
        let json = """
        {"title":"Topic","post_stream":{"stream":[101,102,103,104],"posts":[
          {"id":101,"post_number":1,"username":"op","cooked":"<p>opening</p>"},
          {"id":102,"post_number":2,"username":"amy","reply_to_post_number":1,"cooked":"<p>first reply</p>"},
          {"id":103,"post_number":3,"name":"Bob B","username":"bob","reply_to_post_number":2,"cooked":"<p>nested</p>"},
          {"id":104,"post_number":4,"username":"cy","reply_to_post_number":99,"cooked":"<p>orphan</p>"}
        ]}}
        """
        guard let parsed = ForumService.parseDiscoursePosts(Data(json.utf8)),
              let thread = ForumService.discourseThread(title: parsed.title, posts: parsed.posts)
        else { return XCTFail("Discourse payload did not parse") }
        XCTAssertEqual(thread.body, "opening")
        XCTAssertEqual(thread.comments.map(\.author), ["@amy", "Bob B", "@cy"])
        XCTAssertEqual(thread.comments.map(\.depth), [1, 2, 0])
        XCTAssertEqual(thread.comments.map(\.parentID), ["101", "102", ""])
        XCTAssertEqual(ForumService.parent(of: thread.comments[1], in: thread)?.text, "first reply")
    }

    func testDiscoursePaginationStopsAtTheBound() async {
        let counter = Counter()
        let streamIDs = (1...600).map(String.init)
        let firstPosts = """
        {"id":1,"post_number":1,"username":"op","cooked":"<p>opening</p>"}
        """
        let fetch: (URL) async -> Data? = { url in
            let string = url.absoluteString
            if string.contains("/posts.json") {
                counter.value += 1
                let batchPage = counter.value
                var posts: [String] = []
                for index in 1...100 {
                    let number = 2 + (batchPage - 1) * 100 + index - 1
                    posts.append("{\"id\":\(number),\"post_number\":\(number),\"username\":\"u\",\"cooked\":\"<p>c\(number)</p>\"}")
                }
                return Data("{\"post_stream\":{\"posts\":[\(posts.joined(separator: ","))]}}".utf8)
            }
            return Data("{\"title\":\"Big\",\"post_stream\":{\"stream\":[\(streamIDs.joined(separator: ","))],\"posts\":[\(firstPosts)]}}".utf8)
        }
        let thread = await ForumService.discourseThread(origin: "https://forum.example", topicID: 5, fetch: fetch)
        XCTAssertEqual(counter.value, ForumService.maxDiscourseBatches)
        XCTAssertEqual(thread?.comments.count, ForumService.maxComments)
        XCTAssertEqual(thread?.truncated, true)
    }

    // MARK: Groups.io, Google Groups, Google Help fixtures

    func testGroupsIOTopicParsingAndNextPage() {
        let html = """
        <html><body><h1>Weekly show notes</h1>
        <div class="expanded-message"><a class="hidden-xs" href="/g/podcasts/message/111">#1</a>
          <span class="user-chip-name">Amy A</span>
          <div class="user-content"><p>first message</p><div><p>nested tail</p></div></div>
        </div>
        <div class="expanded-message"><a href="/g/podcasts/message/222">#2</a>
          <span class="user-chip-name">Bob B</span>
          <div class="user-content"><p>second message</p></div>
        </div>
        <a href="/g/podcasts/topic/x/999?page=2">Next Page</a>
        </body></html>
        """
        let page = ForumService.parseGroupsIOTopic(html: html)
        XCTAssertEqual(page.title, "Weekly show notes")
        XCTAssertEqual(page.messages.map(\.author), ["Amy A", "Bob B"])
        XCTAssertEqual(page.messages.map(\.id), ["111", "222"])
        XCTAssertTrue(page.messages[0].text.contains("first message"))
        XCTAssertTrue(page.messages[0].text.contains("nested tail"))
        XCTAssertEqual(page.nextURLString, "/g/podcasts/topic/x/999?page=2")
        let topic = ForumService.groupsIOTopicURL(
            fromHTML: "<a href=\"/g/podcasts/topic/x/999\">Topic</a>",
            base: URL(string: "https://groups.io/g/podcasts/message/111")!)
        XCTAssertEqual(topic, "https://groups.io/g/podcasts/topic/x/999")
    }

    func testGoogleGroupsThreadParsingQuotedHistoryAndSignInWall() {
        let html = """
        <html><head><title>Release day - Google Groups</title></head><body>
        <div class="eH2Xlc" data-message-id="m1"><h3>Amy A</h3>
          <div role="region" aria-labelledby="h1"><div class="ptW7te"><p>hello group</p>
          <div class="gmail_quote"><p>old quoted text</p></div></div></div>
        </div>
        <div class="eH2Xlc" data-message-id="m2"><h3>Bob B</h3>
          <div class="ptW7te"><p>second message</p></div>
        </div>
        </body></html>
        """
        guard let parsed = ForumService.parseGoogleGroupsThread(html: html) else {
            return XCTFail("Google Groups page did not parse")
        }
        XCTAssertEqual(parsed.title, "Release day")
        XCTAssertEqual(parsed.messages.map(\.author), ["Amy A", "Bob B"])
        XCTAssertEqual(parsed.messages.map(\.id), ["m1", "m2"])
        XCTAssertTrue(parsed.messages[0].text.contains("hello group"))
        XCTAssertFalse(parsed.messages[0].text.contains("old quoted text"))
        XCTAssertNil(ForumService.parseGoogleGroupsThread(
            html: "<html><body><p>You don't have permission to access this content.</p></body></html>"))
    }

    func testGoogleSupportThreadViewDecoding() {
        XCTAssertEqual(ForumService.decodeJavaScriptString(#"a\x41\u0042\nc\'d"#), "aAB\nc'd")
        var data: [Any] = Array(repeating: NSNull(), count: 40)
        var topic: [Any] = Array(repeating: NSNull(), count: 13)
        topic[0] = [111, 1_700_000_000]
        topic[8] = "Help with setups"
        topic[12] = "<p>original question</p>"
        data[1] = topic
        data[3] = [[["OP Author"]]]
        let post: [Any] = [[222, 1_700_000_600], NSNull(), NSNull(), "<p>try this</p>"]
        let wrapper: [Any] = [post, NSNull(), [["Reply Author"]]]
        data[39] = [[wrapper]]
        guard let jsonData = try? JSONSerialization.data(withJSONObject: data),
              let json = String(data: jsonData, encoding: .utf8)
        else { return XCTFail("fixture JSON failed") }
        let escaped = json
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "'", with: "\\'")
        let html = "<html><script>var thread_view='\(escaped)';</script></html>"
        guard let thread = ForumService.parseGoogleSupportThread(html: html) else {
            return XCTFail("thread_view did not decode")
        }
        XCTAssertEqual(thread.title, "Help with setups")
        XCTAssertEqual(thread.body, "original question")
        XCTAssertEqual(thread.author, "OP Author")
        XCTAssertEqual(thread.comments.count, 1)
        XCTAssertEqual(thread.comments[0].author, "Reply Author")
        XCTAssertEqual(thread.comments[0].text, "try this")
        XCTAssertEqual(thread.comments[0].id, "222")
    }

    // MARK: Reader surfaces

    func testReaderBlocksCarryLabelsAndTruncationNote() {
        var thread = ForumService.Thread(title: "T", body: "opening\n\nsecond para", comments: [
            ForumService.ThreadLine(author: "amy", text: "top", depth: 0, id: "1", parentID: ""),
            ForumService.ThreadLine(author: "bob", text: "reply", depth: 1, id: "2", parentID: "1"),
        ], truncated: true, sourceLabel: "Lemmy")
        let blocks = ForumService.readerBlocks(for: thread)
        XCTAssertEqual(blocks.first?.isHeading, true)
        XCTAssertEqual(blocks.first?.text, "T")
        XCTAssertTrue(blocks.contains { $0.text == "second para" })
        XCTAssertTrue(blocks.contains { $0.text.contains("Reply, level 1, bob: reply") })
        XCTAssertEqual(blocks.last?.text, ForumService.truncatedNote)
        thread.truncated = false
        XCTAssertFalse(ForumService.readerBlocks(for: thread).contains { $0.text == ForumService.truncatedNote })
        XCTAssertFalse(ForumService.lines(for: thread).contains(ForumService.truncatedNote))
    }

    // MARK: Truncation when expansion fails (December sync backlog)

    func testLemmyLaterPageParseFailureTruncates() async {
        let fetch: (URL) async -> Data? = { url in
            let string = url.absoluteString
            if string.contains("/post?") {
                return Data(#"{"post_view":{"post":{"id":9,"name":"T","body":"B"},"creator":{"name":"op"}}}"#.utf8)
            }
            guard string.contains("/comment/list") else { return nil }
            if string.contains("page=2") {
                // A later page that is not a comment list at all.
                return Data(#"{"error":"rate_limited"}"#.utf8)
            }
            var items: [String] = []
            for index in 1...50 {
                items.append("{\"comment\":{\"id\":\(index),\"content\":\"c\(index)\",\"path\":\"0.\(index)\"},\"creator\":{\"name\":\"u\"}}")
            }
            return Data("{\"comments\":[\(items.joined(separator: ","))]}".utf8)
        }
        let thread = await ForumService.lemmyThread(base: "https://lemmy.example", postID: "9", fetch: fetch)
        XCTAssertEqual(thread?.comments.count, 50)
        XCTAssertEqual(thread?.truncated, true)
    }

    func testLemmyLaterPageValidEmptyEndsCleanly() async {
        let fetch: (URL) async -> Data? = { url in
            let string = url.absoluteString
            if string.contains("/post?") {
                return Data(#"{"post_view":{"post":{"id":9,"name":"T","body":"B"},"creator":{"name":"op"}}}"#.utf8)
            }
            guard string.contains("/comment/list") else { return nil }
            if string.contains("page=2") {
                return Data(#"{"comments":[]}"#.utf8)
            }
            var items: [String] = []
            for index in 1...50 {
                items.append("{\"comment\":{\"id\":\(index),\"content\":\"c\(index)\",\"path\":\"0.\(index)\"},\"creator\":{\"name\":\"u\"}}")
            }
            return Data("{\"comments\":[\(items.joined(separator: ","))]}".utf8)
        }
        let thread = await ForumService.lemmyThread(base: "https://lemmy.example", postID: "9", fetch: fetch)
        XCTAssertEqual(thread?.comments.count, 50)
        XCTAssertEqual(thread?.truncated, false)
    }

    func testDiscourseFailedFinalBatchTruncates() async {
        let first = #"{"title":"T","post_stream":{"stream":[1,2,3],"posts":[{"id":1,"post_number":1,"username":"op","cooked":"<p>opening</p>"}]}}"#
        let fetch: (URL) async -> Data? = { url in
            if url.absoluteString.contains("/posts.json") { return nil }
            return Data(first.utf8)
        }
        let thread = await ForumService.discourseThread(origin: "https://forum.example", topicID: 5, fetch: fetch)
        XCTAssertNotNil(thread)
        XCTAssertEqual(thread?.truncated, true)
    }

    func testDiscourseShortBatchTruncates() async {
        let first = #"{"title":"T","post_stream":{"stream":[1,2,3],"posts":[{"id":1,"post_number":1,"username":"op","cooked":"<p>opening</p>"}]}}"#
        let batch = #"{"post_stream":{"posts":[{"id":2,"post_number":2,"username":"amy","cooked":"<p>second</p>"}]}}"#
        let fetch: (URL) async -> Data? = { url in
            if url.absoluteString.contains("/posts.json") { return Data(batch.utf8) }
            return Data(first.utf8)
        }
        let thread = await ForumService.discourseThread(origin: "https://forum.example", topicID: 5, fetch: fetch)
        XCTAssertNotNil(thread)
        XCTAssertEqual(thread?.truncated, true)
    }

    func testDiscourseCompleteBatchDoesNotTruncate() async {
        let first = #"{"title":"T","post_stream":{"stream":[1,2,3],"posts":[{"id":1,"post_number":1,"username":"op","cooked":"<p>opening</p>"}]}}"#
        let batch = #"{"post_stream":{"posts":[{"id":2,"post_number":2,"username":"amy","cooked":"<p>second</p>"},{"id":3,"post_number":3,"username":"bob","cooked":"<p>third</p>"}]}}"#
        let fetch: (URL) async -> Data? = { url in
            if url.absoluteString.contains("/posts.json") { return Data(batch.utf8) }
            return Data(first.utf8)
        }
        let thread = await ForumService.discourseThread(origin: "https://forum.example", topicID: 5, fetch: fetch)
        XCTAssertNotNil(thread)
        XCTAssertEqual(thread?.truncated, false)
    }

    func testRedditFailedMoreChildrenTruncates() async {
        let comment = redditComment(id: "kid", author: "amy", parent: "t3_post1", body: "readable")
        let more = "{\"kind\":\"more\",\"data\":{\"id\":\"m1\",\"parent_id\":\"t3_post1\",\"children\":[\"later1\"]}}"
        let json = """
        [{"data":{"children":[{"kind":"t3","data":{"id":"post1","name":"t3_post1","title":"T","author":"op","selftext":""}}]}},\
        {"data":{"children":[\(comment),\(more)]}}]
        """
        let fetch: (URL) async -> Data? = { url in
            url.absoluteString.contains("morechildren") ? nil : Data(json.utf8)
        }
        let thread = await ForumService.redditThread(subreddit: "podcasts", postID: "post1", fetch: fetch)
        XCTAssertNotNil(thread)
        XCTAssertEqual(thread?.truncated, true)
    }

    func testGroupsIOLaterPageFailureTruncates() async {
        let page1 = """
        <html><body><h1>Weekly show notes</h1>
        <div class="expanded-message"><a class="hidden-xs" href="/g/podcasts/message/111">#1</a>
          <span class="user-chip-name">Amy A</span>
          <div class="user-content"><p>first message</p></div>
        </div>
        <a href="/g/podcasts/topic/999?page=2">Next Page</a>
        </body></html>
        """
        let counter = Counter()
        let fetchText: (URL) async -> (String, URL)? = { url in
            counter.value += 1
            return counter.value == 1 ? (page1, url) : nil
        }
        let thread = await ForumService.groupsIOThread(host: "groups.io", group: "podcasts",
                                                       topicID: 999, messageID: nil, fetchText: fetchText)
        XCTAssertEqual(thread?.comments.count, 1)
        XCTAssertEqual(thread?.truncated, true)
    }

    func testGroupsIOCompleteSecondPageDoesNotTruncate() async {
        let page1 = """
        <html><body><h1>Weekly show notes</h1>
        <div class="expanded-message"><a class="hidden-xs" href="/g/podcasts/message/111">#1</a>
          <span class="user-chip-name">Amy A</span>
          <div class="user-content"><p>first message</p></div>
        </div>
        <a href="/g/podcasts/topic/999?page=2">Next Page</a>
        </body></html>
        """
        let page2 = """
        <html><body><h1>Weekly show notes</h1>
        <div class="expanded-message"><a class="hidden-xs" href="/g/podcasts/message/222">#2</a>
          <span class="user-chip-name">Bob B</span>
          <div class="user-content"><p>second message</p></div>
        </div>
        </body></html>
        """
        let counter = Counter()
        let fetchText: (URL) async -> (String, URL)? = { url in
            counter.value += 1
            return counter.value == 1 ? (page1, url) : (page2, url)
        }
        let thread = await ForumService.groupsIOThread(host: "groups.io", group: "podcasts",
                                                       topicID: 999, messageID: nil, fetchText: fetchText)
        XCTAssertEqual(thread?.comments.count, 2)
        XCTAssertEqual(thread?.truncated, false)
    }
}
