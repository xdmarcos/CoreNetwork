import Combine
@testable import CoreNetwork
import Foundation
import os

/// A ``Session`` that answers requests with scripted replies, in order, and records the requests.
/// The last reply answers every request after it.
final class StubSession: Session {
    struct Reply: Sendable {
        var body = Data(#"{"name":"Abente y Lago"}"#.utf8)
        var statusCode = 200
        /// `nil` sends no `Content-Type`.
        var mimeType: String? = "application/json"

        func response(for url: URL) -> HTTPURLResponse {
            HTTPURLResponse(
                url: url,
                statusCode: statusCode,
                httpVersion: "HTTP/1.1",
                headerFields: mimeType.map { ["Content-Type": "\($0); charset=utf-8"] } ?? [:]
            )!
        }
    }

    private let replies: [Result<Reply, URLError>]
    private let recorded = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    init(_ reply: Result<Reply, URLError> = .success(Reply())) {
        self.replies = [reply]
    }

    init(replies: [Result<Reply, URLError>]) {
        precondition(!replies.isEmpty, "A stub needs at least one reply")
        self.replies = replies
    }

    var requests: [URLRequest] { recorded.withLock { $0 } }

    func data(for request: URLRequest) async throws -> (Data, URLResponse) {
        try answer(request)
    }

    func dataTaskPublisher(for request: URLRequest) -> URLSession.DataTaskPublisher {
        // URLSession's publisher type can't be faked; the Combine path is tested through
        // `StubURLProtocol` instead.
        URLSession.shared.dataTaskPublisher(for: request)
    }

    private func answer(_ request: URLRequest) throws -> (Data, URLResponse) {
        let index = recorded.withLock {
            $0.append(request)
            return $0.count - 1
        }
        let reply = try replies[min(index, replies.count - 1)].get()
        return (reply.body, reply.response(for: request.url!))
    }
}
