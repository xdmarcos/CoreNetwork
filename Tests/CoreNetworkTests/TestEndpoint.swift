@testable import CoreNetwork
import Foundation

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

struct Stop: Decodable, Equatable, Sendable {
    let name: String
}

/// A decoder that ignores the data, to show the client uses the options' decoder.
struct FixedDecoder: DataDecoder {
    func decode<T: Decodable>(_ type: T.Type, from: Data) throws -> T {
        try JSONDecoder().decode(T.self, from: Data(#"{"name":"From the options' decoder"}"#.utf8))
    }
}
