import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// `FileDocument` adapter for `fileImporter` / `fileExporter`, so opening and
/// saving `.md` files uses the standard macOS panels.
struct MarkdownFileDocument: FileDocument {
    static var markdownType: UTType {
        UTType(filenameExtension: "md") ?? .plainText
    }

    static var readableContentTypes: [UTType] {
        [markdownType, .plainText]
    }

    var text: String

    init(text: String = "") {
        self.text = text
    }

    init(configuration: Self.ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let text = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadUnknown)
        }
        self.text = text
    }

    func fileWrapper(
        configuration: Self.WriteConfiguration
    ) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: Data(text.utf8))
    }
}
