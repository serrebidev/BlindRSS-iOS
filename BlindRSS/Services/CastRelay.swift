// Copyright (c) serrebidev and contributors
// This file is part of BlindRSS
// SPDX-License-Identifier: MIT

import Darwin
import Foundation

/// What a receiver is handed for one episode, and how it gets the bytes.
/// Desktop parity: core/casting.py `_source_url` sends local files,
/// loopback URLs and header-protected streams through BlindRSS's own
/// token-protected stream proxy (core/stream_proxy.py); everything else
/// goes to the source directly. The iOS relay below is that proxy,
/// scoped to a single item: one random token path, one source, stopped
/// when the Cast session ends or its lifetime runs out. Credentials are
/// held only in memory for the relay's lifetime, are used only on the
/// pinned upstream request, and are never sent to the receiver, logged,
/// or stored. This file imports no Google Cast or View types, so the
/// test target compiles it whole.
enum CastSource: Equatable {
    /// A downloaded episode on this device. The relay serves the file.
    case localFile(URL)
    /// A remote URL the receiver cannot fetch as-is (loopback host, or
    /// headers required). The app fetches it with `headers` and relays
    /// the bytes; the headers never leave the phone.
    case remoteViaRelay(URL, headers: [String: String])
    /// A plain public http/https URL. The receiver fetches it itself.
    case publicRemote(URL)
}

enum CastURLClassifier {
    /// Mirrors desktop `_source_url`: a local file wins, then loopback
    /// hosts and header-protected URLs take the relay, then plain
    /// public http/https goes direct. Anything else is not castable.
    static func classify(localFileURL: URL?, remoteURL: URL?,
                         headers: [String: String]) -> CastSource? {
        if let localFileURL {
            return .localFile(localFileURL)
        }
        guard let remoteURL, let scheme = remoteURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = remoteURL.host, !host.isEmpty else { return nil }
        let lowerHost = host.lowercased()
        let loopback = lowerHost == "127.0.0.1" || lowerHost == "localhost"
            || lowerHost == "::1"
        if loopback || !headers.isEmpty {
            return .remoteViaRelay(remoteURL, headers: headers)
        }
        return .publicRemote(remoteURL)
    }

    /// Headers safe to replay on the upstream request. Hop-by-hop and
    /// per-request fields are dropped (Range is forwarded per request
    /// from the receiver, never replayed from the stored set), and
    /// `Accept-Encoding: identity` is set so proxied ranges stay exact,
    /// as the desktop proxy does.
    static func upstreamHeaders(stored: [String: String],
                                requestRange: String?) -> [String: String] {
        let dropped: Set<String> = [
            "host", "range", "content-length", "accept-encoding",
            "connection", "keep-alive", "te", "trailer", "trailers",
            "transfer-encoding", "upgrade", "proxy-authorization",
            "proxy-authenticate",
        ]
        var result: [String: String] = [:]
        for (key, value) in stored where !dropped.contains(key.lowercased()) {
            result[key] = value
        }
        if let requestRange {
            result["Range"] = requestRange
        }
        if !result.keys.contains(where: { $0.lowercased() == "accept-encoding" }) {
            result["Accept-Encoding"] = "identity"
        }
        if !result.keys.contains(where: { $0.lowercased() == "user-agent" }) {
            result["User-Agent"] = "BlindRSS-iOS/1.0"
        }
        return result
    }
}

/// One HTTP byte range, inclusive at both ends. Ported semantics from
/// desktop `_parse_range`: a single `bytes=` range only; anything
/// invalid (multi-range, garbage, start past the end) is nil, and the
/// caller serves the full body instead.
enum CastByteRange {
    static func parse(_ header: String?, size: Int) -> (start: Int, end: Int)? {
        guard size > 0, let header else { return nil }
        let trimmed = header.trimmingCharacters(in: .whitespaces).lowercased()
        guard trimmed.hasPrefix("bytes=") else { return nil }
        let spec = String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespaces)
        guard !spec.contains(","), let dash = spec.firstIndex(of: "-") else { return nil }
        let a = spec[..<dash].trimmingCharacters(in: .whitespaces)
        let b = spec[spec.index(after: dash)...].trimmingCharacters(in: .whitespaces)
        if a.isEmpty, b.isEmpty { return nil }
        if a.isEmpty {
            // Suffix range: the last N bytes.
            guard let n = Int(b), n > 0 else { return nil }
            if n >= size { return (0, size - 1) }
            return (size - n, size - 1)
        }
        guard let start = Int(a), start >= 0 else { return nil }
        let end: Int
        if b.isEmpty {
            end = size - 1
        } else {
            guard let requested = Int(b) else { return nil }
            end = requested
        }
        guard start < size, end >= start else { return nil }
        return (start, min(end, size - 1))
    }
}

/// The relay's capability token: 32 random bytes as hex. Every relay URL
/// is `http://<lan-ip>:<port>/<token>/media`; without the token the
/// server answers 403 and serves nothing, so discovering the port gains
/// a network peer no library, file, or credential access.
enum CastToken {
    static func generate() -> String {
        var generator = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &generator) }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    /// Constant-time comparison: no early exit on the first mismatch,
    /// so response timing does not leak the token byte by byte.
    static func isValid(supplied: String?, expected: String) -> Bool {
        guard let supplied, !expected.isEmpty else { return false }
        let a = Array(supplied.utf8)
        let b = Array(expected.utf8)
        var diff = a.count ^ b.count
        for index in 0..<max(a.count, b.count) {
            let x: UInt8 = index < a.count ? a[index] : 0
            let y: UInt8 = index < b.count ? b[index] : 0
            diff |= Int(x ^ y)
        }
        return diff == 0
    }
}

/// A parsed HTTP request head (request line plus headers) from a
/// receiver. Bodies are ignored: receivers only GET, HEAD, or OPTIONS.
struct CastHTTPRequest: Equatable {
    var method: String
    /// Path without the query string, exactly as sent.
    var path: String
    /// Header fields with lowercased names.
    var headers: [String: String]

    var range: String? { headers["range"] }
}

enum CastHTTPParser {
    /// Offset just past the blank line ending the head, or nil while
    /// the head is still incomplete.
    static func headEnd(in data: Data) -> Int? {
        guard let headRange = data.range(of: Data([0x0D, 0x0A, 0x0D, 0x0A])) else {
            return nil
        }
        return headRange.upperBound
    }

    /// Parses a complete head. Nil on a malformed request line.
    static func parse(_ data: Data) -> CastHTTPRequest? {
        guard let end = headEnd(in: data),
              let text = String(data: data.prefix(end), encoding: .utf8) else { return nil }
        let lines = text.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ", omittingEmptySubsequences: true)
        guard parts.count >= 2 else { return nil }
        let rawPath = String(parts[1])
        let path = rawPath.split(separator: "?", omittingEmptySubsequences: false).first.map(String.init) ?? rawPath
        var headers: [String: String] = [:]
        for line in lines.dropFirst() where !line.isEmpty {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            if !name.isEmpty { headers[name] = value }
        }
        return CastHTTPRequest(method: String(parts[0]).uppercased(), path: path, headers: headers)
    }

    /// The relay serves one file at one path: `/<token>/media`, nothing
    /// else. A wrong token, a directory walk, or any other route is
    /// unauthorized, exactly like the desktop proxy's token check.
    static func isAuthorizedPath(_ path: String, token: String) -> Bool {
        let segments = path.split(separator: "/", omittingEmptySubsequences: true)
        guard segments.count == 2, segments[1] == "media" else { return false }
        return CastToken.isValid(supplied: String(segments[0]), expected: token)
    }
}

/// Playback positions shared between the local player and the receiver.
enum CastPosition {
    /// A position the receiver (or the local player) can accept:
    /// finite, never negative, and clamped to a known duration.
    static func clamped(_ seconds: TimeInterval, duration: TimeInterval) -> TimeInterval {
        guard seconds.isFinite, seconds > 0 else { return 0 }
        if duration.isFinite, duration > 0 {
            return min(seconds, duration)
        }
        return seconds
    }
}

enum CastHandoffState: Equatable {
    case idle
    /// A load was sent; the receiver has not confirmed it yet.
    case handingOff
    /// The receiver confirmed the load and owns playback.
    case active
}

/// The handoff state machine, kept free of Cast and View types so its
/// confirm, fail, and timeout rules are unit-testable. Time is supplied
/// by the caller in seconds (any monotonic domain). Local playback is
/// paused only after `confirmLoad`, so a failed or timed-out handoff
/// always leaves the local player recoverable at `recoverPosition`.
final class CastHandoffMachine {
    private(set) var state: CastHandoffState = .idle
    /// Position the handoff started from.
    private(set) var handoffPosition: TimeInterval = 0
    /// Deadline by which the receiver must confirm, in the caller's clock.
    private(set) var loadDeadline: TimeInterval = 0
    /// Last confirmed receiver position.
    private(set) var position: TimeInterval = 0
    private(set) var duration: TimeInterval = 0
    private(set) var isPlaying = false
    /// Where local playback resumes after failure, end, or stop.
    private(set) var recoverPosition: TimeInterval = 0

    var isActive: Bool { state == .active }
    var isHandingOff: Bool { state == .handingOff }
    var isCasting: Bool { state != .idle }

    /// Starts a handoff from idle. Returns false while another
    /// handoff or an active session is already running.
    @discardableResult
    func begin(position: TimeInterval, now: TimeInterval,
               timeout: TimeInterval = 12) -> Bool {
        guard state == .idle else { return false }
        handoffPosition = CastPosition.clamped(position, duration: 0)
        recoverPosition = handoffPosition
        self.position = handoffPosition
        duration = 0
        isPlaying = false
        loadDeadline = now + max(0, timeout)
        state = .handingOff
        return true
    }

    /// The receiver confirmed the load (desktop polls status until
    /// PLAYING, PAUSED, or BUFFERING, with the same 12 s bound).
    @discardableResult
    func confirmLoad(position: TimeInterval, duration: TimeInterval,
                     isPlaying: Bool) -> Bool {
        guard state == .handingOff || state == .active else { return false }
        state = .active
        if duration.isFinite, duration > 0 { self.duration = duration }
        self.position = CastPosition.clamped(position, duration: self.duration)
        self.isPlaying = isPlaying
        recoverPosition = self.position
        return true
    }

    /// The receiver rejected the load. Back to idle, recoverable at
    /// the handoff position.
    @discardableResult
    func failLoad() -> Bool {
        guard state == .handingOff else { return false }
        state = .idle
        recoverPosition = handoffPosition
        position = recoverPosition
        isPlaying = false
        return true
    }

    /// Times out a pending handoff. True only when this call ended it.
    @discardableResult
    func expire(now: TimeInterval) -> Bool {
        guard state == .handingOff, now >= loadDeadline else { return false }
        return failLoad()
    }

    /// A status poll or an optimistic transport update while active.
    func updateStatus(position: TimeInterval, duration: TimeInterval,
                      isPlaying: Bool) {
        guard state == .active else { return }
        if duration.isFinite, duration > 0 { self.duration = duration }
        self.position = CastPosition.clamped(position, duration: self.duration)
        self.isPlaying = isPlaying
        recoverPosition = self.position
    }

    /// Ends casting (session end, receiver stop, or local stop) and
    /// returns the position local playback recovers at: the last
    /// confirmed receiver position while active, the handoff position
    /// while still loading.
    @discardableResult
    func finish() -> TimeInterval {
        switch state {
        case .active:
            recoverPosition = position
        case .handingOff:
            recoverPosition = handoffPosition
        case .idle:
            break
        }
        state = .idle
        isPlaying = false
        return recoverPosition
    }

    /// Abandons any current handoff or session so a new one can begin
    /// (a new episode chosen while casting).
    func abandon() {
        _ = finish()
        loadDeadline = 0
    }
}

/// The scoped, temporary LAN relay for one Cast session: a plain HTTP
/// server (BSD sockets, no dependency) bound to all interfaces on an
/// ephemeral port, serving exactly one `CastSource` at
/// `/<token>/media`. It mirrors the desktop stream proxy's rules:
/// unguessable token path or 403, Range forwarding for receivers,
/// `Accept-Encoding: identity` upstream, hop-by-hop headers dropped,
/// and nothing about the token, the file path, or the stored headers
/// is ever logged. It stops on session end (the owner calls `stop()`)
/// or when its lifetime expires, whichever comes first.
final class CastRelayServer {
    enum RelayFailure: Error {
        case unsupportedSource
        case listenFailed
        case noLANAddress
    }

    private let source: CastSource
    private let lifetime: TimeInterval
    private let token: String
    private let fileSize: Int

    private let queue = DispatchQueue(label: "BlindRSS.CastRelay")
    private let lock = NSLock()
    private var listenFD: Int32 = -1
    private var acceptSource: DispatchSourceRead?
    private var clientFDs: Set<Int32> = []
    private var stopped = true
    private var expiryItem: DispatchWorkItem?

    private static let maxClients = 8
    private static let maxHeadBytes = 16 * 1024
    private static let chunkBytes = 256 * 1024

    /// Nil for a public remote source (the receiver fetches those
    /// itself) and for a local file that is missing or empty.
    init?(source: CastSource, lifetime: TimeInterval = 12 * 3600) {
        self.source = source
        self.lifetime = lifetime
        self.token = CastToken.generate()
        switch source {
        case .localFile(let url):
            let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int ?? 0
            guard size > 0 else { return nil }
            self.fileSize = size
        case .remoteViaRelay:
            self.fileSize = 0
        case .publicRemote:
            return nil
        }
    }

    /// Binds the listening socket and returns the one receiver URL.
    /// Throws when the socket cannot bind or this device has no LAN
    /// address a receiver could reach; the caller then leaves local
    /// playback running instead of handing off.
    func start() throws -> URL {
        signal(SIGPIPE, SIG_IGN)
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw RelayFailure.listenFailed }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = 0
        address.sin_addr = in_addr(s_addr: INADDR_ANY)
        var bound: Int32 = -1
        withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bound = bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, listen(fd, 16) == 0 else {
            close(fd)
            throw RelayFailure.listenFailed
        }
        var storage = sockaddr_in()
        var length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let named = withUnsafeMutablePointer(to: &storage) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                getsockname(fd, $0, &length)
            }
        }
        guard named == 0, let lanIP = Self.lanIPv4Address() else {
            close(fd)
            throw named == 0 ? RelayFailure.noLANAddress : RelayFailure.listenFailed
        }
        // sin_port is in network byte order; Swift's Darwin overlay does
        // not expose the C ntohs macro, so convert explicitly.
        let port = UInt16(bigEndian: storage.sin_port)
        lock.lock()
        listenFD = fd
        stopped = false
        lock.unlock()

        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.acceptOne() }
        source.setCancelHandler { close(fd) }
        acceptSource = source
        source.resume()

        let item = DispatchWorkItem { [weak self] in self?.stop() }
        expiryItem = item
        queue.asyncAfter(deadline: .now() + lifetime, execute: item)

        return URL(string: "http://\(lanIP):\(port)/\(token)/media")
            ?? URL(string: "http://127.0.0.1:\(port)/\(token)/media")!
    }

    /// Stops the relay now: listening socket and every client socket
    /// close, in-flight upstream fetches fail their next write, and the
    /// token path serves nothing further. Idempotent.
    func stop() {
        queue.async { [weak self] in self?.teardown() }
    }

    private func teardown() {
        lock.lock()
        if stopped {
            lock.unlock()
            return
        }
        stopped = true
        let clients = clientFDs
        clientFDs.removeAll()
        lock.unlock()
        expiryItem?.cancel()
        expiryItem = nil
        acceptSource?.cancel()
        acceptSource = nil
        for fd in clients { close(fd) }
    }

    private var isStopped: Bool {
        lock.lock()
        defer { lock.unlock() }
        return stopped
    }

    private func acceptOne() {
        lock.lock()
        let listening = listenFD
        let room = !stopped && clientFDs.count < Self.maxClients
        lock.unlock()
        guard listening >= 0 else { return }
        let client = accept(listening, nil, nil)
        guard client >= 0 else { return }
        guard room else {
            close(client)
            return
        }
        setTimeouts(client)
        lock.lock()
        clientFDs.insert(client)
        lock.unlock()
        DispatchQueue.global(qos: .utility).async { [weak self] in
            self?.handle(clientFD: client)
        }
    }

    private func setTimeouts(_ fd: Int32) {
        var tv = timeval(tv_sec: 30, tv_usec: 0)
        let size = socklen_t(MemoryLayout<timeval>.size)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, size)
        setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &tv, size)
    }

    private func release(_ fd: Int32) {
        lock.lock()
        clientFDs.remove(fd)
        lock.unlock()
        close(fd)
    }

    /// One receiver connection: read the bounded head, authorize the
    /// token path, then serve the single scoped item (or refuse).
    private func handle(clientFD fd: Int32) {
        // Ownership: synchronous paths release the socket before
        // returning; the remote path hands it to its fetch task,
        // which releases it when the stream ends.
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while CastHTTPParser.headEnd(in: data) == nil {
            guard data.count <= Self.maxHeadBytes else { release(fd); return }
            let count = buffer.withUnsafeMutableBufferPointer { ptr in
                read(fd, ptr.baseAddress, ptr.count)
            }
            guard count > 0 else { release(fd); return }
            data.append(contentsOf: buffer[..<count])
        }
        guard let request = CastHTTPParser.parse(data) else {
            writeAll(fd, Self.simpleResponse(status: 400, reason: "Bad Request"))
            release(fd)
            return
        }
        guard CastHTTPParser.isAuthorizedPath(request.path, token: token) else {
            writeAll(fd, Self.simpleResponse(status: 403, reason: "Forbidden"))
            release(fd)
            return
        }
        switch request.method {
        case "OPTIONS":
            let head = "HTTP/1.1 204 No Content\r\n"
                + "Access-Control-Allow-Origin: *\r\n"
                + "Access-Control-Allow-Methods: GET,HEAD,OPTIONS\r\n"
                + "Access-Control-Allow-Headers: *\r\n"
                + "Content-Length: 0\r\nConnection: close\r\n\r\n"
            writeAll(fd, Data(head.utf8))
            release(fd)
        case "GET", "HEAD":
            serve(fd: fd, request: request)
        default:
            writeAll(fd, Self.simpleResponse(status: 405, reason: "Method Not Allowed"))
            release(fd)
        }
    }

    private func serve(fd: Int32, request: CastHTTPRequest) {
        switch source {
        case .localFile(let url):
            serveLocalFile(fd: fd, url: url, request: request)
            release(fd)
        case .remoteViaRelay(let url, let headers):
            serveRemote(fd: fd, url: url, storedHeaders: headers, request: request)
        case .publicRemote:
            writeAll(fd, Self.simpleResponse(status: 404, reason: "Not Found"))
            release(fd)
        }
    }

    private func serveLocalFile(fd: Int32, url: URL, request: CastHTTPRequest) {
        let range = CastByteRange.parse(request.range, size: fileSize)
        let start = range?.start ?? 0
        let end = range?.end ?? fileSize - 1
        let length = end - start + 1
        var head = range != nil
            ? "HTTP/1.1 206 Partial Content\r\n"
            : "HTTP/1.1 200 OK\r\n"
        head += "Content-Type: \(Self.contentType(for: url.pathExtension))\r\n"
        head += "Accept-Ranges: bytes\r\n"
        if range != nil {
            head += "Content-Range: bytes \(start)-\(end)/\(fileSize)\r\n"
        }
        head += "Content-Length: \(length)\r\n"
        head += "Access-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
        guard writeAll(fd, Data(head.utf8)) else { return }
        guard request.method == "GET", length > 0 else { return }
        let fileFD = url.path.withCString { open($0, O_RDONLY) }
        guard fileFD >= 0 else { return }
        defer { close(fileFD) }
        var buffer = [UInt8](repeating: 0, count: Self.chunkBytes)
        var offset = start
        while offset <= end {
            let wanted = min(buffer.count, end - offset + 1)
            let count = buffer.withUnsafeMutableBufferPointer { ptr in
                pread(fileFD, ptr.baseAddress, wanted, off_t(offset))
            }
            guard count > 0 else { return }
            guard writeAll(fd, Data(buffer.prefix(count))) else { return }
            offset += count
        }
    }

    /// Fetches upstream with the stored headers (the receiver never
    /// sees them) plus the receiver's Range, and streams the bytes
    /// back. Only whitelisted response headers cross to the receiver;
    /// upstream errors become a bare status with no body.
    private func serveRemote(fd: Int32, url: URL, storedHeaders: [String: String],
                             request: CastHTTPRequest) {
        let sendBody = request.method == "GET"
        let headers = CastURLClassifier.upstreamHeaders(
            stored: storedHeaders, requestRange: request.range)
        var upstream = URLRequest(url: url)
        upstream.timeoutInterval = 30
        for (key, value) in headers {
            upstream.setValue(value, forHTTPHeaderField: key)
        }
        // The fetch task owns the socket from here: every exit path
        // releases it, and teardown can still cut a stuck fetch by
        // closing it (the next write then fails and the task ends).
        Task { [weak self] in
            guard let self else { close(fd); return }
            defer { self.release(fd) }
            var sentHead = false
            do {
                let (bytes, response) = try await URLSession.shared.bytes(for: upstream)
                guard let http = response as? HTTPURLResponse else {
                    self.writeAll(fd, Self.simpleResponse(status: 502, reason: "Bad Gateway"))
                    return
                }
                guard (200..<300).contains(http.statusCode) else {
                    self.writeAll(fd, Self.simpleResponse(
                        status: http.statusCode,
                        reason: HTTPURLResponse.localizedString(forStatusCode: http.statusCode)))
                    return
                }
                var head = "HTTP/1.1 \(http.statusCode) \(HTTPURLResponse.localizedString(forStatusCode: http.statusCode))\r\n"
                for field in ["Content-Type", "Content-Length", "Content-Range", "Accept-Ranges"] {
                    if let value = http.value(forHTTPHeaderField: field) {
                        head += "\(field): \(value)\r\n"
                    }
                }
                head += "Access-Control-Allow-Origin: *\r\nConnection: close\r\n\r\n"
                sentHead = self.writeAll(fd, Data(head.utf8))
                guard sentHead, sendBody else { return }
                var batch = Data()
                batch.reserveCapacity(64 * 1024)
                for try await byte in bytes {
                    batch.append(byte)
                    if batch.count >= 64 * 1024 {
                        guard self.writeAll(fd, batch) else { return }
                        batch.removeAll(keepingCapacity: true)
                        if self.isStopped { return }
                    }
                }
                if !batch.isEmpty {
                    _ = self.writeAll(fd, batch)
                }
            } catch {
                if !sentHead {
                    _ = self.writeAll(fd, Self.simpleResponse(status: 502, reason: "Bad Gateway"))
                }
            }
        }
    }

    @discardableResult
    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        guard !data.isEmpty else { return true }
        var sent = 0
        while sent < data.count {
            let written = data.withUnsafeBytes { raw -> Int in
                guard let base = raw.baseAddress else { return -1 }
                return write(fd, base.advanced(by: sent), data.count - sent)
            }
            guard written > 0 else { return false }
            sent += written
        }
        return true
    }

    private static func simpleResponse(status: Int, reason: String) -> Data {
        Data("HTTP/1.1 \(status) \(reason)\r\nContent-Length: 0\r\nConnection: close\r\n\r\n".utf8)
    }

    private static func contentType(for pathExtension: String) -> String {
        switch pathExtension.lowercased() {
        case "mp3": return "audio/mpeg"
        case "m4a", "aac": return "audio/aac"
        case "ogg", "oga": return "audio/ogg"
        case "opus": return "audio/opus"
        case "flac": return "audio/flac"
        case "wav": return "audio/wav"
        case "mp4": return "video/mp4"
        case "m3u8": return "application/vnd.apple.mpegurl"
        case "ts": return "video/mp2t"
        default: return "application/octet-stream"
        }
    }

    /// This device's LAN IPv4 address (Wi-Fi `en0` first, then any
    /// non-loopback IPv4), or nil when off-network. Receiver URLs are
    /// built from it, so a nil here fails the handoff before any load
    /// is sent.
    static func lanIPv4Address() -> String? {
        var interfaces: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&interfaces) == 0, let first = interfaces else { return nil }
        defer { freeifaddrs(first) }
        var fallback: String?
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            guard let addrPtr = ptr.pointee.ifa_addr,
                  Int32(addrPtr.pointee.sa_family) == AF_INET else { continue }
            let sin = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
            var addr = sin.sin_addr
            let buffer = UnsafeMutablePointer<CChar>.allocate(capacity: Int(INET_ADDRSTRLEN))
            buffer.initialize(repeating: 0, count: Int(INET_ADDRSTRLEN))
            defer { buffer.deallocate() }
            guard inet_ntop(AF_INET, &addr, buffer, socklen_t(INET_ADDRSTRLEN)) != nil else {
                continue
            }
            let ip = String(cString: buffer)
            if String(cString: ptr.pointee.ifa_name) == "en0" {
                return ip
            }
            if fallback == nil, !ip.hasPrefix("127.") {
                fallback = ip
            }
        }
        return fallback
    }
}
