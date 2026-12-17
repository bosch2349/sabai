import Foundation

/// One-shot HTTP listener on 127.0.0.1 (random port) that waits for Google's redirect.
/// Requests without query parameters (e.g. /favicon.ico) are ignored. Never prints the code.
public final class LoopbackServer {
    public let port: UInt16
    private var fd: Int32

    public init() throws {
        signal(SIGPIPE, SIG_IGN)   // SO_NOSIGPIPE below can fail on a socket the peer already reset
        let sock = socket(AF_INET, SOCK_STREAM, 0)
        guard sock >= 0 else { throw MailError("Could not open a local port for sign-in.") }
        fd = -1
        var yes: Int32 = 1
        setsockopt(sock, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_addr.s_addr = inet_addr("127.0.0.1")   // loopback only
        let bound = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(sock, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) }
        }
        guard bound == 0, listen(sock, 4) == 0, let found = LoopbackServer.boundPort(sock) else {
            Foundation.close(sock)
            throw MailError("Could not open a local port for sign-in.")
        }
        port = found
        fd = sock
    }

    deinit { close() }

    public func close() {
        if fd >= 0 { Foundation.close(fd); fd = -1 }
    }

    private static func boundPort(_ fd: Int32) -> UInt16? {
        var address = sockaddr_in(), length = socklen_t(MemoryLayout<sockaddr_in>.size)
        let status = withUnsafeMutablePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) }
        }
        return status == 0 ? UInt16(bigEndian: address.sin_port) : nil
    }

    /// Longest a single connection may take to send its request line, in total (not per byte).
    static let connectionDeadline: TimeInterval = 3

    /// Waits for Google's redirect. Requests without the right state (or without a query) get a 404 and are ignored
    /// until the deadline, so a stray local request cannot abort the login. Never prints the code.
    public func waitForCode(state: String, timeout: TimeInterval) async throws -> String {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            try Task.checkCancellation()
            guard let client = acceptClient(waitMs: 200) else { await Task.yield(); continue }
            defer { Foundation.close(client) }
            let cutoff = min(deadline, Date().addingTimeInterval(Self.connectionDeadline))
            let params = LoopbackServer.readParams(client, until: cutoff)
            guard params["state"] == state else { LoopbackServer.respond(client, status: "404 Not Found", body: ""); continue }
            guard let code = params["code"] else {
                LoopbackServer.respond(client, status: "200 OK", body: "<h2>Sabai: sign-in was cancelled.</h2>")
                throw MailError("Sign-in was refused: \(LoopbackServer.safeReason(params["error"]))")
            }
            LoopbackServer.respond(client, status: "200 OK", body: "<h2>Sabai: signed in. You can close this window.</h2>")
            return code
        }
        throw MailError("Timed out: no answer from the sign-in window.")
    }

    private func acceptClient(waitMs: Int32) -> Int32? {
        var ready = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
        guard fd >= 0, poll(&ready, 1, waitMs) > 0 else { return nil }
        let client = accept(fd, nil, nil)
        guard client >= 0 else { return nil }
        var on: Int32 = 1   // a client that resets must not kill the app with SIGPIPE
        setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        return client
    }

    /// Query parameters of the request line; empty when there is none or the client is too slow.
    static func readParams(_ client: Int32, until deadline: Date) -> [String: String] {
        var request = Data(), buffer = [UInt8](repeating: 0, count: 4096)
        while request.count < 16_384, !request.contains(0x0A) {
            let left = deadline.timeIntervalSinceNow
            var ready = pollfd(fd: client, events: Int16(POLLIN), revents: 0)
            guard left > 0, !Task.isCancelled, poll(&ready, 1, Int32(min(left, 0.1) * 1000) + 1) >= 0 else { return [:] }
            if ready.revents == 0 { continue }
            let count = recv(client, &buffer, buffer.count, 0)
            if count <= 0 { break }
            request.append(contentsOf: buffer[0..<count])
        }
        let line = String(decoding: request.prefix { $0 != 0x0A }, as: UTF8.self)
        let target = line.split(separator: " ", omittingEmptySubsequences: true).dropFirst().first.map(String.init) ?? ""
        guard let mark = target.firstIndex(of: "?") else { return [:] }
        return MailHTTP.parseQuery(String(target[target.index(after: mark)...]))
    }

    private static func respond(_ client: Int32, status: String, body: String) {
        let head = "HTTP/1.1 \(status)\r\nContent-Type: text/html; charset=utf-8\r\nContent-Length: \(body.utf8.count)\r\nConnection: close\r\n\r\n"
        let bytes = Array((head + body).utf8)
        _ = send(client, bytes, bytes.count, 0)
    }

    private static func safeReason(_ reason: String?) -> String {
        let clean = (reason ?? "").unicodeScalars.filter { $0.isASCII && ($0.properties.isAlphabetic || "_-. ".unicodeScalars.contains($0)) }
        return clean.isEmpty ? "unknown" : String(String.UnicodeScalarView(clean.prefix(64)))
    }
}
