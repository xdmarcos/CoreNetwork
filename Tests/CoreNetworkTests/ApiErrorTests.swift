@testable import CoreNetwork
import Foundation
import Testing

@Suite("ApiError")
struct ApiErrorTests {
    @Test("Each known error round-trips through its short code", arguments: KnownErrors.ErrorCode.allCases)
    func knownErrors(code: KnownErrors.ErrorCode) {
        let error = ApiError(statusCode: 500, customError: code)

        #expect(error.knownError == code)
        #expect(error.errorCode == code.code)
        #expect(error.message == code.message)
        #expect(error.statusCode == 500)
    }

    @Test("A code from elsewhere is not a known error")
    func foreignCode() {
        let error = ApiError(errorCode: "SERVER-42", message: "Stop closed")

        #expect(error.knownError == nil)
        #expect(error.errorCode == "SERVER-42")
    }

    @Test("Short codes are unique")
    func uniqueCodes() {
        let codes = KnownErrors.ErrorCode.allCases.map(\.code)
        #expect(Set(codes).count == codes.count)
    }

    @Test("Decodes a server's error body")
    func decoding() throws {
        let error = try JSONDecoder().decode(ApiError.self, from: Data(#"{"errorCode":"SERVER-42","message":"Stop closed"}"#.utf8))

        #expect(error.errorCode == "SERVER-42")
        #expect(error.message == "Stop closed")
        #expect(error.statusCode == 0)
        #expect(error.originalError == nil)
    }

    @Test("The debug description lists every field")
    func debugDescription() {
        let error = ApiError(statusCode: 429, customError: .statusCodeNotAllowed)

        #expect(error.debugDescription.contains("statusCode: 429"))
        #expect(error.debugDescription.contains("errorCode: ERROR-6"))
    }
}
