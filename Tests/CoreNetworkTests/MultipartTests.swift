@testable import CoreNetwork
import Foundation
import Testing

@Suite("Multipart")
struct MultipartTests {
    @Test("Builds text and file parts between boundaries, then closes")
    func body() {
        var form = Multipart(boundary: "B")
        form.append("Abente y Lago", withName: "stop")
        form.append(fileData: Data("abc".utf8), withName: "photo", fileName: "stop.jpg", mimeType: .jpeg)

        let expected = """
        --B\r
        Content-Disposition: form-data; name="stop"\r
        \r
        Abente y Lago\r
        --B\r
        Content-Disposition: form-data; name="photo"; filename="stop.jpg"\r
        Content-Type: image/jpeg\r
        \r
        abc\r
        --B--\r

        """
        #expect(String(decoding: form.httpBody, as: UTF8.self) == expected)
        #expect(form.contentType == "multipart/form-data; boundary=B")
    }

    @Test("Reading the body doesn't change it, and the length matches it")
    func readingIsStable() {
        var form = Multipart()
        form.append("1", withName: "page")

        let first = form.httpBody
        let second = form.httpBody

        #expect(first == second)
        #expect(form.length == first.count)
    }

    @Test("Copies are independent")
    func valueSemantics() {
        var original = Multipart(boundary: "B")
        let copy = original

        original.append("changed", withName: "field")

        #expect(copy.httpBody == Data("--B--\r\n".utf8))
        #expect(original.httpBody != copy.httpBody)
    }

    @Test("Quotes and line breaks in names are escaped")
    func escapesNames() {
        var form = Multipart(boundary: "B")
        form.append(fileData: Data(), withName: "a\"b", fileName: "c\r\nd.txt")

        let body = String(decoding: form.httpBody, as: UTF8.self)

        #expect(body.contains(#"name="a%22b"; filename="c%0D%0Ad.txt""#))
    }

    @Test("A file from disk keeps its name and gets the MIME type of its extension")
    func fileURL() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).json")
        try Data(#"{"id":1}"#.utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }

        var form = Multipart(boundary: "B")
        try form.append(fileURL: url, withName: "file")

        let body = String(decoding: form.httpBody, as: UTF8.self)
        #expect(body.contains(#"filename="\#(url.lastPathComponent)""#))
        #expect(body.contains("Content-Type: application/json\r\n"))
        #expect(body.contains(#"{"id":1}"#))
    }

    @Test("A file that can't be read throws and adds nothing")
    func missingFile() {
        var form = Multipart(boundary: "B")
        let missing = FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString).png")

        #expect(throws: (any Error).self) {
            try form.append(fileURL: missing, withName: "file")
        }
        #expect(form.httpBody == Data("--B--\r\n".utf8))
    }
}
