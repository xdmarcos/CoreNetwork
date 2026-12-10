@testable import CoreNetwork
import Foundation
import os

/// Serves scripted replies to a real `URLSession`, so ``SessionImpl`` and the Combine path run as
/// they would against a server. Replies are keyed by host, so tests running in parallel each use
/// their own host.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    // `@unchecked`: URLProtocol is an open Foundation class; this subclass adds no stored state.
    private static let replies = OSAllocatedUnfairLock<[String: StubSession.Reply]>(initialState: [:])

    /// A session whose requests to `host` get `reply`.
    static func session(host: String, reply: StubSession.Reply) -> SessionImpl {
        replies.withLock { $0[host] = reply }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return SessionImpl(configuration: configuration)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let url = request.url, let reply = Self.replies.withLock({ $0[url.host ?? ""] }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        let response = HTTPURLResponse(
            url: url,
            statusCode: reply.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "\(reply.mimeType); charset=utf-8"]
        )!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
