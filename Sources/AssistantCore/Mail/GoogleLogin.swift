import Foundation

extension GoogleAuth {
    /// Returns the address that signed in (which may differ from the account Sabai uses).
    @discardableResult
    public func login(scope scopeName: String, accept: ((String) throws -> Void)? = nil) async throws -> String {
        guard let scope = GoogleConstants.scopes[scopeName], let notice = GoogleConstants.notices[scopeName] else {
            throw MailError("Unknown permission: use readonly or act")
        }
        log("[Sabai] \(notice)\n\(GoogleConstants.privacyNotice)\n")
        let pkce = OAuthLink.pkcePair(), state = OAuthLink.randomURLSafe(bytes: 16)
        let server = try LoopbackServer()
        defer { server.close() }
        let redirect = "http://127.0.0.1:\(server.port)"
        let link = OAuthLink.authLink(redirectURI: redirect, scope: scope, challenge: pkce.challenge, state: state)
        log("Opening the Google sign-in window in your browser. If it does not open, visit this address:\n" + link)
        if let url = URL(string: link) { openURL(url) }
        let code = try await server.waitForCode(state: state, timeout: loginTimeout)
        let tokens = try await postToken(["code": code, "code_verifier": pkce.verifier,
                                          "grant_type": "authorization_code", "redirect_uri": redirect])
        try Task.checkCancellation()   // Cancel: nothing is saved
        return try await save(tokens, scopeName: scopeName, accept: accept)
    }

    /// Google lets the user untick a permission: every one that was asked for must be in the answer. No `scope` field: nothing to check.
    private func checkGranted(_ tokens: [String: Any], scopeName: String) throws {
        guard let granted = (tokens["scope"] as? String).map({ Set($0.split(separator: " ").map(String.init)) }) else { return }
        guard (GoogleConstants.scopes[scopeName] ?? "").split(separator: " ").allSatisfy({ granted.contains(String($0)) }) else {
            throw MailError("Not every permission was allowed, so nothing was saved. Connect again and leave every box ticked.")
        }
    }

    private func save(_ tokens: [String: Any], scopeName: String, accept: ((String) throws -> Void)?) async throws -> String {
        guard let refresh = tokens["refresh_token"] as? String, let access = tokens["access_token"] as? String else {
            throw MailError("No refresh token was received. Sign in again.")
        }
        try checkGranted(tokens, scopeName: scopeName)
        let me = try await profile(access)
        try accept?(me.address)
        let service = scopeName == "act" ? GoogleConstants.actService : GoogleConstants.tokenService
        let saved = try JSONSerialization.data(withJSONObject: ["refresh": refresh, "scope": scopeName], options: [.sortedKeys])
        try Task.checkCancellation()   // disconnected meanwhile: write nothing back
        try keychain.set(service: service, account: me.address, value: String(decoding: saved, as: UTF8.self))
        log("Signed in: \(me.address) (permission: \(scopeName), \(Self.grouped(me.total)) messages)")
        try pinFirstLogin(me.address)
        return me.address
    }

    /// Only a missing pin file means "first login". A damaged pin is neither used nor replaced silently.
    private func pinFirstLogin(_ address: String) throws {
        if !pin.exists { try pin.pin(address); return }
        guard pin.current() != address else { return }
        let current = pin.current() ?? "(account file damaged — no account)"
        log("Note: Sabai keeps using \(current). To switch: ua-cli google use \(address)")
    }
}
