import Foundation
import MarkdownCore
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

    let contents: MarkdownFileContents

    init(contents: MarkdownFileContents = .init()) {
        self.contents = contents
    }

    init(configuration: Self.ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw CocoaError(.fileReadUnknown)
        }
        contents = try MarkdownFileContents(data: data)
    }

    func fileWrapper(
        configuration: Self.WriteConfiguration
    ) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: contents.data)
    }
}
