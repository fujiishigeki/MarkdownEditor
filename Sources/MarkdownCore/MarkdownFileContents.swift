import Foundation

/// The editor hides a UTF-8 signature but preserves it on disk.
public struct MarkdownFileContents: Sendable {
    private static let bom: [UInt8] = [0xef, 0xbb, 0xbf]
    public let text: String
    public let hasBOM: Bool

    public init(text: String = "", hasBOM: Bool = false) {
        self.text = text
        self.hasBOM = hasBOM
    }

    public init(data: Data) throws {
        let marked = data.starts(with: Self.bom)
        let bytes = data.dropFirst(marked ? Self.bom.count : 0)
        guard let text = String(validating: bytes, as: UTF8.self) else {
            throw CocoaError(.fileReadInapplicableStringEncoding)
        }
        self.init(text: text, hasBOM: marked)
    }

    public var data: Data {
        var bytes = hasBOM ? Data(Self.bom) : Data()
        bytes.append(contentsOf: text.utf8)
        return bytes
    }
}
