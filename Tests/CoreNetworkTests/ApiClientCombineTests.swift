import Combine
@testable import CoreNetwork
import Foundation
import Testing

@Suite("ApiClient with Combine")
struct ApiClientCombineTests {
    @Test("Publishes the decoded answer, then finishes")
    func success() async throws {
        let session = StubURLProtocol.session(host: "combine-success.test", reply: .init())
        let client = ApiClient(session: session)

        var stops: [Stop] = []
        for try await stop in client.combineRequest(endpoint: TestEndpoint(baseURL: "combine-success.test"), responseModel: Stop.self).values {
            stops.append(stop)
        }

        #expect(stops == [Stop(name: "Abente y Lago")])
    }

    @Test("Fails with the same errors as the async path")
    func status() async throws {
        let session = StubURLProtocol.session(host: "combine-status.test", reply: .init(statusCode: 503))
        let client = ApiClient(session: session)
        let publisher = client.combineRequest(endpoint: TestEndpoint(baseURL: "combine-status.test"), responseModel: Stop.self)

        let error = try await #require(throws: ApiError.self) {
            for try await _ in publisher.values {}
        }

        #expect(error.statusCode == 503)
        #expect(error.knownError == .statusCodeNotAllowed)
    }

    @Test("An endpoint that can't form a URL fails at once")
    func badURL() async throws {
        let client = ApiClient(session: StubSession())
        let publisher = client.combineRequest(endpoint: TestEndpoint(path: "no-leading-slash"), responseModel: Stop.self)

        let error = try await #require(throws: ApiError.self) {
            for try await _ in publisher.values {}
        }

        #expect(error.knownError == .urlComponents)
    }

    @Test("EmptyResponse accepts an empty answer that has no MIME type")
    func emptyResponse() async throws {
        let host = "combine-empty.test"
        let session = StubURLProtocol.session(host: host, reply: .init(body: Data(), statusCode: 204, mimeType: nil))
        let client = ApiClient(session: session)
        let publisher = client.combineRequest(
            endpoint: TestEndpoint(baseURL: host, method: .delete),
            responseModel: EmptyResponse.self
        )

        var answers: [EmptyResponse] = []
        for try await answer in publisher.values {
            answers.append(answer)
        }

        #expect(answers == [EmptyResponse()])
    }
}
