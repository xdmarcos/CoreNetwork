@testable import CoreNetwork
import Foundation
import Testing

@Suite("ApiClient with async/await")
struct ApiClientTests {
    @Test("Builds the request from the endpoint, asks for the options' MIME type and decodes the answer")
    func success() async throws {
        let session = StubSession()
        let client = ApiClient(session: session)

        let stop = try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)

        #expect(stop == Stop(name: "Abente y Lago"))
        let request = try #require(session.requests.first)
        #expect(request.url?.absoluteString == "https://example.com/stops?id=523")
        #expect(request.httpMethod == "GET")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/json")
    }

    @Test("Decodes with the response options' decoder")
    func usesOptionsDecoder() async throws {
        let client = ApiClient(session: StubSession())

        let stop = try await client.asyncRequest(
            endpoint: TestEndpoint(),
            responseModel: Stop.self,
            requestOptions: RequestOptionsImpl(),
            responseOptions: ResponseOptionsImpl(decoder: FixedDecoder())
        )

        #expect(stop.name == "From the options' decoder")
    }

    @Test("A status outside the success range fails with that status", arguments: [
        (429, KnownErrors.ErrorCode.statusCodeNotAllowed),
        (401, .unauthorized),
        (403, .forbidden)
    ])
    func status(code: Int, expected: KnownErrors.ErrorCode) async throws {
        let client = ApiClient(session: StubSession(.success(.init(statusCode: code))))

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.statusCode == code)
        #expect(error.knownError == expected)
    }

    @Test("An unexpected MIME type fails")
    func mimeType() async throws {
        let client = ApiClient(session: StubSession(.success(.init(mimeType: "text/html"))))

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.knownError == .mimeTypeNotValid)
    }

    @Test("A MIME type in the allowed list passes")
    func allowedMimeType() async throws {
        let client = ApiClient(session: StubSession(.success(.init(mimeType: "text/html"))))

        let stop = try await client.asyncRequest(
            endpoint: TestEndpoint(),
            responseModel: Stop.self,
            requestOptions: RequestOptionsImpl(),
            responseOptions: ResponseOptionsImpl(mimeTypes: [.json, .html])
        )

        #expect(stop.name == "Abente y Lago")
    }

    @Test("An empty body and a body that doesn't decode fail with their own codes")
    func badBodies() async throws {
        let empty = ApiClient(session: StubSession(.success(.init(body: Data()))))
        let emptyError = try await #require(throws: ApiError.self) {
            try await empty.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }
        #expect(emptyError.knownError == .responseContentDataUnavailable)

        let garbled = ApiClient(session: StubSession(.success(.init(body: Data("{".utf8)))))
        let garbledError = try await #require(throws: ApiError.self) {
            try await garbled.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }
        #expect(garbledError.knownError == .decodingData)
        #expect(garbledError.originalError is DecodingError)
    }

    @Test("A transport failure becomes an unknown error that keeps the original")
    func transport() async throws {
        let client = ApiClient(session: StubSession(.failure(URLError(.notConnectedToInternet))))

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self)
        }

        #expect(error.knownError == .unknown)
        #expect(error.statusCode == 0)
        #expect((error.originalError as? URLError)?.code == .notConnectedToInternet)
    }

    @Test("An endpoint that can't form a URL fails before anything is sent")
    func badURL() async throws {
        let session = StubSession()
        let client = ApiClient(session: session)

        let error = try await #require(throws: ApiError.self) {
            try await client.asyncRequest(endpoint: TestEndpoint(path: "no-leading-slash"), responseModel: Stop.self)
        }

        #expect(error.knownError == .urlComponents)
        #expect(session.requests.isEmpty)
    }

    @Test("One client serves requests from several tasks at once")
    func concurrentUse() async throws {
        let session = StubSession()
        let client = ApiClient(session: session)

        let names = try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    try await client.asyncRequest(endpoint: TestEndpoint(), responseModel: Stop.self).name
                }
            }
            return try await group.reduce(into: []) { $0.append($1) }
        }

        #expect(names == Array(repeating: "Abente y Lago", count: 8))
        #expect(session.requests.count == 8)
    }
}
