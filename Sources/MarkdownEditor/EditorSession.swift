import AppKit
import MarkdownCore
import Observation
import SwiftUI

/// Per-window document and panel state.
///
/// Each `ContentView` (one per window) owns its session and publishes it
/// as a focused scene value, so the menu commands act on the frontmost
/// window's document.
@Observable
final class EditorSession {
    /// An action that would discard unsaved changes, waiting for the user
    /// to choose Save / Don't Save / Cancel.
    enum PendingAction {
        case open
        case close
    }

    var document: MarkdownDocument
    var showPreview = true
    var isImporting = false
    var isExporting = false
    var exportDocument = MarkdownFileDocument()
    var pendingAction: PendingAction?
    var isShowingHelp = false
    /// The editor's selection (`TextEditor(text:selection:)`).
    var selection: TextSelection?
    /// The editor's find / replace bar (`findNavigator`).
    var isShowingFind = false
    var errorMessage: String?

    /// The window showing this session, set by `ContentView`.
    @ObservationIgnored weak var window: NSWindow?
    /// Runs after a save panel finishes saving (Save, then Open / Close).
    @ObservationIgnored private var afterExport: (() -> Void)?

    /// The window / file name; "Untitled.md" is localized.
    var displayTitle: String {
        document.fileURL == nil
            ? Localization.text("Untitled.md") : document.title
    }

    /// "Line 3, Column 5", plus the selected character count, for the
    /// status bar. `nil` before the editor reports a selection.
    var caretStatus: String? {
        guard let selection else { return nil }
        let text = document.text
        let range: Range<String.Index>?
        switch selection.indices {
        case let .selection(single): range = single
        case let .multiSelection(set): range = set.ranges.first
        @unknown default: range = nil
        }
        guard let range, range.upperBound <= text.endIndex,
              let position = TextPosition(of: range.lowerBound, in: text)
        else { return nil }
        var status = Localization.format(
            "Line %lld, Column %lld", position.line, position.column
        )
        if !range.isEmpty {
            status += " · " + Localization.format(
                "%lld characters selected", text[range].count
            )
        }
        return status
    }

    // MARK: Registry (for Quit)

    private static var hasShownSample = false
    private static var registry: [WeakSession] = []

    private struct WeakSession {
        weak var session: EditorSession?
    }

    /// The first window shows the sample document; later ones start
    /// empty.
    init() {
        let text = Self.hasShownSample ? "" : SampleMarkdown.text
        Self.hasShownSample = true
        document = MarkdownDocument(text: text)
    }

    func register() {
        Self.registry.removeAll { $0.session == nil || $0.session === self }
        Self.registry.append(WeakSession(session: self))
    }

    /// Sessions of the open editor windows.
    static var openSessions: [EditorSession] {
        registry.compactMap(\.session).filter { $0.window?.isVisible == true }
    }

    /// Sessions in open windows that have unsaved changes.
    static var dirtySessions: [EditorSession] {
        openSessions.filter { $0.document.isDirty }
    }

    // MARK: Actions

    func open() {
        if document.isDirty {
            pendingAction = .open
        } else {
            isImporting = true
        }
    }

    /// Closes the window, asking first if there are unsaved changes.
    /// Used by File > Close, the window's close button and Close All.
    func requestClose() {
        guard let window else { return }
        if document.isDirty {
            window.makeKeyAndOrderFront(nil)
            pendingAction = .close
        } else {
            window.close()
        }
    }

    func save() {
        save(then: nil)
    }

    func startExport() {
        startExport(then: nil)
    }

    func togglePreview() {
        showPreview.toggle()
    }

    /// "Save" in the unsaved-changes dialog.
    func saveAndContinue() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        save { [weak self] in self?.perform(action, afterSave: true) }
    }

    /// "Don't Save" in the unsaved-changes dialog.
    func discardAndContinue() {
        guard let action = pendingAction else { return }
        pendingAction = nil
        perform(action)
    }

    func cancelPendingAction() {
        pendingAction = nil
    }

    private func perform(_ action: PendingAction, afterSave: Bool = false) {
        // Let the dialog finish dismissing before presenting a panel or
        // closing the window.
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            if afterSave && document.isDirty {
                pendingAction = action
                return
            }
            switch action {
            case .open: isImporting = true
            case .close: window?.close()
            }
        }
    }

    private func save(then continuation: (() -> Void)?) {
        do {
            if try document.save() {
                continuation?()
            } else {
                startExport(then: continuation)
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func startExport(then continuation: (() -> Void)?) {
        exportDocument = MarkdownFileDocument(text: document.text)
        afterExport = continuation
        isExporting = true
    }

    // MARK: Panel results

    func handleImport(_ result: Result<URL, Error>) {
        switch result {
        case let .success(url):
            do {
                try document.open(from: url)
            } catch {
                errorMessage = error.localizedDescription
            }
        case let .failure(error):
            errorMessage = error.localizedDescription
        }
    }

    func handleExport(_ result: Result<URL, Error>) {
        let continuation = afterExport
        afterExport = nil
        switch result {
        case let .success(url):
            // The exporter already wrote the file; only record it.
            document.didSave(exportDocument.text, to: url)
            continuation?()
        case let .failure(error):
            if (error as? CocoaError)?.code != .userCancelled {
                errorMessage = error.localizedDescription
            }
        }
    }
}
