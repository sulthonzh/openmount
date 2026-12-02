import Foundation

/// URLProtocol-based HTTP stub: serves canned responses matched by URL
/// prefix. Tests build a URLSession whose configuration uses this
/// protocol, then inject that session into the service under test.
/// State is process-global: tests that use it set responses up front and
/// clear them when done (Swift Testing runs suites in parallel; prefix
/// keys must be unique per test to avoid cross-talk).
final class URLProtocolStub: URLProtocol {
    /// Maps a URL absolute-string prefix to a (status, body) reply.
    nonisolated(unsafe) static var responses: [String: (status: Int, body: String)] = [:]
    /// Recorded request URLs, in order.
    nonisolated(unsafe) static var requestedURLs: [String] = []

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let url = request.url?.absoluteString ?? ""
        Self.requestedURLs.append(url)
        let match = Self.responses.first { url.hasPrefix($0.key) }
        guard let match else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        guard let response = HTTPURLResponse(
            url: request.url ?? URL(string: "http://stub")!,
            statusCode: match.value.status,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "application/json"]
        ) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(match.value.body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

enum StubbedSession {
    /// URLSession whose traffic is served entirely by URLProtocolStub.
    static func make() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [URLProtocolStub.self]
        return URLSession(configuration: config)
    }
}
