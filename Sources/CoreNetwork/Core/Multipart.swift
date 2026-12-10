//
//  Multipart.swift
//
//
//  Created by Marcos A. González Piñeiro on 08/01/2024.
//

import Foundation
import UniformTypeIdentifiers

/// A `multipart/form-data` body.
///
/// Build it with the `append` methods and return it from ``EndpointProvider/multipart``. The client
/// sends ``httpBody`` and sets the `Content-Type` (with the boundary) and `Content-Length` headers.
///
/// ```swift
/// var form = Multipart()
/// form.append("Abente y Lago", withName: "stop")
/// form.append(fileData: photo, withName: "photo", fileName: "stop.jpg", mimeType: .jpeg)
/// ```
///
/// `Multipart` is a value: copies are independent, and reading ``httpBody`` doesn't change it.
public struct Multipart: Sendable {

    /// The string that separates the parts.
    public let boundary: String

    /// The parts added so far, without the closing boundary.
    private var parts = Data()

    private static let separator = "\r\n"

    public init(boundary: String = UUID().uuidString) {
        self.boundary = boundary
    }

    /// The `Content-Type` header value: `multipart/form-data; boundary=…`.
    public var contentType: String {
        "\(CoreHTTPMimeType.multipart.rawValue); boundary=\(boundary)"
    }

    /// The complete body: every part, then the closing boundary.
    public var httpBody: Data {
        parts + Data("--\(boundary)--\(Self.separator)".utf8)
    }

    /// The size of ``httpBody`` in bytes.
    public var length: Int {
        httpBody.count
    }

    /// Adds a text field.
    public mutating func append(_ value: String, withName name: String) {
        appendPart(name: name, fileName: nil, contentType: nil, content: Data(value.utf8))
    }

    /// Adds a file from memory.
    public mutating func append(
        fileData: Data,
        withName name: String,
        fileName: String? = nil,
        mimeType: CoreHTTPMimeType? = nil
    ) {
        appendPart(name: name, fileName: fileName, contentType: mimeType?.rawValue, content: fileData)
    }

    /// Adds a file from disk. The file name is the URL's last path component, and the MIME type
    /// comes from its extension (`application/octet-stream` if unknown).
    ///
    /// - Throws: The error from reading the file.
    public mutating func append(fileURL: URL, withName name: String) throws {
        let fileData = try Data(contentsOf: fileURL)
        appendPart(
            name: name,
            fileName: fileURL.lastPathComponent,
            contentType: Self.mimeType(forPathExtension: fileURL.pathExtension),
            content: fileData
        )
    }
}

private extension Multipart {
    mutating func appendPart(name: String, fileName: String?, contentType: String?, content: Data) {
        var disposition = "form-data; name=\"\(Self.quoted(name))\""
        if let fileName {
            disposition += "; filename=\"\(Self.quoted(fileName))\""
        }

        var head = "--\(boundary)\(Self.separator)"
        head += "\(CoreHTTPHeaderKey.contentDisposition.rawValue): \(disposition)\(Self.separator)"
        if let contentType {
            head += "\(CoreHTTPHeaderKey.contentType.rawValue): \(contentType)\(Self.separator)"
        }
        head += Self.separator

        parts.append(Data(head.utf8))
        parts.append(content)
        parts.append(Data(Self.separator.utf8))
    }

    /// Escapes a name for a quoted header parameter, as browsers do for form data.
    static func quoted(_ value: String) -> String {
        value
            .replacingOccurrences(of: "\"", with: "%22")
            .replacingOccurrences(of: "\r", with: "%0D")
            .replacingOccurrences(of: "\n", with: "%0A")
    }

    static func mimeType(forPathExtension pathExtension: String) -> String {
        UTType(filenameExtension: pathExtension)?.preferredMIMEType ?? CoreHTTPMimeType.anyBinary.rawValue
    }
}
