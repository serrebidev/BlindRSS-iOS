// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import XCTest

/// Issue #21: the Cast relay's pure rules (token scoping, range
/// parsing, request heads), the handoff state machine's
/// confirm/fail/timeout recovery, position mapping, and URL
/// classification. Everything here is CastRelay.swift logic with no
/// View or Google Cast types, matching the test target's sources.
final class CastRangeTests: XCTestCase {
    func testParsesDesktopForms() {
        XCTAssertEqual(CastByteRange.parse("bytes=0-99", size: 1000)?.start, 0)
        XCTAssertEqual(CastByteRange.parse("bytes=0-99", size: 1000)?.end, 99)
        XCTAssertEqual(CastByteRange.parse("bytes=100-", size: 1000)?.start, 100)
        XCTAssertEqual(CastByteRange.parse("bytes=100-", size: 1000)?.end, 999)
        XCTAssertEqual(CastByteRange.parse("bytes=-50", size: 1000)?.start, 950)
        XCTAssertEqual(CastByteRange.parse("bytes=-50", size: 1000)?.end, 999)
        XCTAssertEqual(CastByteRange.parse("bytes=-5000", size: 1000)?.start, 0)
        XCTAssertEqual(CastByteRange.parse("bytes=990-5000", size: 1000)?.end, 999)
        XCTAssertEqual(CastByteRange.parse("Bytes=0-0", size: 1000)?.end, 0)
    }

    func testRejectsInvalidOrUnsupported() {
        XCTAssertNil(CastByteRange.parse(nil, size: 1000))
        XCTAssertNil(CastByteRange.parse("", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=-", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=-0", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=100-50", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=1000-1001", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=0-99,200-299", size: 1000))
        XCTAssertNil(CastByteRange.parse("items=0-99", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=a-b", size: 1000))
        XCTAssertNil(CastByteRange.parse("bytes=0-99", size: 0))
    }
}

final class CastTokenTests: XCTestCase {
    func testGeneratedTokenShape() {
        let token = CastToken.generate()
        XCTAssertEqual(token.count, 64)
        XCTAssertTrue(token.allSatisfy { $0.isHexDigit })
        XCTAssertNotEqual(token, CastToken.generate())
    }

    func testValidation() {
        let token = CastToken.generate()
        XCTAssertTrue(CastToken.isValid(supplied: token, expected: token))
        XCTAssertFalse(CastToken.isValid(supplied: nil, expected: token))
        XCTAssertFalse(CastToken.isValid(supplied: "", expected: token))
        XCTAssertFalse(CastToken.isValid(supplied: token, expected: ""))
        XCTAssertFalse(CastToken.isValid(supplied: String(token.dropLast()), expected: token))
        var wrong = token
        wrong.replaceSubrange(wrong.startIndex...wrong.startIndex, with: wrong.first == "0" ? "1" : "0")
        XCTAssertFalse(CastToken.isValid(supplied: wrong, expected: token))
    }
}

final class CastHTTPParserTests: XCTestCase {
    func testParsesRequestHead() {
        let head = "GET /abc123/media HTTP/1.1\r\nHost: 192.168.1.5:9\r\nRange: bytes=10-19\r\n\r\n"
        let data = Data(head.utf8)
        XCTAssertEqual(CastHTTPParser.headEnd(in: data), data.count)
        let request = CastHTTPParser.parse(data)
        XCTAssertEqual(request?.method, "GET")
        XCTAssertEqual(request?.path, "/abc123/media")
        XCTAssertEqual(request?.range, "bytes=10-19")
        XCTAssertEqual(request?.headers["host"], "192.168.1.5:9")
    }

    func testIncompleteHeadIsNil() {
        let data = Data("GET /x/media HTTP/1.1\r\nHost: a\r\n".utf8)
        XCTAssertNil(CastHTTPParser.headEnd(in: data))
        XCTAssertNil(CastHTTPParser.parse(data))
        XCTAssertNil(CastHTTPParser.parse(Data("nonsense\r\n\r\n".utf8)))
    }

    func testOnlyTheTokenMediaPathIsAuthorized() {
        let token = CastToken.generate()
        XCTAssertTrue(CastHTTPParser.isAuthorizedPath("/\(token)/media", token: token))
        XCTAssertFalse(CastHTTPParser.isAuthorizedPath("/media", token: token))
        XCTAssertFalse(CastHTTPParser.isAuthorizedPath("/wrong/media", token: token))
        XCTAssertFalse(CastHTTPParser.isAuthorizedPath("/\(token)/file", token: token))
        XCTAssertFalse(CastHTTPParser.isAuthorizedPath("/\(token)/media/extra", token: token))
        XCTAssertFalse(CastHTTPParser.isAuthorizedPath("/\(token)/../media", token: token))
        XCTAssertFalse(CastHTTPParser.isAuthorizedPath("", token: token))
    }

    func testQueryStringIsStrippedFromPath() {
        let data = Data("HEAD /tok/media?x=1 HTTP/1.1\r\n\r\n".utf8)
        XCTAssertEqual(CastHTTPParser.parse(data)?.path, "/tok/media")
    }
}

final class CastURLClassifierTests: XCTestCase {
    func testLocalFileWins() {
        let local = URL(fileURLWithPath: "/tmp/ep.mp3")
        let remote = URL(string: "https://example.com/ep.mp3")
        XCTAssertEqual(CastURLClassifier.classify(localFileURL: local, remoteURL: remote, headers: [:]),
                       .localFile(local))
    }

    func testLoopbackAndHeadersTakeTheRelay() {
        let loopback = URL(string: "http://127.0.0.1:8080/ep.mp3")
        XCTAssertEqual(CastURLClassifier.classify(localFileURL: nil, remoteURL: loopback, headers: [:]),
                       .remoteViaRelay(loopback!, headers: [:]))
        let localHost = URL(string: "http://localhost/ep.mp3")
        XCTAssertEqual(CastURLClassifier.classify(localFileURL: nil, remoteURL: localHost, headers: [:]),
                       .remoteViaRelay(localHost!, headers: [:]))
        let remote = URL(string: "https://example.com/ep.mp3")
        let headers = ["Authorization": "Bearer secret"]
        XCTAssertEqual(CastURLClassifier.classify(localFileURL: nil, remoteURL: remote, headers: headers),
                       .remoteViaRelay(remote!, headers: headers))
    }

    func testPublicRemoteGoesDirect() {
        let remote = URL(string: "https://example.com/ep.mp3")
        XCTAssertEqual(CastURLClassifier.classify(localFileURL: nil, remoteURL: remote, headers: [:]),
                       .publicRemote(remote!))
        let plainHTTP = URL(string: "http://example.com/ep.mp3")
        XCTAssertEqual(CastURLClassifier.classify(localFileURL: nil, remoteURL: plainHTTP, headers: [:]),
                       .publicRemote(plainHTTP!))
    }

    func testUncastableSourcesAreNil() {
        XCTAssertNil(CastURLClassifier.classify(localFileURL: nil, remoteURL: nil, headers: [:]))
        XCTAssertNil(CastURLClassifier.classify(
            localFileURL: nil, remoteURL: URL(string: "ftp://example.com/ep.mp3"), headers: [:]))
        XCTAssertNil(CastURLClassifier.classify(
            localFileURL: nil, remoteURL: URL(string: "magnet:?xt=urn:btih:x"), headers: [:]))
    }

    func testUpstreamHeadersDropHopByHopAndForwardRange() {
        let stored = [
            "Authorization": "Bearer secret",
            "Host": "example.com",
            "Connection": "keep-alive",
            "Accept-Encoding": "gzip",
        ]
        let result = CastURLClassifier.upstreamHeaders(stored: stored, requestRange: "bytes=5-9")
        XCTAssertEqual(result["Authorization"], "Bearer secret")
        XCTAssertNil(result["Host"])
        XCTAssertNil(result["Connection"])
        XCTAssertEqual(result["Accept-Encoding"], "identity")
        XCTAssertEqual(result["Range"], "bytes=5-9")
        XCTAssertNotNil(result["User-Agent"])
    }
}

final class CastPositionTests: XCTestCase {
    func testClamping() {
        XCTAssertEqual(CastPosition.clamped(30, duration: 100), 30)
        XCTAssertEqual(CastPosition.clamped(-5, duration: 100), 0)
        XCTAssertEqual(CastPosition.clamped(150, duration: 100), 100)
        XCTAssertEqual(CastPosition.clamped(150, duration: 0), 150)
        XCTAssertEqual(CastPosition.clamped(.nan, duration: 100), 0)
        XCTAssertEqual(CastPosition.clamped(.infinity, duration: 100), 0)
    }
}

final class CastHandoffMachineTests: XCTestCase {
    func testConfirmMakesActiveAndTracksRecoverPosition() {
        let machine = CastHandoffMachine()
        XCTAssertTrue(machine.begin(position: 42, now: 100))
        XCTAssertTrue(machine.isHandingOff)
        XCTAssertEqual(machine.recoverPosition, 42)
        XCTAssertTrue(machine.confirmLoad(position: 43, duration: 600, isPlaying: true))
        XCTAssertTrue(machine.isActive)
        machine.updateStatus(position: 500, duration: 600, isPlaying: true)
        XCTAssertEqual(machine.finish(), 500)
        XCTAssertEqual(machine.state, .idle)
        XCTAssertFalse(machine.isCasting)
    }

    func testFailLoadRecoversAtHandoffPosition() {
        let machine = CastHandoffMachine()
        XCTAssertTrue(machine.begin(position: 42, now: 100))
        XCTAssertTrue(machine.failLoad())
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.recoverPosition, 42)
        XCTAssertEqual(machine.finish(), 42)
    }

    func testTimeoutExpiresOnlyAtDeadline() {
        let machine = CastHandoffMachine()
        XCTAssertTrue(machine.begin(position: 10, now: 100, timeout: 12))
        XCTAssertFalse(machine.expire(now: 111))
        XCTAssertTrue(machine.isHandingOff)
        XCTAssertTrue(machine.expire(now: 112))
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.recoverPosition, 10)
    }

    func testGuards() {
        let machine = CastHandoffMachine()
        XCTAssertFalse(machine.confirmLoad(position: 0, duration: 0, isPlaying: false))
        XCTAssertFalse(machine.failLoad())
        XCTAssertTrue(machine.begin(position: -3, now: 0))
        XCTAssertEqual(machine.handoffPosition, 0)
        XCTAssertFalse(machine.begin(position: 5, now: 0))
        machine.updateStatus(position: 99, duration: 100, isPlaying: true)
        XCTAssertEqual(machine.position, 0)
        XCTAssertTrue(machine.confirmLoad(position: 5, duration: 100, isPlaying: false))
        XCTAssertFalse(machine.begin(position: 5, now: 0))
        machine.updateStatus(position: 250, duration: 100, isPlaying: true)
        XCTAssertEqual(machine.position, 100)
        XCTAssertEqual(machine.finish(), 100)
    }

    func testFinishWhileHandingOffRecoversHandoffPosition() {
        let machine = CastHandoffMachine()
        XCTAssertTrue(machine.begin(position: 77, now: 0))
        XCTAssertEqual(machine.finish(), 77)
        XCTAssertEqual(machine.state, .idle)
    }

    func testAbandonAllowsNewHandoff() {
        let machine = CastHandoffMachine()
        XCTAssertTrue(machine.begin(position: 10, now: 0))
        machine.abandon()
        XCTAssertEqual(machine.state, .idle)
        XCTAssertTrue(machine.begin(position: 20, now: 0))
        XCTAssertTrue(machine.confirmLoad(position: 20, duration: 60, isPlaying: true))
        machine.abandon()
        XCTAssertEqual(machine.state, .idle)
        XCTAssertEqual(machine.recoverPosition, 20)
    }
}
