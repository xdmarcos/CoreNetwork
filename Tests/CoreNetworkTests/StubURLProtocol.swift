@testable import CoreNetwork
import Foundation
import os

/// Serves scripted replies to a real `URLSession`, so ``SessionImpl`` and the Combine path run as
/// they would against a server. Replies are keyed by host, so tests running in parallel each use
/// their own host. Each host's replies are used in order; the last one answers every request after it.
final class StubURLProtocol: URLProtocol, @unchecked Sendable {
    // `@unchecked`: URLProtocol is an open Foundation class; this subclass adds no stored state.

    private struct Script {
        var replies: [StubSession.Reply]
        var requests: [URLRequest] = []
    }

    private static let scripts = OSAllocatedUnfairLock<[String: Script]>(initialState: [:])

    /// A session whose requests to `host` get `reply`.
    static func session(host: String, reply: StubSession.Reply) -> SessionImpl {
        session(host: host, replies: [reply])
    }

    /// A session whose requests to `host` get `replies`, in order.
    static func session(host: String, replies: [StubSession.Reply]) -> SessionImpl {
        precondition(!replies.isEmpty, "A stub needs at least one reply")
        scripts.withLock { $0[host] = Script(replies: replies) }
        let configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [StubURLProtocol.self]
        return SessionImpl(configuration: configuration)
    }

    /// The requests sent to `host` so far.
    static func requests(to host: String) -> [URLRequest] {
        scripts.withLock { $0[host]?.requests ?? [] }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }

    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let request = request
        let host = request.url?.host ?? ""
        let reply: StubSession.Reply? = Self.scripts.withLock { scripts in
            guard var script = scripts[host] else { return nil }
            let reply = script.replies[min(script.requests.count, script.replies.count - 1)]
            script.requests.append(request)
            scripts[host] = script
            return reply
        }
        guard let url = request.url, let reply else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotFindHost))
            return
        }
        client?.urlProtocol(self, didReceive: reply.response(for: url), cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: reply.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
