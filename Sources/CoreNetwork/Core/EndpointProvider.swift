//
//  EndpointProvider.swift
//
//
//  Created by Marcos A. González Piñeiro on 19/12/2023.
//

import Foundation

/// Describes one request. Endpoints are passed to ``ApiClient``, which runs off the caller's actor,
/// so they must be `Sendable`: compute `body` and `multipart` on demand rather than storing them.
///
/// Only `scheme`, `baseURL`, `path` and `method` are required; the other properties default to `nil`.
///
/// The request body is the first of these that isn't `nil`: ``multipart``, ``encodableBody``, ``body``.
/// A JSON body (``encodableBody`` or ``body``) is sent with `Content-Type: application/json`,
/// unless ``headers`` set another `Content-Type`.
public protocol EndpointProvider: Sendable {

    var scheme: CoreHTTPScheme { get }
    /// The host only, such as `api.example.com`: no scheme and no path.
    var baseURL: String { get }
    /// The path, starting with `/`.
    var path: String { get }
    var method: CoreHTTPMethod { get }
    var authorization: CoreHTTPAuthorizationMethod? { get }
    var headers: [CoreHTTPHeaderKey: String]? { get }
    var queryItems: [URLQueryItem]? { get }
    /// A JSON body as a dictionary, serialized with `JSONSerialization`.
    var body: [String: Any]? { get }
    /// A JSON body as a model, encoded with the request options' ``RequestOptions/encoder``.
    var encodableBody: (any Encodable & Sendable)? { get }
    /// Not used by CoreNetwork. Kept so existing endpoints compile; it will be removed in 3.0.
    var mockFile: String? { get }
    /// A `multipart/form-data` body.
    var multipart: Multipart? { get }
}

public extension EndpointProvider {
    var authorization: CoreHTTPAuthorizationMethod? { nil }
    var headers: [CoreHTTPHeaderKey: String]? { nil }
    var queryItems: [URLQueryItem]? { nil }
    var body: [String: Any]? { nil }
    var encodableBody: (any Encodable & Sendable)? { nil }
    var mockFile: String? { nil }
    var multipart: Multipart? { nil }
}
