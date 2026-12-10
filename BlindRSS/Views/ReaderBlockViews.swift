// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import SwiftUI

extension ReaderBlock {
    /// VoiceOver traits for one reader block. Headings (h1-h6, and table
    /// rows made only of header cells) carry the header trait, so they
    /// are in the Headings rotor; paragraphs, list items, quotes, and
    /// data rows are plain text. Kept here, not inline in the view, so
    /// the unit tests check the same mapping the reader renders
    /// (issue #62).
    var accessibilityTraits: AccessibilityTraits { isHeading ? .isHeader : [] }
}

/// The article body in the reader: one VoiceOver element per block, in
/// document order, so a long article can be moved through by paragraph
/// and by heading. Never combine these into one element: VoiceOver would
/// read the whole article as a single stop.
struct ReaderBlocksView: View {
    let blocks: [ReaderBlock]

    var body: some View {
        ForEach(Array(blocks.enumerated()), id: \.offset) { _, block in
            ReaderBlockText(block: block)
        }
    }
}

/// One reader block: a heading or one paragraph.
struct ReaderBlockText: View {
    let block: ReaderBlock

    var body: some View {
        Text(block.text)
            .font(block.isHeading ? .headline : .body)
            .accessibilityAddTraits(block.accessibilityTraits)
            .textSelection(.enabled)
    }
}
