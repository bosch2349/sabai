import Foundation

/// One HTTP exchange. Injected so tests never reach the network. Non-2xx answers are returned, not thrown.
public typealias HTTPTransport = (URLRequest) async throws -> (Data, HTTPURLResponse)

public enum MailHTTP {
    /// One ephemeral session: nothing is cached or stored (mail bodies, tokens), and redirects are never followed,
    /// so a 307/308 cannot resend the client secret or a refresh token somewhere else.
    static let session: URLSession = makeSession()
    public static let urlSession: HTTPTransport = transport(using: session)

    static func makeConfiguration() -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        return configuration
    }

    static func makeSession() -> URLSession { URLSession(configuration: makeConfiguration(), delegate: NoRedirects(), delegateQueue: nil) }
    public static func makeTransport() -> HTTPTransport { transport(using: makeSession()) }

    private static func transport(using session: URLSession) -> HTTPTransport {
        return { request in
            var request = request
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw MailError("The network reply could not be read.") }
            return (data, http)
        }
    }

    private final class NoRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
    }

    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    public static func encode(_ text: String) -> String {
        text.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }

    /// `a=1&b=2`; repeated names allowed (like urlencode(doseq=True)).
    public static func query(_ pairs: [(String, String)]) -> String {
        pairs.map { "\(encode($0.0))=\(encode($0.1))" }.joined(separator: "&")
    }

    public static func parseQuery(_ query: String) -> [String: String] {
        var out: [String: String] = [:]
        for pair in query.split(separator: "&", omittingEmptySubsequences: true) {
            let kv = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            let key = decode(String(kv[0]))
            if !key.isEmpty { out[key] = decode(kv.count > 1 ? String(kv[1]) : "") }
        }
        return out
    }

    private static func decode(_ text: String) -> String {
        text.replacingOccurrences(of: "+", with: " ").removingPercentEncoding ?? text
    }
}
