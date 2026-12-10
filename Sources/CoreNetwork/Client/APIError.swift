//
//  ApiError.swift
//
//
//  Created by Marcos A. González Piñeiro on 19/12/2023.
//

import Foundation

/// A failed request: the HTTP status (0 when there was no response), a short code and a message.
public struct ApiError: Error, CustomDebugStringConvertible {

    /// The HTTP status code, or 0 when the failure happened before a response arrived.
    public let statusCode: Int
    /// A short code such as `ERROR-6`; see ``knownError`` for CoreNetwork's own codes.
    public let errorCode: String
    public let message: String
    /// The underlying error, for example a `URLError` or a `DecodingError`.
    public let originalError: Error?

    public init(statusCode: Int = 0, errorCode: String, message: String, originalError: Error? = nil) {
        self.statusCode = statusCode
        self.errorCode = errorCode
        self.message = message
        self.originalError = originalError
    }

    public init(statusCode: Int = 0, apiError: ApiError, originalError: Error? = nil) {
        self.statusCode = statusCode
        self.errorCode = apiError.errorCode
        self.message = apiError.message
        self.originalError = originalError
    }

    public init(statusCode: Int = 0, customError: KnownErrors.ErrorCode, originalError: Error? = nil) {
        self.statusCode = statusCode
        self.errorCode = customError.code
        self.message = customError.message
        self.originalError = originalError
    }

    /// The CoreNetwork error this is, or `nil` for a code that came from elsewhere (for example a
    /// server's error body).
    public var knownError: KnownErrors.ErrorCode? {
        KnownErrors.ErrorCode.allCases.first { $0.code == errorCode }
    }

    var errorCodeNumber: String {
        let numberString = errorCode.components(separatedBy: CharacterSet.decimalDigits.inverted).joined()
        return numberString
    }

    public var debugDescription: String {
    """
        \(Self.self):
        - statusCode: \(statusCode)
        - errorCode: \(errorCode)
        - message: \(message)
        - originalError: \(String(describing: originalError?.localizedDescription))
    """
    }

    private enum CodingKeys: String, CodingKey {
        case errorCode
        case message
    }
}

extension ApiError: Decodable {

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        statusCode = 0
        originalError = nil

        errorCode = try container.decode(String.self, forKey: .errorCode)
        message = try container.decode(String.self, forKey: .message)
    }
}
