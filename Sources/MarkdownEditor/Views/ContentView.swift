import AppKit
import MarkdownCore
import SwiftUI
import UniformTypeIdentifiers

/// One window: split editor / preview. Each window owns its
/// `EditorSession` and publishes it to the menu commands as a focused
/// scene value; this view wires SwiftUI panels and the window to it.
/// There is no toolbar: every action (and shortcut) lives in the menu bar.
struct ContentView: View {
    @State private var session = EditorSession()
    @State private var closeInterceptor: CloseButtonInterceptor?
    /// Parsed preview; `nil` until the first background parse finishes.
    @State private var blocks: [MarkdownBlock]?

    private static let markdownType: UTType = MarkdownFileDocument.markdownType

    private static var helpText: String {
        [
            "Headings: # to ###### or underline with === / ---",
            "Bold: **bold**, italic: *italic*, strikethrough: ~~text~~",
            "Code: `code`, or fence a block with ``` or ~~~",
            "Link: [text](URL), autolink: <URL> or www.example.com",
            "Image: ![alt](path or URL)",
            "Blockquote: start a line with >",
            "Lists: - or 1. (indent to nest), tasks: - [ ] / - [x]",
            "Tables: | column | (separator row second)",
            "Horizontal rule: ---",
            "HTML tags such as <kbd> or <br> work too",
        ].map(Localization.text).joined(separator: "\n")
    }

    /// Bindings to the session's panel flags.
    private func binding<Value>(
        _ keyPath: WritableKeyPath<EditorSession, Value>
    ) -> Binding<Value> {
        Binding(
            get: { session[keyPath: keyPath] },
            // A local `var` holding the same object, so the key-path
            // assignment can mutate its (reference-type) properties.
            set: { var target = session; target[keyPath: keyPath] = $0 }
        )
    }

    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                editorPane
                if session.showPreview {
                    previewPane
                }
            }
            Divider()
            statusBar
        }
        .background(WindowAccessor { window in
            // Defer: the window arrives during a view update.
            Task { attach(to: window) }
        })
        .focusedSceneValue(\.editorSession, session)
        .navigationTitle(session.displayTitle)
        .onChange(of: session.document.isDirty, initial: true) {
            session.window?.isDocumentEdited = session.document.isDirty
        }
        .onChange(of: session.document.fileURL, initial: true) {
            session.window?.representedURL = session.document.fileURL
        }
        .fileImporter(
            isPresented: binding(\.isImporting),
            allowedContentTypes: [Self.markdownType, .plainText]
        ) { result in
            session.handleImport(result)
        }
        .fileExporter(
            isPresented: binding(\.isExporting),
            document: session.exportDocument,
            contentTypes: [Self.markdownType],
            defaultFilename: session.displayTitle
        ) { result in
            session.handleExport(result)
        } onCancellation: {
            session.handleExport(.failure(CocoaError(.userCancelled)))
        }
        .confirmationDialog(
            Localization.format(
                "Do you want to save the changes made to the document "
                    + "“%@”?",
                session.displayTitle
            ),
            isPresented: Binding(
                get: { session.pendingAction != nil },
                set: { if !$0 { session.cancelPendingAction() } }
            ),
            titleVisibility: .visible
        ) {
            Button(Localization.text("Save")) { session.saveAndContinue() }
            Button(Localization.text("Don’t Save"), role: .destructive) {
                session.discardAndContinue()
            }
            Button(Localization.text("Cancel"), role: .cancel) {
                session.cancelPendingAction()
            }
        } message: {
            Text(Localization.text(
                "Your changes will be lost if you don’t save them."
            ))
        }
        .alert(
            session.multipleLinks
                ? Localization.text("This file has multiple hard links.")
                : Localization.format(
                    "“%@” was changed or deleted on disk.",
                    session.displayTitle
                ),
            isPresented: binding(\.hasSaveConflict)
        ) {
            Button(
                session.multipleLinks
                    ? Localization.text("Update All Links")
                    : Localization.text("Overwrite"),
                role: .destructive
            ) {
                DispatchQueue.main.async {
                    session.resolveConflict(.overwrite)
                }
            }
            Button(Localization.text("Save As…")) {
                session.resolveConflict(.saveAs)
            }
            Button(Localization.text("Cancel"), role: .cancel) {
                session.resolveConflict(.cancel)
            }
        } message: {
            Text(session.multipleLinks
                ? Localization.text(
                    "An interrupted write may damage all linked files."
                )
                : Localization.text("Save a copy to keep both versions.")
            )
        }
        .alert(
            Localization.text("Error"),
            isPresented: Binding(
                get: { session.errorMessage != nil },
                set: { if !$0 { session.errorMessage = nil } }
            ),
            presenting: session.errorMessage
        ) { _ in
            Button(Localization.text("OK"), role: .cancel) {}
        } message: { message in
            Text(message)
        }
        .alert(
            Localization.text("How to Write Markdown"),
            isPresented: binding(\.isShowingHelp)
        ) {
            Button(Localization.text("Close"), role: .cancel) {}
        } message: {
            Text(Self.helpText)
        }
    }

    private func attach(to window: NSWindow) {
        guard session.window !== window else { return }
        session.window = window
        session.register()
        let interceptor = CloseButtonInterceptor(session: session)
        interceptor.install(in: window)
        closeInterceptor = interceptor
        window.isDocumentEdited = session.document.isDirty
        window.representedURL = session.document.fileURL
    }

    private var editorPane: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(Localization.text("Editor"))
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding([.top, .horizontal], 10)
            // Plain Markdown in an AttributedString editor; syntax
            // highlighting is painted by `EditorHighlighter`.
            TextEditor(
                text: Binding(
                    get: { session.editorText },
                    set: { session.editorTextDidChange($0) }
                ),
                selection: binding(\.editorSelection)
            )
            .attributedTextFormattingDefinition(EditorAttributes.self)
            .font(.system(.body, design: .monospaced))
            .findNavigator(isPresented: binding(\.isShowingFind))
            .writingToolsBehavior(.complete)
            .padding(12)
        }
        .frame(minWidth: 320, idealWidth: 480)
    }

    private var previewPane: some View {
        ScrollView {
            if let blocks {
                MarkdownPreview(
                    blocks: blocks,
                    baseURL: session.document.fileURL?
                        .deletingLastPathComponent()
                )
                .padding(24)
            }
        }
        .frame(minWidth: 320)
        .task(id: session.revision) {
            await updatePreview(for: session.document.text)
        }
    }

    /// Parses off the main actor so typing never waits for the preview.
    /// A newer edit cancels this task; large documents are debounced.
    private func updatePreview(for text: String) async {
        if text.utf8.count > 50_000 {
            try? await Task.sleep(for: .milliseconds(150))
        }
        guard !Task.isCancelled else { return }
        let parsed = await Self.parse(text)
        guard !Task.isCancelled else { return }
        blocks = parsed
    }

    @concurrent
    private static func parse(_ text: String) async -> [MarkdownBlock] {
        MarkdownParser.parse(text)
    }

    @concurrent
    private static func measure(_ text: String) async -> TextMetrics? {
        try? TextMetrics(text)
    }

    private var statusBar: some View {
        HStack(spacing: 12) {
            Text(session.displayTitle)
            if session.document.isDirty {
                Label(
                    Localization.text("Unsaved"), systemImage: "circle.fill"
                )
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
            Spacer()
            Text(session.caretStatus)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
            if let metrics = session.metrics {
                Text(Localization.format(
                    "%lld words · %lld characters · %lld lines",
                    metrics.words, metrics.characters, metrics.lines
                ))
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .task(id: session.revision) {
            let revision = session.revision
            let text = session.document.text
            if text.utf8.count > 50_000 {
                try? await Task.sleep(for: .milliseconds(150))
            }
            guard !Task.isCancelled else { return }
            let metrics = await Self.measure(text)
            guard !Task.isCancelled else { return }
            if revision == session.revision { session.metrics = metrics }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
    }
}
