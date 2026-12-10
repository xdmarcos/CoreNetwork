import Combine
@testable import CoreNetwork
import Foundation
import Testing

private struct Unrecoverable: Error {}

@Suite("RequestInterceptor with async/await", .timeLimit(.minutes(1)))
struct RequestInterceptorTests {
    private let unavailable = Result<StubSession.Reply, URLError>.success(.init(statusCode: 503))
    private let ok = Result<StubSession.Reply, URLError>.success(.init())

    @Test("Each attempt is adapted before it's sent")
    func adapts() async throws {
        let session = StubSession()
        let interceptor = ScriptedInterceptor()
        let client = ApiClient(session: session, interceptor: interceptor)

        _ = try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)

        let request = try #require(session.requests.first)
        #expect(request.value(forHTTPHeaderField: "X-Attempt") == "1")
        #expect(interceptor.retryErrors.isEmpty)
    }

    @Test("A failed attempt is retried when the interceptor says so, adapted again, with the same request ID")
    func retries() async throws {
        let session = StubSession(replies: [unavailable, ok])
        let interceptor = ScriptedInterceptor(decisions: [.retry])
        let client = ApiClient(session: session, interceptor: interceptor)

        let stop = try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)

        #expect(stop.name == "Abente y Lago")
        #expect(session.requests.map { $0.value(forHTTPHeaderField: "X-Attempt") } == ["1", "2"])
        let failure = try #require(interceptor.retryErrors.first)
        #expect(failure.statusCode == 503)
        #expect(Set(interceptor.adaptedRequestIDs).count == 1)
    }

    @Test("Failures in decoding are offered for retry too")
    func retriesDecodingFailures() async throws {
        let garbled = Result<StubSession.Reply, URLError>.success(.init(body: Data("{".utf8)))
        let session = StubSession(replies: [garbled, ok])
        let client = ApiClient(session: session, interceptor: ScriptedInterceptor(decisions: [.retry]))

        let stop = try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)

        #expect(stop.name == "Abente y Lago")
        #expect(session.requests.count == 2)
    }

    @Test("retryWithDelay waits before sending again")
    func retriesAfterDelay() async throws {
        let session = StubSession(replies: [unavailable, ok])
        let client = ApiClient(session: session, interceptor: ScriptedInterceptor(decisions: [.retryWithDelay(0.2)]))

        let elapsed = try await ContinuousClock().measure {
            _ = try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(elapsed >= .milliseconds(200))
        #expect(session.requests.count == 2)
    }

    @Test("doNotRetry ends with the attempt's error")
    func stops() async throws {
        let session = StubSession(unavailable)
        let client = ApiClient(session: session, interceptor: ScriptedInterceptor(decisions: [.doNotRetry]))

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.statusCode == 503)
        #expect(session.requests.count == 1)
    }

    @Test("doNotRetryWithError ends with the interceptor's error, as an ApiError")
    func stopsWithError() async throws {
        let client = ApiClient(
            session: StubSession(unavailable),
            interceptor: ScriptedInterceptor(decisions: [.doNotRetryWithError(Unrecoverable())])
        )

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.knownError == .unknown)
        #expect(error.originalError is Unrecoverable)
    }

    @Test("An ApiError from doNotRetryWithError is thrown as it is")
    func stopsWithApiError() async throws {
        let signedOut = ApiError(statusCode: 401, customError: .unauthorized)
        let client = ApiClient(
            session: StubSession(unavailable),
            interceptor: ScriptedInterceptor(decisions: [.doNotRetryWithError(signedOut)])
        )

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.knownError == .unauthorized)
        #expect(error.statusCode == 401)
    }

    @Test("When adapting fails, nothing is sent and nothing is retried")
    func adaptFailure() async throws {
        let session = StubSession()
        let interceptor = ScriptedInterceptor(decisions: [.retry], adaptFailure: Unrecoverable())
        let client = ApiClient(session: session, interceptor: interceptor)

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.originalError is Unrecoverable)
        #expect(session.requests.isEmpty)
        #expect(interceptor.retryErrors.isEmpty)
    }

    @Test("An endpoint that can't form a URL isn't adapted")
    func badURL() async throws {
        let interceptor = ScriptedInterceptor()
        let client = ApiClient(session: StubSession(), interceptor: interceptor)

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(path: "no-leading-slash"), responseModel: Stop.self)
        }

        #expect(error.knownError == .urlComponents)
        #expect(interceptor.adaptedRequestIDs.isEmpty)
    }

    @Test("The retrier learns how many retries came before, and stops when it decides")
    func retryCount() async throws {
        let session = StubSession(unavailable)
        let retrier = CountingRetrier(maxRetries: 2)
        let client = ApiClient(session: session, interceptor: retrier)

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.statusCode == 503)
        #expect(session.requests.count == 3)
        #expect(retrier.retryStates.map(\.retryCount) == [0, 1, 2])
        let requestID = try #require(retrier.adaptedRequestIDs.first)
        #expect(retrier.retryStates.allSatisfy { $0.requestID == requestID })
    }

    @Test("Each request gets its own ID and its own count")
    func separateRequests() async throws {
        let retrier = CountingRetrier(maxRetries: 0)
        let client = ApiClient(session: StubSession(unavailable), interceptor: retrier)

        for _ in 0..<2 {
            _ = try? await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(retrier.retryStates.map(\.retryCount) == [0, 0])
        #expect(Set(retrier.retryStates.map(\.requestID)).count == 2)
    }

    @Test("Cancelling while waiting to retry ends the request without sending again")
    func cancelDuringDelay() async throws {
        let session = StubSession(unavailable)
        let interceptor = ScriptedInterceptor(decisions: [.retryWithDelay(60)])
        let client = ApiClient(session: session, interceptor: interceptor)

        let task = Task {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }
        await waitUntil { !interceptor.retryErrors.isEmpty }
        task.cancel()

        let error = try await #require(throws: ApiError.self) {
            try await task.value
        }
        #expect(error.originalError is CancellationError)
        #expect(session.requests.count == 1)
    }
}

@Suite("RequestInterceptor with Combine", .timeLimit(.minutes(1)))
struct RequestInterceptorCombineTests {
    @Test("A failed attempt is retried, and each attempt is adapted")
    func retries() async throws {
        let host = "interceptor-retry.test"
        let session = StubURLProtocol.session(host: host, replies: [.init(statusCode: 503), .init()])
        let client = ApiClient(session: session, interceptor: ScriptedInterceptor(decisions: [.retry]))

        var stops: [Stop] = []
        for try await stop in client.combineRequest(endpoint: TestEndpoint(baseURL: host), responseModel: Stop.self).values {
            stops.append(stop)
        }

        #expect(stops == [Stop(name: "Abente y Lago")])
        let attempts = StubURLProtocol.requests(to: host).map { $0.value(forHTTPHeaderField: "X-Attempt") }
        #expect(attempts == ["1", "2"])
    }

    @Test("retryWithDelay waits before sending again")
    func retriesAfterDelay() async throws {
        let host = "interceptor-delay.test"
        let session = StubURLProtocol.session(host: host, replies: [.init(statusCode: 503), .init()])
        let client = ApiClient(session: session, interceptor: ScriptedInterceptor(decisions: [.retryWithDelay(0.2)]))
        let publisher = client.combineRequest(endpoint: TestEndpoint(baseURL: host), responseModel: Stop.self)

        let elapsed = try await ContinuousClock().measure {
            for try await _ in publisher.values {}
        }

        #expect(elapsed >= .milliseconds(200))
        #expect(StubURLProtocol.requests(to: host).count == 2)
    }

    @Test("doNotRetryWithError fails with the interceptor's error")
    func stopsWithError() async throws {
        let host = "interceptor-stop.test"
        let session = StubURLProtocol.session(host: host, reply: .init(statusCode: 503))
        let client = ApiClient(
            session: session,
            interceptor: ScriptedInterceptor(decisions: [.doNotRetryWithError(Unrecoverable())])
        )
        let publisher = client.combineRequest(endpoint: TestEndpoint(baseURL: host), responseModel: Stop.self)

        let error = try await #require(throws: ApiError.self) {
            for try await _ in publisher.values {}
        }

        #expect(error.originalError is Unrecoverable)
        #expect(StubURLProtocol.requests(to: host).count == 1)
    }

    @Test("doNotRetry fails with the attempt's error")
    func stops() async throws {
        let host = "interceptor-no-retry.test"
        let session = StubURLProtocol.session(host: host, reply: .init(statusCode: 503))
        let client = ApiClient(session: session, interceptor: ScriptedInterceptor())
        let publisher = client.combineRequest(endpoint: TestEndpoint(baseURL: host), responseModel: Stop.self)

        let error = try await #require(throws: ApiError.self) {
            for try await _ in publisher.values {}
        }

        #expect(error.statusCode == 503)
        #expect(StubURLProtocol.requests(to: host).count == 1)
    }

    @Test("The retrier learns how many retries came before")
    func retryCount() async throws {
        let host = "interceptor-count.test"
        let session = StubURLProtocol.session(host: host, reply: .init(statusCode: 503))
        let retrier = CountingRetrier(maxRetries: 1)
        let client = ApiClient(session: session, interceptor: retrier)
        let publisher = client.combineRequest(endpoint: TestEndpoint(baseURL: host), responseModel: Stop.self)

        let error = try await #require(throws: ApiError.self) {
            for try await _ in publisher.values {}
        }

        #expect(error.statusCode == 503)
        #expect(StubURLProtocol.requests(to: host).count == 2)
        #expect(retrier.retryStates.map(\.retryCount) == [0, 1])
        #expect(Set(retrier.adaptedRequestIDs + retrier.retryStates.map(\.requestID)).count == 1)
    }

    @Test("When adapting fails, nothing is sent")
    func adaptFailure() async throws {
        let host = "interceptor-adapt.test"
        let session = StubURLProtocol.session(host: host, reply: .init())
        let client = ApiClient(session: session, interceptor: ScriptedInterceptor(adaptFailure: Unrecoverable()))
        let publisher = client.combineRequest(endpoint: TestEndpoint(baseURL: host), responseModel: Stop.self)

        let error = try await #require(throws: ApiError.self) {
            for try await _ in publisher.values {}
        }

        #expect(error.originalError is Unrecoverable)
        #expect(StubURLProtocol.requests(to: host).isEmpty)
    }
}
