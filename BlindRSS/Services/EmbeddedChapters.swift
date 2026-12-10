// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Foundation

/// Chapters embedded in the media file itself (#16): ID3v2 CHAP frames
/// in MP3s and the Nero `chpl` box (or a QuickTime chapter text track)
/// in M4A/MP4 files. Desktop parity is core/utils.py
/// (_chapters_from_id3, _read_embedded_id3, _embedded_media_chapters)
/// with the Android bounds: remote reads are Range requests capped in
/// bytes and never download the episode, local reads never load a whole
/// file, and malformed or chapter-free media simply yields no chapters.
///
/// Explicit chapter sources stay authoritative: callers only use these
/// parsers when an article has no Podcasting 2.0 chapters document and
/// no chapters yet (see LibraryStore.ensureEmbeddedChapters).
enum EmbeddedChapters {
    /// Desktop _read_embedded_id3 cap.
    static let maxID3TagBytes = 1_000_000
    /// Remote MP4 prefix / moov payload cap.
    static let maxRemoteMetadataBytes = 2_000_000
    /// Local moov payload cap.
    static let maxLocalMoovBytes = 8 * 1024 * 1024
    static let maxChapters = 10_000

    // MARK: Normalization (desktop _normalize_chapters)

    /// Sorts by start, drops invalid timestamps, and folds chapters
    /// sharing a start into one, filling an empty title or link from
    /// the duplicate instead of losing it.
    static func normalize(_ chapters: [ParsedChapter]) -> [ParsedChapter] {
        let valid = chapters.prefix(maxChapters).filter {
            $0.start.isFinite && $0.start >= 0
        }.map {
            ParsedChapter(start: $0.start,
                          title: $0.title.trimmingCharacters(in: .whitespacesAndNewlines),
                          href: $0.href)
        }.sorted { $0.start < $1.start }
        var result: [ParsedChapter] = []
        for chapter in valid {
            if var last = result.last, last.start == chapter.start {
                if last.title.isEmpty { last.title = chapter.title }
                if (last.href ?? "").isEmpty { last.href = chapter.href }
                result[result.count - 1] = last
            } else {
                result.append(chapter)
            }
        }
        return result
    }

    // MARK: MP3 ID3v2 CHAP frames

    /// Chapters from an ID3v2.3/v2.4 tag held in `data` (the leading tag
    /// bytes of the file, as fetched by the bounded readers). Every
    /// offset is bounds-checked; any malformation stops parsing and
    /// returns what was safely read, or nothing.
    static func parseID3Chapters(data: Data) -> [ParsedChapter] {
        let bytes = [UInt8](data)
        guard bytes.count >= 10, bytes.count <= maxID3TagBytes + 64,
              bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33, // "ID3"
              bytes[3] == 3 || bytes[3] == 4 else { return [] }
        let version = Int(bytes[3])
        let flags = bytes[5]
        guard let tagSize = synchsafe(bytes, at: 6) else { return [] }
        var end = 10 + tagSize
        if flags & 0x10 != 0 { end += 10 } // footer present
        end = min(end, bytes.count)
        var pos = 10
        if flags & 0x40 != 0 { // extended header
            if version == 4 {
                guard let extSize = synchsafe(bytes, at: pos), extSize >= 6 else { return [] }
                pos += extSize
            } else {
                guard pos + 4 <= end else { return [] }
                pos += 4 + Int(be32(bytes, at: pos))
            }
            guard pos <= end else { return [] }
        }
        var chapters: [ParsedChapter] = []
        while pos + 10 <= end, chapters.count < maxChapters {
            let id = String(decoding: bytes[pos..<(pos + 4)], as: UTF8.self)
            guard id.allSatisfy({ $0.isLetter || $0.isNumber }), id.first?.isLetter == true else { break }
            let size: Int
            if version == 4 {
                guard let value = synchsafe(bytes, at: pos + 4) else { break }
                size = value
            } else {
                size = Int(be32(bytes, at: pos + 4))
            }
            let payloadStart = pos + 10
            guard size >= 0, payloadStart + size <= end else { break }
            if id == "CHAP", let chapter = parseChapFrame(bytes, range: payloadStart..<(payloadStart + size), version: version) {
                chapters.append(chapter)
            }
            guard size > 0 else { break }
            pos = payloadStart + size
        }
        return normalize(chapters)
    }

    /// One CHAP frame body: element ID (null-terminated), start and end
    /// times in milliseconds, then subframes (TIT2 title, WXXX link).
    private static func parseChapFrame(_ bytes: [UInt8], range: Range<Int>, version: Int) -> ParsedChapter? {
        guard range.lowerBound < range.upperBound else { return nil }
        guard let idEnd = bytes[range].firstIndex(of: 0), idEnd + 9 <= range.upperBound else { return nil }
        let startMs = be32(bytes, at: idEnd + 1)
        var title = ""
        var href: String?
        var pos = idEnd + 9
        while pos + 10 <= range.upperBound {
            let subID = String(decoding: bytes[pos..<(pos + 4)], as: UTF8.self)
            guard subID.allSatisfy({ $0.isLetter || $0.isNumber }) else { break }
            let size: Int
            if version == 4 {
                guard let value = synchsafe(bytes, at: pos + 4) else { break }
                size = value
            } else {
                size = Int(be32(bytes, at: pos + 4))
            }
            let payloadStart = pos + 10
            guard size >= 0, payloadStart + size <= range.upperBound else { break }
            let payload = Array(bytes[payloadStart..<(payloadStart + size)])
            if subID == "TIT2" {
                title = decodeID3Text(payload)
            } else if subID == "WXXX" {
                href = decodeWXXX(payload)
            } else if subID == "WOAR" || subID == "WCOM" || subID == "WPUB" {
                if href == nil { href = decodeID3Text(payload) }
            }
            guard size > 0 else { break }
            pos = payloadStart + size
        }
        return ParsedChapter(start: Double(startMs) / 1000.0, title: title, href: href)
    }

    /// Text-frame decoding by the ID3 encoding byte (0 Latin-1,
    /// 1 UTF-16 with BOM, 2 UTF-16BE, 3 UTF-8).
    static func decodeID3Text(_ payload: [UInt8]) -> String {
        decodeID3TextRaw(payload)
            .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
    }

    /// Untrimmed decoding, for WXXX where a leading empty description
    /// is itself a separator that must survive.
    private static func decodeID3TextRaw(_ payload: [UInt8]) -> String {
        guard let encoding = payload.first else { return "" }
        let body = Array(payload.dropFirst())
        switch encoding {
        case 1:
            return String(bytes: body, encoding: .utf16) ?? ""
        case 2:
            return String(bytes: body, encoding: .utf16BigEndian) ?? ""
        case 0:
            return String(bytes: body, encoding: .isoLatin1)
                ?? String(decoding: body, as: UTF8.self)
        default:
            return String(decoding: body, as: UTF8.self)
        }
    }

    /// WXXX body: encoding byte, null-terminated description, then URL.
    private static func decodeWXXX(_ payload: [UInt8]) -> String? {
        guard let encoding = payload.first else { return nil }
        if encoding == 1 || encoding == 2 {
            // Decode whole frame as text; description ends at first NUL.
            let text = decodeID3TextRaw(payload)
            let parts = text.split(separator: "\0", omittingEmptySubsequences: false)
            guard parts.count > 1 else { return nil }
            let url = parts.dropFirst().joined(separator: "\0")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return url.isEmpty ? nil : url
        }
        guard let split = payload.dropFirst().firstIndex(of: 0) else { return nil }
        let urlBytes = Array(payload[(split + 1)...])
        let url = (String(bytes: urlBytes, encoding: .isoLatin1) ?? String(decoding: urlBytes, as: UTF8.self))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? nil : url
    }

    // MARK: Byte helpers

    static func be32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        guard offset + 4 <= bytes.count else { return 0 }
        return (UInt32(bytes[offset]) << 24) | (UInt32(bytes[offset + 1]) << 16)
            | (UInt32(bytes[offset + 2]) << 8) | UInt32(bytes[offset + 3])
    }

    static func be64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        guard offset + 8 <= bytes.count else { return 0 }
        var value: UInt64 = 0
        for index in 0..<8 { value = (value << 8) | UInt64(bytes[offset + index]) }
        return value
    }

    /// Synchsafe integer (each byte contributes 7 bits), or nil when a
    /// high bit is set, which marks the tag/frame malformed.
    static func synchsafe(_ bytes: [UInt8], at offset: Int) -> Int? {
        guard offset + 4 <= bytes.count else { return nil }
        var value = 0
        for index in 0..<4 {
            let byte = bytes[offset + index]
            guard byte & 0x80 == 0 else { return nil }
            value = (value << 7) | Int(byte)
        }
        return value
    }

    /// Total on-disk size of the ID3 tag starting `data`, footer included.
    static func id3TagTotalSize(data: Data) -> Int? {
        let bytes = [UInt8](data)
        guard bytes.count >= 10, bytes[0] == 0x49, bytes[1] == 0x44, bytes[2] == 0x33,
              let tagSize = synchsafe(bytes, at: 6) else { return nil }
        let total = 10 + tagSize + (bytes[5] & 0x10 != 0 ? 10 : 0)
        return total > 10 ? total : nil
    }

    // MARK: MP4/M4A chapters (Nero chpl, QuickTime chapter track)

    private struct Box {
        var type: String
        var start: Int
        var payloadStart: Int
        var end: Int
    }

    /// Immediate child boxes of a range, stopping at the first header
    /// that is truncated or implausible.
    private static func boxes(in bytes: [UInt8], range: Range<Int>) -> [Box] {
        var result: [Box] = []
        var pos = range.lowerBound
        while pos + 8 <= range.upperBound, result.count < 10_000 {
            let size32 = be32(bytes, at: pos)
            let type = String(decoding: bytes[(pos + 4)..<(pos + 8)], as: UTF8.self)
            var headerSize = 8
            var size = Int(size32)
            if size32 == 1 {
                guard pos + 16 <= range.upperBound else { break }
                let large = be64(bytes, at: pos + 8)
                guard large >= 16, large <= UInt64(Int.max) else { break }
                size = Int(large)
                headerSize = 16
            } else if size32 == 0 {
                size = range.upperBound - pos
            }
            guard size >= headerSize, pos + size <= range.upperBound else { break }
            result.append(Box(type: type, start: pos, payloadStart: pos + headerSize, end: pos + size))
            pos += size
        }
        return result
    }

    private static func childBox(in bytes: [UInt8], parent: Box, type: String) -> Box? {
        boxes(in: bytes, range: parent.payloadStart..<parent.end).first { $0.type == type }
    }

    /// Chapters from MP4/M4A bytes (mutagen MP4.chapters parity): the
    /// Nero `moov.udta.chpl` box first, then a QuickTime chapter track
    /// referencing a text track. Chapter-free or malformed input is [].
    static func parseMP4Chapters(data: Data) -> [ParsedChapter] {
        let bytes = [UInt8](data)
        guard bytes.count >= 8, bytes.count <= 32 * 1024 * 1024,
              let moov = boxes(in: bytes, range: 0..<bytes.count).first(where: { $0.type == "moov" })
        else { return [] }
        let moovChildren = boxes(in: bytes, range: moov.payloadStart..<moov.end)
        if let mvhd = moovChildren.first(where: { $0.type == "mvhd" }),
           let timescale = versionedTimescale(bytes, in: mvhd),
           let udta = moovChildren.first(where: { $0.type == "udta" }),
           let chpl = childBox(in: bytes, parent: udta, type: "chpl"),
           let chapters = parseChpl(bytes, range: chpl.payloadStart..<chpl.end, timescale: timescale),
           !chapters.isEmpty {
            return chapters
        }
        return quickTimeChapters(bytes: bytes, moovChildren: moovChildren)
    }

    /// mvhd/mdhd timescale field: after version/flags and the creation
    /// and modification dates (4 bytes each in v0, 8 each in v1).
    private static func versionedTimescale(_ bytes: [UInt8], in box: Box) -> UInt32? {
        guard box.payloadStart < box.end else { return nil }
        let offset = bytes[box.payloadStart] == 1 ? box.payloadStart + 20 : box.payloadStart + 12
        guard offset + 4 <= box.end else { return nil }
        let value = be32(bytes, at: offset)
        return value > 0 ? value : nil
    }

    /// tkhd track id (after version/flags and the two dates).
    private static func trackID(ofTkhd bytes: [UInt8], in box: Box) -> UInt32? {
        guard box.payloadStart < box.end else { return nil }
        let offset = bytes[box.payloadStart] == 1 ? box.payloadStart + 20 : box.payloadStart + 12
        guard offset + 4 <= box.end else { return nil }
        return be32(bytes, at: offset)
    }

    /// Nero chpl payload: version/flags (4), reserved (4), chapter
    /// count, then per chapter a 64-bit timestamp, a 1-byte title
    /// length, and the UTF-8 title. The count is a 64-bit field in
    /// writers such as MP4Box; mutagen reads a single byte at the same
    /// offset with entries following immediately, so both layouts are
    /// tried and the first that fully validates wins. Timestamps are
    /// in hundredths of a millisecond of movie timescale, following
    /// mutagen: seconds = raw / 10000 / timescale.
    private static func parseChpl(_ bytes: [UInt8], range: Range<Int>, timescale: UInt32) -> [ParsedChapter]? {
        let payload = Array(bytes[range])
        guard payload.count >= 9, payload[0] == 1, timescale > 0 else { return nil }
        func attempt(entriesStart: Int, count: UInt64) -> [ParsedChapter]? {
            guard count >= 1, count <= UInt64(maxChapters),
                  Int(count) * 9 <= payload.count - entriesStart else { return nil }
            var pos = entriesStart
            var chapters: [ParsedChapter] = []
            for _ in 0..<Int(count) {
                guard pos + 9 <= payload.count else { return nil }
                let raw = be64(payload, at: pos)
                pos += 8
                let titleLength = Int(payload[pos])
                pos += 1
                guard pos + titleLength <= payload.count else { return nil }
                let title = String(decoding: payload[pos..<(pos + titleLength)], as: UTF8.self)
                pos += titleLength
                chapters.append(ParsedChapter(
                    start: Double(raw) / 10_000.0 / Double(timescale), title: title, href: nil))
            }
            return normalize(chapters)
        }
        if payload.count >= 16, let byCount64 = attempt(entriesStart: 16, count: be64(payload, at: 8)) {
            return byCount64
        }
        return attempt(entriesStart: 9, count: UInt64(payload[8]))
    }

    /// QuickTime form: a track whose sample description has a `chap`
    /// entry naming a text track; that text track's samples are the
    /// chapter titles at their sample times. Strictly validated, so a
    /// lyrics text track without a chap reference is never mistaken
    /// for chapters.
    private static func quickTimeChapters(bytes: [UInt8], moovChildren: [Box]) -> [ParsedChapter] {
        var referencedID: UInt32?
        var trakByID: [UInt32: Box] = [:]
        for trak in moovChildren where trak.type == "trak" {
            if let tkhd = childBox(in: bytes, parent: trak, type: "tkhd"),
               let id = trackID(ofTkhd: bytes, in: tkhd) {
                trakByID[id] = trak
            }
            if referencedID == nil,
               let mdia = childBox(in: bytes, parent: trak, type: "mdia"),
               let minf = childBox(in: bytes, parent: mdia, type: "minf"),
               let stbl = childBox(in: bytes, parent: minf, type: "stbl"),
               let stsd = childBox(in: bytes, parent: stbl, type: "stsd") {
                referencedID = chapReference(bytes: bytes, stsd: stsd)
            }
        }
        guard let referencedID, let textTrak = trakByID[referencedID] else { return [] }
        return parseTextTrack(bytes: bytes, trak: textTrak)
    }

    private static func chapReference(bytes: [UInt8], stsd: Box) -> UInt32? {
        let start = stsd.payloadStart
        guard start + 8 <= stsd.end else { return nil }
        let entryCount = min(Int(be32(bytes, at: start + 4)), 1000)
        var pos = start + 8
        for _ in 0..<entryCount {
            guard pos + 8 <= stsd.end else { return nil }
            let size = Int(be32(bytes, at: pos))
            let type = String(decoding: bytes[(pos + 4)..<(pos + 8)], as: UTF8.self)
            guard size >= 8, pos + size <= stsd.end else { return nil }
            if type == "chap", size >= 20 {
                return be32(bytes, at: pos + 16)
            }
            pos += size
        }
        return nil
    }

    private static func parseTextTrack(bytes: [UInt8], trak: Box) -> [ParsedChapter] {
        guard let mdia = childBox(in: bytes, parent: trak, type: "mdia"),
              let mdhd = childBox(in: bytes, parent: mdia, type: "mdhd"),
              let timescale = versionedTimescale(bytes, in: mdhd), timescale > 0,
              let minf = childBox(in: bytes, parent: mdia, type: "minf"),
              let stbl = childBox(in: bytes, parent: minf, type: "stbl"),
              let stts = childBox(in: bytes, parent: stbl, type: "stts"),
              let stsz = childBox(in: bytes, parent: stbl, type: "stsz"),
              let stsc = childBox(in: bytes, parent: stbl, type: "stsc")
        else { return [] }
        let chunkOffsets: [UInt64]
        if let stco = childBox(in: bytes, parent: stbl, type: "stco") {
            chunkOffsets = tableU32(bytes, in: stco)
        } else if let co64 = childBox(in: bytes, parent: stbl, type: "co64") {
            chunkOffsets = tableU64(bytes, in: co64)
        } else {
            return []
        }
        guard !chunkOffsets.isEmpty else { return [] }
        // Sample sizes.
        guard stsz.payloadStart + 12 <= stsz.end else { return [] }
        let uniformSize = Int(be32(bytes, at: stsz.payloadStart + 4))
        let sampleCount = Int(be32(bytes, at: stsz.payloadStart + 8))
        guard sampleCount >= 0, sampleCount <= maxChapters else { return [] }
        var sizes: [Int] = []
        if uniformSize > 0 {
            sizes = Array(repeating: uniformSize, count: sampleCount)
        } else {
            guard stsz.payloadStart + 12 + sampleCount * 4 <= stsz.end else { return [] }
            sizes = (0..<sampleCount).map { Int(be32(bytes, at: stsz.payloadStart + 12 + $0 * 4)) }
        }
        // Sample start times from stts.
        guard stts.payloadStart + 8 <= stts.end else { return [] }
        let runCount = min(Int(be32(bytes, at: stts.payloadStart + 4)), 10_000)
        guard stts.payloadStart + 8 + runCount * 8 <= stts.end else { return [] }
        var starts: [UInt64] = []
        var cursor: UInt64 = 0
        for run in 0..<runCount {
            let at = stts.payloadStart + 8 + run * 8
            let count = Int(be32(bytes, at: at))
            let delta = UInt64(be32(bytes, at: at + 4))
            guard starts.count + count <= maxChapters else { return [] }
            for _ in 0..<count {
                starts.append(cursor)
                cursor += delta
            }
        }
        guard starts.count == sampleCount, sampleCount > 0 else { return [] }
        // Chunk runs from stsc.
        guard stsc.payloadStart + 8 <= stsc.end else { return [] }
        let stscCount = min(Int(be32(bytes, at: stsc.payloadStart + 4)), 10_000)
        guard stsc.payloadStart + 8 + stscCount * 12 <= stsc.end else { return [] }
        let runs: [(firstChunk: Int, samplesPerChunk: Int)] = (0..<stscCount).map { index in
            let at = stsc.payloadStart + 8 + index * 12
            return (Int(be32(bytes, at: at)), Int(be32(bytes, at: at + 4)))
        }
        func samplesPerChunk(chunk: Int) -> Int {
            var value = runs.first?.samplesPerChunk ?? 0
            for run in runs where run.firstChunk <= chunk + 1 { value = run.samplesPerChunk }
            return value
        }
        var chapters: [ParsedChapter] = []
        var chunkIndex = 0
        var remainingInChunk = samplesPerChunk(chunk: 0)
        var offsetInChunk = 0
        for sample in 0..<sampleCount {
            while remainingInChunk == 0 {
                chunkIndex += 1
                guard chunkIndex < chunkOffsets.count else { return normalize(chapters) }
                remainingInChunk = samplesPerChunk(chunk: chunkIndex)
                offsetInChunk = 0
            }
            let fileOffset = chunkOffsets[chunkIndex] + UInt64(offsetInChunk)
            guard fileOffset < UInt64(bytes.count) else { return normalize(chapters) }
            let size = sizes[sample]
            let from = Int(fileOffset)
            let to = min(from + size, bytes.count)
            guard from < to else { return normalize(chapters) }
            let title = decodeTextSample(Array(bytes[from..<to]))
            chapters.append(ParsedChapter(
                start: Double(starts[sample]) / Double(timescale), title: title, href: nil))
            offsetInChunk += size
            remainingInChunk -= 1
        }
        return normalize(chapters)
    }

    private static func tableU32(_ bytes: [UInt8], in box: Box) -> [UInt64] {
        guard box.payloadStart + 8 <= box.end else { return [] }
        let count = min(Int(be32(bytes, at: box.payloadStart + 4)), 100_000)
        guard box.payloadStart + 8 + count * 4 <= box.end else { return [] }
        return (0..<count).map { UInt64(be32(bytes, at: box.payloadStart + 8 + $0 * 4)) }
    }

    private static func tableU64(_ bytes: [UInt8], in box: Box) -> [UInt64] {
        guard box.payloadStart + 8 <= box.end else { return [] }
        let count = min(Int(be32(bytes, at: box.payloadStart + 4)), 100_000)
        guard box.payloadStart + 8 + count * 8 <= box.end else { return [] }
        return (0..<count).map { be64(bytes, at: box.payloadStart + 8 + $0 * 8) }
    }

    /// QuickTime text sample: optional 2-byte length prefix, UTF-16
    /// when a BOM says so, otherwise UTF-8 (Latin-1 fallback).
    private static func decodeTextSample(_ sample: [UInt8]) -> String {
        var body = sample
        if body.count >= 2 {
            if body[0] == 0xFE && body[1] == 0xFF {
                return (String(bytes: Array(body.dropFirst(2)), encoding: .utf16BigEndian) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            }
            if body[0] == 0xFF && body[1] == 0xFE {
                return (String(bytes: Array(body.dropFirst(2)), encoding: .utf16LittleEndian) ?? "")
                    .trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
            }
            let declared = (Int(body[0]) << 8) | Int(body[1])
            if declared == body.count - 2 { body = Array(body.dropFirst(2)) }
        }
        let text = String(bytes: body, encoding: .utf8) ?? String(bytes: body, encoding: .isoLatin1) ?? ""
        return text.trimmingCharacters(in: .whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
    }

    // MARK: Bounded fetchers

    static func isMP3Media(mediaURL: String, mediaType: String?) -> Bool {
        let type = (mediaType ?? "").lowercased()
        if type == "audio/mpeg" || type == "audio/mp3" || type == "audio/mpg" { return true }
        return URL(string: mediaURL)?.pathExtension.lowercased() == "mp3"
    }

    static func isMP4Media(mediaURL: String, mediaType: String?) -> Bool {
        let type = (mediaType ?? "").lowercased()
        if type == "audio/mp4" || type == "audio/x-m4a" || type == "video/mp4" || type == "audio/m4a" { return true }
        let ext = URL(string: mediaURL)?.pathExtension.lowercased() ?? ""
        return ["m4a", "m4b", "mp4", "m4v"].contains(ext)
    }

    private static func rangeRequest(url: URL, byteRange: String) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpShouldHandleCookies = false
        request.timeoutInterval = 12
        request.setValue(byteRange, forHTTPHeaderField: "Range")
        return request
    }

    /// Embedded chapters for remote media, with bounded Range reads:
    /// the ID3 header then the declared tag for MP3; a prefix plus, when
    /// the prefix locates it, the moov box alone for MP4. Never a full
    /// download. Chapter-free or unsupported media yields [].
    static func fetchEmbeddedChapters(mediaURL: String, mediaType: String?) async -> [ParsedChapter] {
        // Direct fetch from the media's own host (finding 1): the
        // strict archive-disclosure gate would block signed enclosure
        // URLs, which are meant for that host. Range requests carry no
        // cookies (httpShouldHandleCookies is false in rangeRequest)
        // and no credentials, so a redirect carries only the Range
        // header to the redirect target.
        guard PodcastArchive.isDirectlyFetchableURL(mediaURL), let url = URL(string: mediaURL) else { return [] }
        if isMP3Media(mediaURL: mediaURL, mediaType: mediaType) {
            let header = await PodcastArchive.dataPrefix(
                request: rangeRequest(url: url, byteRange: "bytes=0-9"),
                maxBytes: 10, session: .shared)
            guard let header, let total = id3TagTotalSize(data: header), total <= maxID3TagBytes else { return [] }
            guard let tag = await PodcastArchive.dataPrefix(
                request: rangeRequest(url: url, byteRange: "bytes=0-\(total - 1)"),
                maxBytes: total, session: .shared) else { return [] }
            return parseID3Chapters(data: tag)
        }
        if isMP4Media(mediaURL: mediaURL, mediaType: mediaType) {
            return await fetchRemoteMP4Chapters(url: url)
        }
        return []
    }

    private static func fetchRemoteMP4Chapters(url: URL) async -> [ParsedChapter] {
        let prefixBytes = 256 * 1024
        guard let prefix = await PodcastArchive.dataPrefix(
            request: rangeRequest(url: url, byteRange: "bytes=0-\(prefixBytes - 1)"),
            maxBytes: prefixBytes, session: .shared) else { return [] }
        let chapters = parseMP4Chapters(data: prefix)
        if !chapters.isEmpty { return chapters }
        // moov commonly sits at the end, behind one large mdat. The
        // prefix walk knows its offset and declared size; fetch exactly
        // that box when it fits the bound, nothing more.
        guard let moov = locateMoov(inPrefix: [UInt8](prefix)),
              moov.size >= 16, moov.size <= maxRemoteMetadataBytes,
              moov.offset + moov.size > prefix.count,
              let moovData = await PodcastArchive.dataPrefix(
                request: rangeRequest(url: url, byteRange: "bytes=\(moov.offset)-\(moov.offset + moov.size - 1)"),
                maxBytes: moov.size, session: .shared)
        else { return [] }
        return parseMP4Chapters(data: moovData)
    }

    /// First moov box header visible in a prefix: its offset and
    /// declared size, even when the box extends past the prefix.
    private static func locateMoov(inPrefix bytes: [UInt8]) -> (offset: Int, size: Int)? {
        var pos = 0
        while pos + 8 <= bytes.count {
            let size32 = be32(bytes, at: pos)
            let type = String(decoding: bytes[(pos + 4)..<(pos + 8)], as: UTF8.self)
            var size = Int(size32)
            var headerSize = 8
            if size32 == 1 {
                guard pos + 16 <= bytes.count else { return nil }
                let large = be64(bytes, at: pos + 8)
                guard large <= UInt64(Int.max) else { return nil }
                size = Int(large)
                headerSize = 16
            }
            if type == "moov", size >= headerSize { return (pos, size) }
            guard size >= headerSize else { return nil }
            pos += size
            if size32 == 0 { return nil }
        }
        return nil
    }

    /// Embedded chapters for a downloaded file, reading only the ID3
    /// tag (MP3) or the moov box (MP4), located by walking top-level
    /// box headers. The file itself is never loaded whole unless it is
    /// already within the moov cap.
    static func localFileChapters(url: URL, mediaType: String?) -> [ParsedChapter] {
        let path = url.path
        let ext = url.pathExtension.lowercased()
        let mediaString = path
        if isMP3Media(mediaURL: mediaString, mediaType: mediaType) || ext == "mp3" {
            guard let data = readFilePrefix(url: url, maxBytes: maxID3TagBytes) else { return [] }
            return parseID3Chapters(data: data)
        }
        guard isMP4Media(mediaURL: mediaString, mediaType: mediaType) || ["m4a", "m4b", "mp4", "m4v"].contains(ext) else { return [] }
        guard let handle = try? FileHandle(forReadingFrom: url) else { return [] }
        defer { try? handle.close() }
        let fileSize = (try? handle.seekToEnd()) ?? 0
        if fileSize <= UInt64(maxLocalMoovBytes) {
            guard (try? handle.seek(toOffset: 0)) != nil,
                  let data = readHandle(handle, upToCount: Int(fileSize)) else { return [] }
            return parseMP4Chapters(data: data)
        }
        var offset: UInt64 = 0
        for _ in 0..<1000 {
            guard offset + 8 <= fileSize, (try? handle.seek(toOffset: offset)) != nil,
                  let headerData = readHandle(handle, upToCount: 16),
                  headerData.count >= 8 else { return [] }
            let header = [UInt8](headerData)
            let size32 = be32(header, at: 0)
            let type = String(decoding: header[4..<8], as: UTF8.self)
            var size = UInt64(size32)
            if size32 == 1 {
                guard header.count >= 16 else { return [] }
                size = be64(header, at: 8)
            }
            if type == "moov" {
                guard size >= 8, size <= UInt64(maxLocalMoovBytes),
                      (try? handle.seek(toOffset: offset)) != nil,
                      let moovData = readHandle(handle, upToCount: Int(size)) else { return [] }
                return parseMP4Chapters(data: moovData)
            }
            if size32 == 0 || size < 8 { return [] }
            offset += size
        }
        return []
    }

    private static func readHandle(_ handle: FileHandle, upToCount count: Int) -> Data? {
        do { return try handle.read(upToCount: count) } catch { return nil }
    }

    private static func readFilePrefix(url: URL, maxBytes: Int) -> Data? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        return readHandle(handle, upToCount: maxBytes)
    }
}
