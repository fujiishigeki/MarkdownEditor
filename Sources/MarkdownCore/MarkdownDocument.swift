import Darwin
import Foundation
import Observation

/// Observable state for the document being edited.
///
/// Lives in `MarkdownCore` (no SwiftUI dependency) so opening, saving and
/// dirty-tracking can be unit-tested. The app binds `text` to its editor.
@MainActor
@Observable
public final class MarkdownDocument {
    /// Observation and preview updates must see normalization changes.
    public struct Snapshot: Equatable, Sendable {
        public let text: String

        public static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.text.utf8.elementsEqual(rhs.text.utf8)
        }
    }

    public private(set) var snapshot: Snapshot
    public var text: String {
        get { snapshot.text }
        set { snapshot = Snapshot(text: newValue) }
    }
    public private(set) var fileURL: URL?
    public private(set) var hasUTF8BOM = false
    public var contents: MarkdownFileContents {
        MarkdownFileContents(text: text, hasBOM: hasUTF8BOM)
    }
    private var saved: Snapshot
    @ObservationIgnored private var approvedLinks: LinkState?

    /// A link can be removed and another added without changing the count.
    /// Include the inode change time and refresh it after each write.
    private struct LinkState: Equatable {
        let device: dev_t
        let inode: ino_t
        let links: nlink_t
        let seconds: Int
        let nanoseconds: Int

        init?(_ handle: FileHandle) {
            var info = stat()
            guard fstat(handle.fileDescriptor, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            links = info.st_nlink
            seconds = info.st_ctimespec.tv_sec
            nanoseconds = info.st_ctimespec.tv_nsec
        }
    }

    /// A clean, untitled document (the sample text by default).
    public init(text: String = SampleMarkdown.text) {
        let initial = Snapshot(text: text)
        snapshot = initial
        saved = initial
        self.fileURL = nil
    }

    public var isDirty: Bool { snapshot != saved }

    public var title: String {
        fileURL?.lastPathComponent ?? "Untitled.md"
    }

    public var characterCount: Int { text.count }

    /// Lines as an editor shows them: a final line break ends the last
    /// line rather than starting a new one (like `wc -l` plus an
    /// unterminated last line). `\r\n` counts as one break.
    public var lineCount: Int {
        var count = 0
        var lineHasContent = false
        for character in text {
            if character.isNewline {
                count += 1
                lineHasContent = false
            } else {
                lineHasContent = true
            }
        }
        return lineHasContent ? count + 1 : count
    }

    public var wordCount: Int {
        text.split(whereSeparator: { $0.isWhitespace }).count
    }

    public func newDocument() {
        approvedLinks = nil
        hasUTF8BOM = false
        text = ""
        saved = snapshot
        fileURL = nil
    }

    public func open(from url: URL) throws {
        let file = try MarkdownFileContents(data: Data(contentsOf: url))
        approvedLinks = nil
        hasUTF8BOM = file.hasBOM
        text = file.text
        saved = snapshot
        fileURL = url
    }

    /// Resolve aliases in paths and compare file IDs for hard links.
    public func represents(_ url: URL) -> Bool {
        guard let fileURL else { return false }
        let current = fileURL.resolvingSymlinksInPath()
        let other = url.resolvingSymlinksInPath()
        if current == other { return true }
        let manager = FileManager.default
        guard let a = try? manager.attributesOfItem(atPath: current.path),
              let b = try? manager.attributesOfItem(atPath: other.path),
              let device = a[.systemNumber] as? NSNumber,
              let inode = a[.systemFileNumber] as? NSNumber
        else { return false }
        return device == (b[.systemNumber] as? NSNumber)
            && inode == (b[.systemFileNumber] as? NSNumber)
    }

    public enum SaveError: Error {
        case conflict, multipleLinks
    }

    @discardableResult
    public func save(
        overwrite: Bool = false, preserveLinks: Bool = false
    ) throws -> Bool {
        guard let fileURL else { return false }
        try save(
            to: fileURL, overwrite: overwrite, preserveLinks: preserveLinks
        )
        return true
    }

    public func save(
        to url: URL, overwrite: Bool = false, preserveLinks: Bool = false
    ) throws {
        let destination = url.resolvingSymlinksInPath()
        var options: Data.WritingOptions = .atomic
        if !overwrite {
            if represents(url) {
                // Compare bytes, including normalization-only edits.
                do {
                    let disk = try Data(contentsOf: destination)
                    let original = MarkdownFileContents(
                        text: saved.text, hasBOM: hasUTF8BOM
                    )
                    guard disk == original.data else {
                        throw SaveError.conflict
                    }
                } catch CocoaError.fileReadNoSuchFile {
                    throw SaveError.conflict
                }
            } else {
                options = .withoutOverwriting
            }
        }
        var updatedLinks: LinkState?
        let bytes = contents.data
        let manager = FileManager.default
        if options == .atomic, manager.fileExists(atPath: destination.path),
           let links = try manager.attributesOfItem(
               atPath: destination.path
           )[.referenceCount] as? NSNumber, links.intValue > 1 {
            // Replacing the inode would detach every other hard link.
            let handle = try FileHandle(forUpdating: destination)
            defer { try? handle.close() }
            let state = LinkState(handle)
            if !preserveLinks {
                guard let state, state == approvedLinks, fileURL == url else {
                    approvedLinks = nil
                    throw SaveError.multipleLinks
                }
            }
            let original = try handle.readToEnd() ?? Data()
            func replace(_ data: Data) throws {
                try handle.seek(toOffset: 0)
                try handle.write(contentsOf: data)
                try handle.truncate(atOffset: UInt64(data.count))
                try handle.synchronize()
            }
            do {
                try replace(bytes)
                updatedLinks = LinkState(handle)
            } catch {
                try? replace(original)
                throw error
            }
        } else {
            try bytes.write(to: destination, options: options)
        }
        didSave(text, to: url)
        approvedLinks = updatedLinks
    }

    /// Records that `savedText` was written to `url` by someone else
    /// (e.g. a save panel), without writing the file again. Edits made
    /// since that snapshot stay dirty.
    public func didSave(_ savedText: String, to url: URL) {
        fileURL = url
        approvedLinks = nil
        saved = Snapshot(text: savedText)
    }
}
