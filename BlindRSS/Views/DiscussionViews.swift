// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftUI

/// Complete discussion thread in the reader (issue #5): attributed
/// posts and nested replies in reading order. Every comment is one
/// accessibility element whose label announces author, text, and
/// depth on every comment (the predictable choice), names the parent
/// author when the parent is loaded, and calls out deleted-comment
/// placeholders whose replies stay in place. Replies carry a
/// VoiceOver custom action, "Jump to parent comment", which scrolls
/// and moves focus to the parent — repeatable from deep in a thread
/// all the way back up. No ScrollView of its own: it embeds in the
/// reader's continuous scroll, and AccessibilityFocusState scrolls
/// the focused element into view.
struct DiscussionCommentsView: View {
    let thread: ForumService.Thread
    @AccessibilityFocusState private var focusedCommentKey: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if !thread.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(thread.title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                    .accessibilityLabel(thread.title)
            }
            if !thread.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Text(thread.body)
                    .textSelection(.enabled)
                    .accessibilityLabel("\(thread.author.isEmpty ? "Original post" : "Original post by \(thread.author)"): \(thread.body)")
            }
            ForEach(Array(thread.comments.enumerated()), id: \.offset) { index, comment in
                commentView(comment, at: index)
            }
            if thread.truncated {
                Text(ForumService.truncatedNote)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(ForumService.truncatedNote)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    /// Stable per-comment key for focus: the source ID when the
    /// source carried one, else the position in reading order.
    private func key(for comment: ForumService.ThreadLine, at index: Int) -> String {
        comment.id.isEmpty ? "comment-\(index)" : "comment-\(comment.id)"
    }

    // Named commentIndex, not index: commentView's `index` parameter
    // (an Int) shadows a method called index(ofID:) at its call sites.
    private func commentIndex(ofID id: String) -> Int? {
        thread.comments.firstIndex { $0.id == id }
    }

    private func commentView(_ comment: ForumService.ThreadLine, at index: Int) -> some View {
        let parent = ForumService.parent(of: comment, in: thread)
        let label = ForumService.spokenLabel(for: comment, in: thread)
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(comment.depth > 0 ? "Level \(comment.depth)" : "Top-level comment") · \(comment.author)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
            Text(comment.text)
                .textSelection(.enabled)
        }
        .padding(.leading, CGFloat(min(comment.depth, 10)) * 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(key(for: comment, at: index))
        .accessibilityElement(children: .combine)
        .accessibilityLabel(label)
        .accessibilityHint(parent.map { "Custom actions include Jump to parent comment, by \($0.author)." }
            ?? (comment.parentID.isEmpty
                ? "Top-level comment."
                : "Its parent comment is not in the loaded part of this discussion."))
        .accessibilityFocused($focusedCommentKey, equals: key(for: comment, at: index))
        // SwiftUI's View has no accessibilityCustomAction(_:_:) member in
        // this SDK (that name is not a SwiftUI View API here; both the
        // stored-view and ViewModifier-Content call sites failed with
        // "some View has no member"). Named actions go through the
        // accessibilityActions builder instead, as in ArticleListView.
        // The action is present only when the parent comment is actually
        // loaded, so a reply whose parent was cut by a cap offers no
        // action that goes nowhere.
        .accessibilityActions {
            if let parent {
                Button {
                    guard let parentIndex = commentIndex(ofID: parent.id) else { return }
                    focusedCommentKey = key(for: parent, at: parentIndex)
                    Announcer.announce("Parent comment by \(parent.author), level \(parent.depth).")
                } label: {
                    Text("Jump to parent comment")
                }
            }
        }
    }
}
