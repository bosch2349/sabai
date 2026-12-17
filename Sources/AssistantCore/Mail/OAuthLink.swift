import CryptoKit
import Foundation

enum OAuthLink {
    static func randomURLSafe(bytes count: Int) -> String {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        precondition(status == errSecSuccess, "no secure random bytes")
        return base64URL(data)
    }

    static func base64URL(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    static func pkcePair() -> (verifier: String, challenge: String) {
        let verifier = randomURLSafe(bytes: 64)
        return (verifier, base64URL(Data(SHA256.hash(data: Data(verifier.utf8)))))
    }

    static func authLink(redirectURI: String, scope: String, challenge: String, state: String) -> String {
        let query = MailHTTP.query([("client_id", GoogleConstants.clientID), ("redirect_uri", redirectURI), ("response_type", "code"),
                                ("scope", scope), ("code_challenge", challenge), ("code_challenge_method", "S256"),
                                ("state", state), ("access_type", "offline"), ("prompt", "consent select_account")])
        return GoogleConstants.authURL + "?" + query
    }
}
