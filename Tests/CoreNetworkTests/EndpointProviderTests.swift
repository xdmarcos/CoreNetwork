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

    @Test("An endpoint with only the required properties has no headers, query or body")
    func defaults() throws {
        let endpoint = MinimalEndpoint()

        let request = try endpoint.asURLRequest()

        #expect(request.url?.absoluteString == "https://example.com/favorites")
        #expect(request.httpMethod == "DELETE")
        #expect(request.allHTTPHeaderFields?.isEmpty ?? true)
        #expect(request.httpBody == nil)
        #expect(endpoint.mockFile == nil)
    }

    @Test("A dictionary body is sent as JSON")
    func dictionaryBody() throws {
        let request = try BodyEndpoint(dictionary: .valid).asURLRequest()

        let body = try #require(request.httpBody?.jsonDictionary)
        #expect(body == ["stopID": 523])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test("A dictionary that isn't valid JSON fails with encodingBody instead of crashing")
    func invalidDictionaryBody() throws {
        let error = try #require(throws: ApiError.self) {
            try BodyEndpoint(dictionary: .invalid).asURLRequest()
        }

        #expect(error.knownError == .encodingBody)
    }

    @Test("A model body is encoded with the given encoder and sent as JSON")
    func encodableBody() throws {
        let encoder = JSONEncoder()
        encoder.keyEncodingStrategy = .convertToSnakeCase
        let endpoint = BodyEndpoint(model: NewFavorite(stopID: 523, displayName: "Home"))

        let request = try endpoint.asURLRequest(encoder: encoder)

        let body = try #require(request.httpBody?.jsonDictionary)
        #expect(body == ["stop_id": 523, "display_name": "Home"])
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/json")
    }

    @Test("Without an encoder, a model body uses a plain JSONEncoder")
    func encodableBodyDefaultEncoder() throws {
        let endpoint = BodyEndpoint(model: NewFavorite(stopID: 523, displayName: "Home"))

        let request = try endpoint.asURLRequest()

        let body = try #require(request.httpBody?.jsonDictionary)
        #expect(body == ["stopID": 523, "displayName": "Home"])
    }

    @Test("A model the encoder can't encode fails with encodingBody and keeps the cause")
    func encodableBodyFailure() throws {
        let endpoint = BodyEndpoint(model: NewFavorite(stopID: 523, displayName: "Home"))

        let error = try #require(throws: ApiError.self) {
            try endpoint.asURLRequest(encoder: FailingEncoder())
        }

        #expect(error.knownError == .encodingBody)
        #expect(error.originalError is FailingEncoder.Failure)
    }

    @Test("The endpoint's own Content-Type wins over the JSON default")
    func explicitContentType() throws {
        let endpoint = BodyEndpoint(
            headers: [.contentType: "application/vnd.api+json"],
            model: NewFavorite(stopID: 523, displayName: "Home")
        )

        let request = try endpoint.asURLRequest()

        #expect(request.value(forHTTPHeaderField: "Content-Type") == "application/vnd.api+json")
    }

    @Test("A multipart body sets the body, its Content-Type and Content-Length")
    func multipartBody() throws {
        var form = Multipart(boundary: "B")
        form.append("Abente y Lago", withName: "stop")

        let request = try BodyEndpoint(form: form).asURLRequest()

        #expect(request.httpBody == form.httpBody)
        #expect(request.value(forHTTPHeaderField: "Content-Type") == "multipart/form-data; boundary=B")
        #expect(request.value(forHTTPHeaderField: "Content-Length") == "\(form.httpBody.count)")
    }

    @Test("The body is the multipart form, then the model, then the dictionary")
    func bodyPrecedence() throws {
        var form = Multipart(boundary: "B")
        form.append("1", withName: "page")
        let model = NewFavorite(stopID: 1, displayName: "Model")

        let all = try BodyEndpoint(dictionary: .valid, model: model, form: form).asURLRequest()
        let modelAndDictionary = try BodyEndpoint(dictionary: .valid, model: model).asURLRequest()

        #expect(all.httpBody == form.httpBody)
        let body = try #require(modelAndDictionary.httpBody?.jsonDictionary)
        #expect(body == ["stopID": 1, "displayName": "Model"])
    }
}
