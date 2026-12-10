//
//  ApiClientProtocol.swift
//
//
//  Created by Marcos A. González Piñeiro on 19/12/2023.
//

import Combine
import Foundation

/// Sends requests with async/await or Combine. Clients are shared across concurrency domains.
public protocol ApiClientProtocol: Sendable {
    var session: Session { get }

    func asyncRequest<T: Decodable>(endpoint: EndpointProvider, responseModel: T.Type) async throws -> sending T
    func asyncRequest<T: Decodable>(
        endpoint: EndpointProvider,
        responseModel: T.Type,
        requestOptions: RequestOptions,
        responseOptions: ResponseOptions
    ) async throws -> sending T

    func combineRequest<T: Decodable>(endpoint: EndpointProvider, responseModel: T.Type) -> AnyPublisher<T, ApiError>
    func combineRequest<T: Decodable>(
        endpoint: EndpointProvider,
        responseModel: T.Type,
        requestOptions: RequestOptions,
        responseOptions: ResponseOptions
    ) -> AnyPublisher<T, ApiError>
}
