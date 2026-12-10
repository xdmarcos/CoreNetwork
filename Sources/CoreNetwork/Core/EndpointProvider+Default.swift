//
//  EndpointProvider+Basic.swift
//
//
//  Created by Marcos A. González Piñeiro on 19/12/2023.
//

import Foundation

extension EndpointProvider {

    /// Builds the request.
    ///
    /// - Parameter encoder: Encodes ``encodableBody``; `nil` uses a `JSONEncoder`.
    func asURLRequest(encoder: DataEncoder? = nil) throws -> URLRequest {

        var urlComponents = URLComponents()
        urlComponents.scheme = scheme.rawValue
        urlComponents.host =  baseURL
        urlComponents.path = path
        if let queryItems = queryItems {
            urlComponents.queryItems = queryItems
        }
        guard let url = urlComponents.url else {
            throw ApiError(customError: .urlComponents)
        }

        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = method.rawValue

        if let customHeaders = headers {
            let mappedHeaders: [String: String] = customHeaders.reduce([:]) { partial, current in
                var next = partial
                next[current.key.rawValue] = current.value
                return next
            }

            urlRequest.allHTTPHeaderFields = mappedHeaders
        }

        if let authorization = authorization {
            urlRequest.addValue(authorization.value, forHTTPHeaderField: CoreHTTP.HeaderKey.authorization.rawValue)
        }

        if let multipart {
            urlRequest.setValue(multipart.contentType, forHTTPHeaderField: CoreHTTPHeaderKey.contentType.rawValue)
            urlRequest.setValue("\(multipart.length)", forHTTPHeaderField: CoreHTTPHeaderKey.contentLength.rawValue)
            urlRequest.httpBody = multipart.httpBody
        } else if let encodableBody {
            do {
                urlRequest.httpBody = try (encoder ?? JSONEncoder()).encode(encodableBody)
            } catch {
                throw ApiError(customError: .encodingBody, originalError: error)
            }
            urlRequest.setJSONContentTypeIfMissing()
        } else if let body {
            // `JSONSerialization` raises an Objective-C exception, which Swift can't catch, for
            // values it can't serialize, such as a `Date`. Check first.
            guard JSONSerialization.isValidJSONObject(body) else {
                throw ApiError(customError: .encodingBody)
            }
            do {
                urlRequest.httpBody = try JSONSerialization.data(withJSONObject: body, options: [])
            } catch {
                throw ApiError(customError: .encodingBody, originalError: error)
            }
            urlRequest.setJSONContentTypeIfMissing()
        }

        return urlRequest
    }
}

private extension URLRequest {
    mutating func setJSONContentTypeIfMissing() {
        let key = CoreHTTPHeaderKey.contentType.rawValue
        guard value(forHTTPHeaderField: key) == nil else { return }
        setValue(CoreHTTPMimeType.json.rawValue, forHTTPHeaderField: key)
    }
}
