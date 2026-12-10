import Combine
@testable import CoreNetwork
import Foundation
import os

/// A ``Session`` that answers every request with one scripted reply and records the requests.
final class StubSession: Session {
    struct Reply: Sendable {
        var body = Data(#"{"name":"Abente y Lago"}"#.utf8)
        var statusCode = 200
        var mimeType = "application/json"
    }

    private let reply: Result<Reply, URLError>
    private let recorded = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    init(_ reply: Result<Reply, URLError> = .success(Reply())) {
        self.reply = reply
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
        recorded.withLock { $0.append(request) }
        let reply = try reply.get()
        let response = HTTPURLResponse(
            url: request.url!,
            statusCode: reply.statusCode,
            httpVersion: "HTTP/1.1",
            headerFields: ["Content-Type": "\(reply.mimeType); charset=utf-8"]
        )!
        return (reply.body, response)
    }
}
