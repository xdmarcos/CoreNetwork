@testable import CoreNetwork
import Foundation
import Testing

@Suite("EndpointProvider")
struct EndpointProviderTests {
    @Test("Headers and authorization become request headers")
    func headers() throws {
        let endpoint = TestEndpoint(
            method: .post,
            authorization: .bearer(token: "abc"),
            headers: [.acceptLanguage: "gl"]
        )

        let request = try endpoint.asURLRequest()

        #expect(request.httpMethod == "POST")
        #expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer abc")
        #expect(request.value(forHTTPHeaderField: "Accept-Language") == "gl")
    }

    @Test("Without query items the URL has no query")
    func noQuery() throws {
        let request = try TestEndpoint(queryItems: nil).asURLRequest()

        #expect(request.url?.absoluteString == "https://example.com/stops")
    }
}
