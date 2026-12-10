@testable import CoreNetwork
import Foundation
import os

/// Implements every requirement, as endpoints written for 2.0 do, so it also shows they still compile.
struct TestEndpoint: EndpointProvider {
    var scheme: CoreHTTPScheme = .https
    var baseURL = "example.com"
    var path = "/stops"
    var method: CoreHTTPMethod = .get
    var authorization: CoreHTTPAuthorizationMethod?
    var headers: [CoreHTTPHeaderKey: String]?
    var queryItems: [URLQueryItem]? = [URLQueryItem(name: "id", value: "523")]
    var body: [String: Any]? { nil }
    var mockFile: String? { nil }
    var multipart: Multipart? { nil }
}

/// Implements only the required properties.
struct MinimalEndpoint: EndpointProvider {
    var scheme: CoreHTTPScheme { .https }
    var baseURL: String { "example.com" }
    var path: String { "/favorites" }
    var method: CoreHTTPMethod { .delete }
}

/// An endpoint whose body is configurable.
struct BodyEndpoint: EndpointProvider {
    enum JSONObject: Sendable {
        case valid
        /// Holds a `Date`, which `JSONSerialization` can't serialize.
        case invalid
    }

    var baseURL = "example.com"
    var headers: [CoreHTTPHeaderKey: String]?
    var dictionary: JSONObject?
    var model: (any Encodable & Sendable)?
    var form: Multipart?

    var scheme: CoreHTTPScheme { .https }
    var path: String { "/favorites" }
    var method: CoreHTTPMethod { .post }

    var body: [String: Any]? {
        switch dictionary {
        case .valid: ["stopID": 523]
        case .invalid: ["createdAt": Date()]
        case nil: nil
        }
    }

    var encodableBody: (any Encodable & Sendable)? { model }
    var multipart: Multipart? { form }
}

struct Stop: Decodable, Equatable, Sendable {
    let name: String
}

struct NewFavorite: Encodable, Sendable {
    let stopID: Int
    let displayName: String
}

/// A decoder that ignores the data, to show the client uses the options' decoder.
struct FixedDecoder: DataDecoder {
    func decode<T: Decodable>(_ type: T.Type, from: Data) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(#"{"name":"From the options' decoder"}"#.utf8))
    }
}

/// An encoder that always fails.
struct FailingEncoder: DataEncoder {
    struct Failure: Error {}

    func encode<T: Encodable>(_ value: T) throws -> Data {
        throw Failure()
    }
}

extension Data {
    /// The data as a JSON object, for comparing bodies without depending on key order.
    var jsonDictionary: NSDictionary? {
        (try? JSONSerialization.jsonObject(with: self)) as? NSDictionary
    }
}

/// An interceptor that adds an attempt header to each request, answers retry questions from a
/// script, and records what it was asked.
final class ScriptedInterceptor: RequestInterceptor, Sendable {
    struct Record {
        var adaptedRequestIDs: [UUID] = []
        var retryErrors: [ApiError] = []
    }

    private let adaptFailure: (any Error)?
    private let decisions: [RetryResult]
    private let record = OSAllocatedUnfairLock(initialState: Record())

    /// - Parameters:
    ///   - decisions: The answers to successive retry questions; `.doNotRetry` once they run out.
    ///   - adaptFailure: If set, adapting fails with it.
    init(decisions: [RetryResult] = [], adaptFailure: (any Error)? = nil) {
        self.decisions = decisions
        self.adaptFailure = adaptFailure
    }

    var adaptedRequestIDs: [UUID] { record.withLock { $0.adaptedRequestIDs } }
    var retryErrors: [ApiError] { record.withLock { $0.retryErrors } }

    func adapt(
        _ urlRequest: URLRequest,
        using state: RequestAdapterState,
        completion: @escaping (Result<URLRequest, Error>) -> Void
    ) {
        if let adaptFailure {
            completion(.failure(adaptFailure))
            return
        }
        let attempt = record.withLock {
            $0.adaptedRequestIDs.append(state.requestID)
            return $0.adaptedRequestIDs.count
        }
        var adapted = urlRequest
        adapted.setValue("\(attempt)", forHTTPHeaderField: "X-Attempt")
        completion(.success(adapted))
    }

    func retry(
        _ request: URLRequest,
        for session: Session,
        dueTo error: Error,
        completion: @escaping (RetryResult) -> Void
    ) {
        let index = record.withLock {
            // The client always passes an ApiError; anything else shows up as an unknown code.
            $0.retryErrors.append(error as? ApiError ?? ApiError(errorCode: "not an ApiError", message: "\(error)"))
            return $0.retryErrors.count - 1
        }
        completion(index < decisions.count ? decisions[index] : .doNotRetry)
    }
}

/// Polls `condition` until it's true or about two seconds have passed.
func waitUntil(_ condition: () -> Bool) async {
    for _ in 0..<200 where !condition() {
        try? await Task.sleep(for: .milliseconds(10))
    }
}

/// An interceptor that uses the state-aware methods: it retries until `maxRetries`, recording the
/// states it was given.
final class CountingRetrier: RequestInterceptor, Sendable {
    private let maxRetries: Int
    private let adaptIDs = OSAllocatedUnfairLock<[UUID]>(initialState: [])
    private let states = OSAllocatedUnfairLock<[RequestRetryState]>(initialState: [])

    init(maxRetries: Int) {
        self.maxRetries = maxRetries
    }

    var adaptedRequestIDs: [UUID] { adaptIDs.withLock { $0 } }
    var retryStates: [RequestRetryState] { states.withLock { $0 } }

    func adapt(
        _ urlRequest: URLRequest,
        using state: RequestAdapterState,
        completion: @escaping (Result<URLRequest, Error>) -> Void
    ) {
        adaptIDs.withLock { $0.append(state.requestID) }
        completion(.success(urlRequest))
    }

    func retry(
        _ request: URLRequest,
        using state: RequestRetryState,
        dueTo error: Error,
        completion: @escaping (RetryResult) -> Void
    ) {
        states.withLock { $0.append(state) }
        completion(state.retryCount < maxRetries ? .retry : .doNotRetry)
    }
}
