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
/// The client holds only immutable, `Sendable` state, so one instance can be shared freely.
/// Async requests run off the caller's actor (`@concurrent`), so decoding never blocks it.
///
/// With an ``interceptor``, every attempt is adapted first and a failed attempt can be retried; see
/// ``RequestInterceptor``.
///
/// In debug builds the client logs every request, response and error with `debugPrint`. Release
/// builds log nothing: responses can carry personal data, such as a rider's position.
public final class ApiClient: ApiClientProtocol, Sendable {

    public let session: Session
    /// Adapts each attempt and decides whether to retry a failed one.
    public let interceptor: (any RequestInterceptor & Sendable)?

    public init(session: Session = SessionImpl.shared, interceptor: (any RequestInterceptor & Sendable)? = nil) {
        self.session = session
        self.interceptor = interceptor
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
        let request = try loggingFailure { try makeRequest(endpoint: endpoint, options: requestOptions) }
        let state = RequestAdapterState(session: session)
        var retryCount = 0

        while true {
            let attempt = try await loggingFailure { try await adapt(request, state: state) }

            let failure: ApiError
            do {
                let (data, response) = try await session.data(for: attempt)
                return try handle(data: data, response: response, options: responseOptions)
            } catch {
                failure = Self.apiError(from: error)
                logError(failure)
            }

            guard !Task.isCancelled else { throw failure }
            let retryState = RequestRetryState(requestID: state.requestID, session: session, retryCount: retryCount)
            switch await retryDecision(for: attempt, state: retryState, dueTo: failure) {
            case .retry:
                log("🔁 Retrying")
            case .retryWithDelay(let delay):
                log("🔁 Retrying in \(delay) s")
                do {
                    try await Task.sleep(for: .seconds(max(0, delay)))
                } catch {
                    throw ApiError(customError: .unknown, originalError: error)
                }
            case .doNotRetry:
                throw failure
            case .doNotRetryWithError(let error):
                throw Self.apiError(from: error)
            }
            retryCount += 1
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
            let apiError = Self.apiError(from: error)
            logError(apiError)
            return Fail(error: apiError).eraseToAnyPublisher()
        }

        return attemptPublisher(
            request,
            state: RequestAdapterState(session: session),
            retryCount: 0,
            options: responseOptions
        )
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

// MARK: - Interceptor

private extension ApiClient {
    /// The request to send for one attempt: `request` as the interceptor adapts it.
    func adapt(_ request: URLRequest, state: RequestAdapterState) async throws -> URLRequest {
        guard let interceptor else { return request }
        do {
            return try await withCheckedThrowingContinuation { continuation in
                interceptor.adapt(request, using: state) { continuation.resume(with: $0) }
            }
        } catch {
            throw Self.apiError(from: error)
        }
    }

    /// Asks the interceptor whether to retry a failed attempt. Without one, never retries.
    func retryDecision(for request: URLRequest, state: RequestRetryState, dueTo error: ApiError) async -> RetryResult {
        guard let interceptor else { return .doNotRetry }
        return await withCheckedContinuation { continuation in
            interceptor.retry(request, using: state, dueTo: error) { continuation.resume(returning: $0) }
        }
    }

    /// One attempt, followed by as many retries as the interceptor asks for.
    func attemptPublisher<T: Decodable>(
        _ request: URLRequest,
        state: RequestAdapterState,
        retryCount: Int,
        options: ResponseOptions
    ) -> AnyPublisher<T, ApiError> {
        adaptPublisher(request, state: state)
            .flatMap { [self] attempt -> AnyPublisher<T, ApiError> in
                session.dataTaskPublisher(for: attempt)
                    .tryMap { [self] output -> T in
                        try handle(data: output.data, response: output.response, options: options)
                    }
                    .mapError(Self.apiError(from:))
                    .catch { [self] failure -> AnyPublisher<T, ApiError> in
                        logError(failure)
                        let retryState = RequestRetryState(
                            requestID: state.requestID,
                            session: session,
                            retryCount: retryCount
                        )
                        return retryPublisher(for: attempt, state: retryState, dueTo: failure)
                            .flatMap { [self] decision -> AnyPublisher<T, ApiError> in
                                switch decision {
                                case .retry:
                                    log("🔁 Retrying")
                                    return attemptPublisher(request, state: state, retryCount: retryCount + 1, options: options)
                                case .retryWithDelay(let delay):
                                    log("🔁 Retrying in \(delay) s")
                                    return Just(())
                                        .delay(for: .seconds(max(0, delay)), scheduler: DispatchQueue.global())
                                        .setFailureType(to: ApiError.self)
                                        .flatMap { [self] in attemptPublisher(request, state: state, retryCount: retryCount + 1, options: options) }
                                        .eraseToAnyPublisher()
                                case .doNotRetry:
                                    return Fail(error: failure).eraseToAnyPublisher()
                                case .doNotRetryWithError(let error):
                                    return Fail(error: Self.apiError(from: error)).eraseToAnyPublisher()
                                }
                            }
                            .eraseToAnyPublisher()
                    }
                    .eraseToAnyPublisher()
            }
            .eraseToAnyPublisher()
    }

    func adaptPublisher(_ request: URLRequest, state: RequestAdapterState) -> AnyPublisher<URLRequest, ApiError> {
        guard let interceptor else {
            return Just(request).setFailureType(to: ApiError.self).eraseToAnyPublisher()
        }
        return Deferred {
            Future { promise in
                interceptor.adapt(request, using: state) { promise($0.mapError(Self.apiError(from:))) }
            }
        }
        .handleEvents(receiveCompletion: { [self] completion in
            if case .failure(let error) = completion { logError(error) }
        })
        .eraseToAnyPublisher()
    }

    func retryPublisher(
        for request: URLRequest,
        state: RequestRetryState,
        dueTo error: ApiError
    ) -> AnyPublisher<RetryResult, ApiError> {
        guard let interceptor else {
            return Just(.doNotRetry).setFailureType(to: ApiError.self).eraseToAnyPublisher()
        }
        return Deferred {
            Future { promise in
                interceptor.retry(request, using: state, dueTo: error) { promise(.success($0)) }
            }
        }
        .eraseToAnyPublisher()
    }
}

// MARK: - Building and handling

private extension ApiClient {
    static func apiError(from error: Error) -> ApiError {
        error as? ApiError ?? ApiError(customError: .unknown, originalError: error)
    }

    /// Runs `work`, logging and rethrowing its failure as an ``ApiError``.
    func loggingFailure<R>(_ work: () throws -> R) throws -> R {
        do {
            return try work()
        } catch {
            let apiError = Self.apiError(from: error)
            logError(apiError)
            throw apiError
        }
    }

    func loggingFailure<R>(_ work: () async throws -> R) async throws -> R {
        do {
            return try await work()
        } catch {
            let apiError = Self.apiError(from: error)
            logError(apiError)
            throw apiError
        }
    }

    func makeRequest(endpoint: EndpointProvider, options: RequestOptions) throws -> URLRequest {
        var request = try endpoint.asURLRequest(encoder: options.encoder)
        update(request: &request, options: options)
        logRequest(request: request, with: options)
        return request
    }

    func handle<T: Decodable>(data: Data, response: URLResponse, options: ResponseOptions) throws -> T {
        logResponse(response: response, data: data, with: options)
        try validate(response: response, statusCodes: options.successStatusCodeRange)

        // `EmptyResponse` ignores the body, so its MIME type doesn't matter.
        if let empty = EmptyResponse() as? T {
            return empty
        }

        try validate(response: response, mimeTypes: options.mimeTypes)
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
