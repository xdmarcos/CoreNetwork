//
//  ApiClient.swift
//
//
//  Created by Marcos A. González Piñeiro on 19/12/2023.
//

import Combine
import Foundation

/// Sends ``EndpointProvider`` requests through a ``Session``, validates the response against the
/// ``ResponseOptions`` and decodes it with the options' decoder.
///
/// The client holds only an immutable, `Sendable` session, so one instance can be shared freely.
/// Async requests run off the caller's actor (`@concurrent`), so decoding never blocks it.
///
/// In debug builds the client logs every request, response and error with `debugPrint`. Release
/// builds log nothing: responses can carry personal data, such as a rider's position.
public final class ApiClient: ApiClientProtocol, Sendable {

    public let session: Session

    public init(session: Session = SessionImpl.shared) {
        self.session = session
    }

    // MARK: Async/await

    @concurrent
    public func asyncRequest<T: Decodable>(
        endpoint: EndpointProvider,
        responseModel: T.Type
    ) async throws -> sending T {
        try await asyncRequest(
            endpoint: endpoint,
            responseModel: responseModel,
            requestOptions: RequestOptionsImpl(),
            responseOptions: ResponseOptionsImpl()
        )
    }

    @concurrent
    public func asyncRequest<T: Decodable>(
        endpoint: EndpointProvider,
        responseModel: T.Type,
        requestOptions: RequestOptions,
        responseOptions: ResponseOptions
    ) async throws -> sending T {
        do {
            let request = try makeRequest(endpoint: endpoint, options: requestOptions)
            let (data, response) = try await session.data(for: request)
            return try handle(data: data, response: response, options: responseOptions)
        } catch let error as ApiError {
            logError(error)
            throw error
        } catch {
            logError(error)
            throw ApiError(customError: .unknown, originalError: error)
        }
    }

    // MARK: Combine

    public func combineRequest<T: Decodable>(
        endpoint: EndpointProvider,
        responseModel: T.Type
    ) -> AnyPublisher<T, ApiError> {
        combineRequest(
            endpoint: endpoint,
            responseModel: responseModel,
            requestOptions: RequestOptionsImpl(),
            responseOptions: ResponseOptionsImpl()
        )
    }

    public func combineRequest<T: Decodable>(
        endpoint: EndpointProvider,
        responseModel: T.Type,
        requestOptions: RequestOptions,
        responseOptions: ResponseOptions
    ) -> AnyPublisher<T, ApiError> {
        let request: URLRequest
        do {
            request = try makeRequest(endpoint: endpoint, options: requestOptions)
        } catch {
            let apiError = error as? ApiError ?? ApiError(customError: .unknown, originalError: error)
            logError(apiError)
            return Fail(error: apiError).eraseToAnyPublisher()
        }

        return session
            .dataTaskPublisher(for: request)
            .tryMap { [self] output -> T in
                try handle(data: output.data, response: output.response, options: responseOptions)
            }
            .mapError { [self] error in
                logError(error)
                return error as? ApiError ?? ApiError(customError: .unknown, originalError: error)
            }
            .eraseToAnyPublisher()
    }

    // MARK: Request and response

    public func update(request: inout URLRequest, options: RequestOptions) {
        request.addAcceptMIMEType(mime: options.mimeType)
    }

    public func validate(response: URLResponse?, with options: ResponseOptions) throws {
        try validate(response: response, statusCodes: options.successStatusCodeRange)
        try validate(response: response, mimeTypes: options.mimeTypes)
    }
}

private extension ApiClient {
    func makeRequest(endpoint: EndpointProvider, options: RequestOptions) throws -> URLRequest {
        var request = try endpoint.asURLRequest()
        update(request: &request, options: options)
        logRequest(request: request, with: options)
        return request
    }

    func handle<T: Decodable>(data: Data, response: URLResponse, options: ResponseOptions) throws -> T {
        logResponse(response: response, data: data, with: options)
        try validate(response: response, with: options)
        let decoded: T = try decodeResponse(data: data, decoder: options.decoder)
        logDecodedResponse(data: decoded)
        return decoded
    }

    func validate(response: URLResponse?, statusCodes: ClosedRange<Int>?) throws {
        guard let allowlist = statusCodes else { return }

        guard let httpResponse = response as? HTTPURLResponse else {
            throw ApiError(customError: .invalidResponse)
        }

        if !allowlist.contains(httpResponse.statusCode) {
            var error = ApiError(statusCode: httpResponse.statusCode, customError: .statusCodeNotAllowed)
            if httpResponse.statusCode == KnownErrors.StatusCode.unauthorized.rawValue {
                error = ApiError(statusCode: httpResponse.statusCode, customError: .unauthorized)
            }

            if httpResponse.statusCode == KnownErrors.StatusCode.forbidden.rawValue {
                error = ApiError(statusCode: httpResponse.statusCode, customError: .forbidden)
            }

            throw error
        }
    }

    func validate(response: URLResponse?, mimeTypes: [CoreHTTPMimeType]?) throws {
        guard let allowlist = mimeTypes else { return }

        guard let mimeTypeResponse = response?.mimeType else {
            throw ApiError(customError: .invalidResponse)
        }

        let found = !allowlist.filter { $0.rawValue == mimeTypeResponse }.isEmpty
        guard found else {
            throw ApiError(customError: .mimeTypeNotValid)
        }
    }

    func decodeResponse<T: Decodable>(data: Data, decoder: DataDecoder) throws -> T {
        guard !data.isEmpty else {
            throw ApiError(customError: .responseContentDataUnavailable)
        }

        do {
            return try decoder.decode(T.self, from: data)
        } catch {
            throw ApiError(customError: .decodingData, originalError: error)
        }
    }
}

// MARK: - Debug logging

private extension ApiClient {
    func log(_ message: @autoclosure () -> String) {
        #if DEBUG
        debugPrint(message())
        #endif
    }

    func logError(_ error: Error) {
        log("‼️ \(error)")
    }

    func logRequest(request: URLRequest, with options: RequestOptions) {
        log("🛜 \(Self.self) Request info:")
        log("⬆️ options: \(options)")
        log("⬆️ method: \(request.httpMethod ?? "")")
        log("⬆️ url: \(request.url?.absoluteString ?? "")")
        log("⬆️ headers: \(request.allHTTPHeaderFields ?? [:])")
        log("⬆️ body: \(request.httpBody?.jsonObject ?? [:])")
        log("⬆️ END Request info")
    }

    func logResponse(response: URLResponse?, data: Data, with options: ResponseOptions) {
        log("🛜 \(Self.self) Response info:")
        log("⬇️ options: \(options)")
        guard let httpResponse = response as? HTTPURLResponse else {
            log("⬇️ description not valid")
            return
        }
        log("⬇️ status code: \(httpResponse.statusCode)")
        log("⬇️ MIME type: \(httpResponse.mimeType ?? "")")
        log("⬇️ Body: \(data.jsonString ?? "")")
        log("⬇️ END Response info")
    }

    func logDecodedResponse<T>(data: T) {
        log("🛜 \(Self.self) Decoded Response:")
        log("📨 description: \(data) \n")
        log("📨 END Decoded Response")
    }
}

private extension URLRequest {
    mutating func addAcceptMIMEType(mime: CoreHTTPMimeType?) {
        guard let value = mime?.rawValue, !value.isEmpty else { return }
        addValue(value, forHTTPHeaderField: CoreHTTP.HeaderKey.accept.rawValue)
    }
}

private extension Data {
    var jsonObject: [String: Any]? {
        (try? JSONSerialization.jsonObject(with: self, options: .allowFragments)).flatMap { $0 as? [String: Any] }
    }
    var jsonString: String? { String(data: self, encoding: .utf8) }
}
