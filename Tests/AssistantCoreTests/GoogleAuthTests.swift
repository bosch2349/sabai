import XCTest
@testable import AssistantCore

final class FakeKeychain: SecretStore {
    var items: [String: String] = [:]
    func get(service: String, account: String) -> String? { items["\(service)|\(account)"] }
    func set(service: String, account: String, value: String) throws { items["\(service)|\(account)"] = value }
    var deleteFails = false
    func delete(service: String, account: String) throws {
        if deleteFails { throw MailError("Keychain refused.") }
        items["\(service)|\(account)"] = nil
    }
}

func response(_ url: URL, _ status: Int = 200) -> HTTPURLResponse {
    HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: nil)!
}

final class TaskBox: @unchecked Sendable { var task: Task<String, Error>? }

final class GoogleAuthTests: XCTestCase {
    var folder: URL!
    let keychain = FakeKeychain()
    var logged: [String] = []
    var nextAddress = "real@example.com"
    var onToken: (() -> Void)?

    override func setUp() {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent("ga-\(UUID().uuidString)/new")
        keychain.items = ["\(GoogleConstants.secretService)|\(GoogleConstants.clientID)": "test-secret"]
    }

    override func tearDown() { try? FileManager.default.removeItem(at: folder.deletingLastPathComponent()) }

    func testClientSecretComesFromTheKeychainThenTheApp() {
        let bundled = ["SabaiGoogleClientSecret": "from-app"]
        XCTAssertEqual(GoogleAuth.clientSecret(keychain, info: bundled), "test-secret")
        keychain.items = [:]
        XCTAssertEqual(GoogleAuth.clientSecret(keychain, info: bundled), "from-app")
        XCTAssertNil(GoogleAuth.clientSecret(keychain, info: ["SabaiGoogleClientSecret": ""]))
        XCTAssertNil(GoogleAuth.clientSecret(keychain, info: nil))
    }

    /// A fake Google: the token and profile endpoints answer from memory; the "browser" calls the loopback redirect.
    func makeAuth() -> GoogleAuth {
        let transport: HTTPTransport = { [unowned self] request in
            let url = request.url!
            if url.host == "oauth2.googleapis.com" { self.onToken?() }
            let json: [String: Any] = url.host == "oauth2.googleapis.com"
                ? ["refresh_token": "r", "access_token": "a"] : ["emailAddress": self.nextAddress, "messagesTotal": 1234]
            return (try JSONSerialization.data(withJSONObject: json), response(url))
        }
        let browser: (URL) -> Void = { link in
            let query = MailHTTP.parseQuery(link.query ?? "")
            let target = URL(string: "\(query["redirect_uri"]!)/?code=c&state=\(query["state"]!)")!
            Task { _ = try? await URLSession.shared.data(from: target) }
        }
        return GoogleAuth(dataDir: folder, keychain: keychain, transport: transport, openURL: browser, log: { [unowned self] in self.logged.append($0) }, loginTimeout: 10)
    }

    func signIn(_ address: String, scope: String = "readonly") async throws {
        nextAddress = address
        try await makeAuth().login(scope: scope)
    }

    func testLoginReturnsTheAddressThatSignedIn() async throws {
        nextAddress = "real@example.com"
        let first = try await makeAuth().login(scope: "readonly")
        nextAddress = "other@example.com"
        let second = try await makeAuth().login(scope: "readonly")
        XCTAssertEqual([first, second], ["real@example.com", "other@example.com"])
        XCTAssertEqual(makeAuth().pin.current(), "real@example.com")   // still not switched
    }

    func testH2_ActPermissionGivenToAnotherAccountIsRefusedAndNothingIsSaved() async throws {
        try await signIn("real@example.com")
        nextAddress = "other@example.com"
        do {
            _ = try await makeAuth().login(scope: "act") { try GoogleMailBackend.checkActAccount(signedIn: $0, pinned: "real@example.com") }
            XCTFail("the other account was accepted")
        } catch {}
        XCTAssertNil(keychain.items["\(GoogleConstants.actService)|other@example.com"])
        XCTAssertNil(keychain.items["\(GoogleConstants.actService)|real@example.com"])
    }

    func testM7_AGrantThatLacksTheAskedScopeSavesNothing() async throws {
        nextAddress = "real@example.com"
        let auth = GoogleAuth(dataDir: folder, keychain: keychain, transport: { [unowned self] r in
            let json: [String: Any] = r.url!.host == "oauth2.googleapis.com" ? ["refresh_token": "r", "access_token": "a", "scope": "openid email"] : ["emailAddress": self.nextAddress]
            return (try JSONSerialization.data(withJSONObject: json), response(r.url!))
        }, openURL: { link in
            let q = MailHTTP.parseQuery(link.query ?? "")
            Task { _ = try? await URLSession.shared.data(from: URL(string: "\(q["redirect_uri"]!)/?code=c&state=\(q["state"]!)")!) }
        }, log: { _ in }, loginTimeout: 10)
        do { _ = try await auth.login(scope: "act"); XCTFail("saved a grant without the scope") } catch {}
        XCTAssertNil(keychain.items["\(GoogleConstants.actService)|real@example.com"])
    }

    func testCancelledLoginSavesNothing() async {
        nextAddress = "real@example.com"
        let auth = makeAuth()
        let box = TaskBox()
        onToken = { box.task?.cancel() }   // Cancel arrives while Google answers the token request
        box.task = Task { try await auth.login(scope: "readonly") }
        let result = await box.task!.result
        XCTAssertThrowsError(try result.get())
        XCTAssertNil(keychain.items["\(GoogleConstants.tokenService)|real@example.com"])
        XCTAssertNil(auth.pin.current())
    }

    func testUnpinnedFolderNeverBorrowsAnotherLogin() throws {
        keychain.items["\(GoogleConstants.tokenService)|real@example.com"] = "{}"
        XCTAssertThrowsError(try makeAuth().signedIn()) { error in
            XCTAssertEqual((error as? MailError)?.kind, .signedOut)
            XCTAssertFalse("\(error)".contains("real@example.com"))
        }
    }

    func testFirstLoginPinsAndSecondDoesNotSwitch() async throws {
        try await signIn("real@example.com"); try await signIn("demo@example.com"); try await signIn("demo@example.com", scope: "act")
        let auth = makeAuth()
        XCTAssertEqual(try auth.signedIn(), "real@example.com")
        let mode = try FileManager.default.attributesOfItem(atPath: auth.pin.file.path)[.posixPermissions] as! Int
        XCTAssertEqual(mode & 0o777, 0o600)
        try auth.use("demo@example.com")
        XCTAssertEqual(try auth.signedIn(), "demo@example.com")
    }

    func testUseNeedsASavedLogin() {
        let auth = makeAuth()
        XCTAssertThrowsError(try auth.use("nobody@example.com")) { XCTAssertEqual(($0 as? MailError)?.kind, .noSavedLogin) }
        XCTAssertNil(auth.pin.current())
    }

    func testDamagedPinIsNotUsedNorReplaced() async throws {
        let auth = makeAuth()
        try auth.pin.pin("real@example.com")
        for damaged in [Data("-a x\nevil".utf8), Data([0xFF, 0xFE])] {
            try damaged.write(to: auth.pin.file)
            XCTAssertThrowsError(try auth.signedIn())
            try await signIn("demo@example.com")   // must not slip in as a "first login"
            XCTAssertNil(auth.pin.current())
        }
    }

    func testPinFileIsReplacedAtomicallyWithoutLeftovers() throws {
        let pin = AccountPin(dataDir: folder)
        try pin.pin("a@example.com"); try pin.pin("b@example.com")
        XCTAssertEqual(pin.current(), "b@example.com")
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path), ["google_account"])
        XCTAssertThrowsError(try pin.pin("bad address"))
    }

    func testPkceChallengeIsS256OfVerifier() {
        let (verifier, challenge) = OAuthLink.pkcePair()
        XCTAssertEqual(challenge, OAuthLink.base64URL(Data(SHA256Helper.hash(verifier))))
        XCTAssertTrue((43...128).contains(verifier.count))
    }

    func testAuthLinkAsksForOneScopeOffline() {
        let link = OAuthLink.authLink(redirectURI: "http://127.0.0.1:5555", scope: GoogleConstants.scopes["readonly"]!, challenge: "c", state: "s")
        let query = MailHTTP.parseQuery(URL(string: link)!.query!)
        XCTAssertEqual(query["scope"], GoogleConstants.scopes["readonly"])
        XCTAssertEqual(query["code_challenge_method"], "S256")
        XCTAssertEqual(query["access_type"], "offline")
        XCTAssertEqual(query["prompt"], "consent select_account")
        XCTAssertEqual(query["client_id"], GoogleConstants.clientID)
        XCTAssertEqual(query["state"], "s")
    }

    func testMetadataTokenIsRefusedWithoutAskingGoogle() async {
        keychain.items["\(GoogleConstants.tokenService)|x@example.com"] = #"{"refresh":"r","scope":"metadata"}"#
        var asked = false
        let auth = GoogleAuth(dataDir: folder, keychain: keychain, transport: { asked = true; return (Data(), response($0.url!)) }, openURL: { _ in })
        do { _ = try await auth.accessToken("x@example.com"); XCTFail("should refuse") } catch {
            XCTAssertEqual((error as? MailError)?.kind, .legacyScope)
            XCTAssertFalse(asked)
        }
    }

    func testMetadataScopeIsNoLongerOffered() {
        XCTAssertEqual(Set(GoogleConstants.scopes.keys), ["readonly", "act"])
        XCTAssertFalse(GoogleConstants.scopes.values.joined().contains("gmail.metadata"))
    }

    func testRefreshTokenGivesAccessToken() async throws {
        keychain.items["\(GoogleConstants.tokenService)|x@example.com"] = #"{"refresh":"r","scope":"readonly"}"#
        let token = try await makeAuth().accessToken("x@example.com")
        XCTAssertEqual(token, "a")
    }

    func testMissingLoginMessageNamesTheCommandNotTheAddress() async {
        do { _ = try await makeAuth().accessToken("x@example.com", service: GoogleConstants.actService); XCTFail() } catch {
            let text = (error as? MailError)?.message ?? ""
            XCTAssertTrue(text.contains("ua-cli google login --scope act"))
            XCTAssertFalse(text.contains("x@example.com"))
        }
    }
}

import CryptoKit
enum SHA256Helper { static func hash(_ text: String) -> [UInt8] { Array(SHA256.hash(data: Data(text.utf8))) } }

final class KeychainCLITests: XCTestCase {
    func testSecretStaysOutOfArgv() throws {
        var calls: [(args: [String], stdin: String?)] = []
        let keychain = SecurityCLIKeychain { _, args, stdin in
            calls.append((args, stdin))
            return args.first == "find-generic-password" ? (0, "s3cret\n") : (0, "")
        }
        try keychain.set(service: "svc", account: "me@example.com", value: "s3cret")
        let write = calls.first { $0.args == ["-i"] }!
        XCTAssertFalse(calls.flatMap(\.args).joined(separator: " ").contains("s3cret"))
        XCTAssertTrue(write.stdin!.contains(PyText.hex(Array("s3cret".utf8))))
    }

    func testRefusesOptionInjection() {
        for account in ["me@example.com\t-A", "me@example.com\r-A", "-A", "a'b", "a b"] {
            var ran = false
            let keychain = SecurityCLIKeychain { _, _, _ in ran = true; return (0, "") }
            XCTAssertThrowsError(try keychain.set(service: "svc", account: account, value: "v"), account)
            XCTAssertFalse(ran)
        }
    }

    func testFailedWriteIsReported() {
        let keychain = SecurityCLIKeychain { _, args, _ in args.first == "-i" ? (0, "") : (44, "") }   // security -i exits 0 even when it failed
        XCTAssertThrowsError(try keychain.set(service: "svc", account: "a@example.com", value: "v"))
    }
}

final class LoopbackTests: XCTestCase {
    func callback(_ query: String, state: String = "good") async throws -> String {
        let server = try LoopbackServer()
        defer { server.close() }
        let url = URL(string: "http://127.0.0.1:\(server.port)/\(query)")!
        Task { _ = try? await URLSession.shared.data(from: url) }
        return try await server.waitForCode(state: state, timeout: 5)
    }

    func testReturnsCode() async throws {
        let code = try await callback("?code=abc&state=good")
        XCTAssertEqual(code, "abc")
    }

    /// A request with the wrong state is answered 404 and ignored; it must not abort the login.
    func testWrongStateIsIgnoredAndTheRightOneStillSucceeds() async throws {
        let server = try LoopbackServer()
        defer { server.close() }
        let base = "http://127.0.0.1:\(server.port)"
        Task {
            let (_, bad) = try await URLSession.shared.data(from: URL(string: base + "/?code=stolen&state=evil")!)
            XCTAssertEqual((bad as? HTTPURLResponse)?.statusCode, 404)
            _ = try? await URLSession.shared.data(from: URL(string: base + "/?code=abc&state=good")!)
        }
        let code = try await server.waitForCode(state: "good", timeout: 5)
        XCTAssertEqual(code, "abc")
    }

    func testOnlyAWrongStateTimesOutAndNeverShowsSignedIn() async throws {
        let server = try LoopbackServer()
        defer { server.close() }
        let page = Task { () -> String in
            let (data, _) = try await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(server.port)/?code=x&state=evil")!)
            return String(decoding: data, as: UTF8.self)
        }
        do { _ = try await server.waitForCode(state: "good", timeout: 0.6); XCTFail() } catch { XCTAssertTrue("\(error)".contains("Timed out")) }
        let body = try await page.value
        XCTAssertFalse(body.contains("signed in"))
    }

    func testMissingStateIsIgnoredToo() async throws {
        let server = try LoopbackServer()
        defer { server.close() }
        Task { _ = try? await URLSession.shared.data(from: URL(string: "http://127.0.0.1:\(server.port)/?code=x")!) }
        do { _ = try await server.waitForCode(state: "good", timeout: 0.5); XCTFail() } catch { XCTAssertTrue("\(error)".contains("Timed out")) }
    }

    /// The limit is a total per connection: a client that drips one byte at a time cannot hold the login.
    func testSlowClientCannotDefeatTheTimeout() async throws {
        let server = try LoopbackServer()
        defer { server.close() }
        let port = server.port
        let drip = Task.detached {
            let fd = socket(AF_INET, SOCK_STREAM, 0)
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            for byte in Array("GET /?code=x&state=good HTTP/1.1".utf8) {   // no newline: the request line never ends
                var b = byte; _ = send(fd, &b, 1, 0)
                try? await Task.sleep(nanoseconds: 400_000_000)
                if Task.isCancelled { break }
            }
            close(fd)
        }
        defer { drip.cancel() }
        let start = Date()
        do { _ = try await server.waitForCode(state: "good", timeout: 1.5); XCTFail() } catch { XCTAssertTrue("\(error)".contains("Timed out")) }
        XCTAssertLessThan(Date().timeIntervalSince(start), 3)
    }

    func testResettingClientDoesNotKillTheProcess() async throws {
        signal(SIGPIPE, SIG_DFL)   // other tests already ignored it: the server itself must do so
        let server = try LoopbackServer()
        defer { server.close() }
        let port = server.port
        Task.detached {   // many clients send a full request, then close with RST before reading the answer
            for _ in 0..<40 {
                let fd = socket(AF_INET, SOCK_STREAM, 0)
                var address = sockaddr_in()
                address.sin_family = sa_family_t(AF_INET); address.sin_port = port.bigEndian; address.sin_addr.s_addr = inet_addr("127.0.0.1")
                _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { connect(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                let request = Array("GET /?code=x&state=evil HTTP/1.1\r\n\r\n".utf8)
                _ = send(fd, request, request.count, 0)
                var linger = linger(l_onoff: 1, l_linger: 0)
                setsockopt(fd, SOL_SOCKET, SO_LINGER, &linger, socklen_t(MemoryLayout<linger>.size))
                close(fd)
                usleep(2000)
            }
        }
        do { _ = try await server.waitForCode(state: "good", timeout: 1.0); XCTFail() } catch { XCTAssertTrue("\(error)".contains("Timed out")) }   // still alive
    }

    func testReportsDenial() async {
        do { _ = try await callback("?error=access_denied&state=good"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("access_denied")) }
    }

    func testIgnoresRequestsWithoutQuery() async throws {
        let server = try LoopbackServer()
        defer { server.close() }
        let base = "http://127.0.0.1:\(server.port)"
        Task {
            _ = try? await URLSession.shared.data(from: URL(string: base + "/favicon.ico")!)
            _ = try? await URLSession.shared.data(from: URL(string: base + "/?code=abc&state=good")!)
        }
        let code = try await server.waitForCode(state: "good", timeout: 5)
        XCTAssertEqual(code, "abc")
    }

    func testTimesOut() async throws {
        let server = try LoopbackServer()
        defer { server.close() }
        do { _ = try await server.waitForCode(state: "s", timeout: 0.4); XCTFail() } catch { XCTAssertTrue("\(error)".contains("Timed out")) }
    }
}
