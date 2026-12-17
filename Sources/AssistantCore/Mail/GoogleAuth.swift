import Foundation

/// Sign in with Google (OAuth for installed apps: PKCE + loopback). Tokens live in the Keychain, never on disk.
public struct GoogleAuth {
    public let keychain: SecretStore
    public let pin: AccountPin
    let transport: HTTPTransport
    let openURL: (URL) -> Void
    let log: (String) -> Void
    let loginTimeout: TimeInterval

    public init(dataDir: URL = GoogleConstants.defaultDataDir(), keychain: SecretStore = SecurityCLIKeychain(),
                transport: @escaping HTTPTransport = MailHTTP.urlSession, openURL: @escaping (URL) -> Void,
                log: @escaping (String) -> Void = { print($0) }, loginTimeout: TimeInterval = GoogleConstants.loginTimeout) {
        self.pin = AccountPin(dataDir: dataDir)
        self.keychain = keychain
        self.transport = transport
        self.openURL = openURL
        self.log = log
        self.loginTimeout = loginTimeout
    }

    // MARK: account

    public func signedIn() throws -> String {
        guard let address = pin.current() else {   // no address in the message: errors reach the model
            throw MailError("Not signed in to Google. Run: ua-cli google login (already signed in? run: ua-cli google use <address>)", kind: .signedOut)
        }
        return address
    }

    public func use(_ address: String) throws {
        guard hasToken(address) else { throw MailError("There is no saved sign-in for that address. Run: ua-cli google login", kind: .noSavedLogin) }
        try pin.pin(address)
        log("Now using this account: \(address)")
    }

    /// Removes this account's read and act tokens from the Keychain. The client secret and the pinned address stay.
    public func disconnect(_ address: String) throws {
        var failed = false
        for service in [GoogleConstants.tokenService, GoogleConstants.actService] {
            do { try keychain.delete(service: service, account: address) } catch { failed = true }
        }
        if failed || hasToken(address) || hasActToken(address) {
            throw MailError("I could not remove the Google sign-in from your Keychain, so Sabai is still connected. Try again, or remove it in Keychain Access.")
        }
    }

    public func hasToken(_ address: String) -> Bool {
        keychain.get(service: GoogleConstants.tokenService, account: address) != nil
    }

    public func hasActToken(_ address: String) -> Bool {
        keychain.get(service: GoogleConstants.actService, account: address) != nil
    }

    public func tokenScope(_ address: String) -> String? {
        guard let saved = keychain.get(service: GoogleConstants.tokenService, account: address) else { return nil }
        return (Self.savedToken(saved)?["scope"])
    }

    static func savedToken(_ json: String) -> [String: String]? {
        (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: String]
    }

    // MARK: tokens

    public func accessToken(_ address: String, service: String = GoogleConstants.tokenService) async throws -> String {
        guard let saved = keychain.get(service: service, account: address) else {
            let scope = service == GoogleConstants.actService ? " --scope act" : ""
            throw MailError("No saved sign-in. Run: ua-cli google login\(scope)", kind: .noSavedLogin)   // no address: errors reach the model
        }
        guard let token = Self.savedToken(saved), let refresh = token["refresh"] else {
            throw MailError("The saved sign-in is damaged. Sign in again: ua-cli google login", kind: .noSavedLogin)
        }
        if token["scope"] == "metadata" { throw MailError(GoogleConstants.relogin, kind: .legacyScope) }
        let reply = try await postToken(["refresh_token": refresh, "grant_type": "refresh_token"])
        guard let access = reply["access_token"] as? String else { throw MailError("The token reply has no access_token.") }
        return access
    }

    /// Developers keep it in the Keychain. The released app carries it in Info.plist, put there by scripts/bundle.sh and never in git:
    /// Google does not treat an installed app's client secret as confidential, and sign-in still needs the user and PKCE.
    static func clientSecret(_ keychain: SecretStore, info: [String: Any]? = Bundle.main.infoDictionary) -> String? {
        if let own = keychain.get(service: GoogleConstants.secretService, account: GoogleConstants.clientID) { return own }
        let bundled = info?["SabaiGoogleClientSecret"] as? String
        return bundled?.isEmpty == false ? bundled : nil
    }

    func postToken(_ fields: [String: String]) async throws -> [String: Any] {
        guard let secret = Self.clientSecret(keychain) else {
            throw MailError("The OAuth client secret is missing from the app and the Keychain (\(GoogleConstants.secretService)).")
        }
        var request = URLRequest(url: URL(string: GoogleConstants.tokenURL)!, timeoutInterval: 30)
        request.httpMethod = "POST"
        request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        let all = ["client_id": GoogleConstants.clientID, "client_secret": secret].merging(fields) { $1 }
        request.httpBody = Data(MailHTTP.query(all.sorted { $0.key < $1.key }.map { ($0.key, $0.value) }).utf8)
        let (data, response) = try await transport(request)
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard (200..<300).contains(response.statusCode) else {
            let reason = json?["error"] as? String ?? ""
            throw MailError("Token request failed: \(response.statusCode) \(reason)", kind: reason == "invalid_grant" ? .noSavedLogin : .other)
        }
        guard let json else { throw MailError("The token reply is not a JSON object.") }
        return json
    }

    func profile(_ accessToken: String) async throws -> (address: String, total: Int) {
        var request = URLRequest(url: URL(string: GoogleConstants.gmailBase + "profile")!, timeoutInterval: 30)
        request.setValue("Bearer \(accessToken)", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let address = json["emailAddress"] as? String else {
            throw MailError("Could not read the Google profile: HTTP \(response.statusCode)")
        }
        return (address, (json["messagesTotal"] as? Int) ?? 0)
    }

    public func check(_ address: String) async throws {
        let me = try await profile(try await accessToken(address))
        log("Connection OK: \(me.address) (\(Self.grouped(me.total)) messages)")
    }

    static func grouped(_ number: Int) -> String {
        var digits = String(abs(number)), out = ""
        while digits.count > 3 { out = "," + digits.suffix(3) + out; digits = String(digits.dropLast(3)) }
        return (number < 0 ? "-" : "") + digits + out
    }
}
