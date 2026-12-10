//
//  EmptyResponse.swift
//
//
//  Created by Marcos A. González Piñeiro on 10/12/2026.
//

import Foundation

/// The response model for requests whose answer has no body you need, such as `204 No Content`.
///
/// ```swift
/// _ = try await apiClient.asyncRequest(endpoint: FavoritesEndpoint.delete(id: 7), responseModel: EmptyResponse.self)
/// ```
///
/// The status code is still checked against ``ResponseOptions/successStatusCodeRange``. The body and
/// its MIME type are ignored, so an empty body succeeds.
public struct EmptyResponse: Decodable, Equatable, Sendable {
    public init() {}

    /// Accepts any content.
    public init(from decoder: any Decoder) throws {}
}
