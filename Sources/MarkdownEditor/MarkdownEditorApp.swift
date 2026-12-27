import AppKit
import SwiftUI

@main
struct MarkdownEditorApp: App {
    @NSApplicationDelegateAdaptor private var appDelegate: AppDelegate

    var body: some Scene {
        WindowGroup("Markdown Editor", id: "editor") {
            ContentView()
        }
        // Size new windows to the screen (up to 1200 × 860 points).
        .defaultWindowPlacement { _, context in
            let screen = context.defaultDisplay.visibleRect.size
            return WindowPlacement(size: CGSize(
                width: min(1200, screen.width * 0.85),
                height: min(860, screen.height * 0.85)
            ))
        }
        // Documents are not restored, so restoring their (empty)
        // windows would only get in the way.
        .restorationBehavior(.disabled)
        .commands {
            EditorCommands()
        }
    }
}

/// The menu bar. Document commands act on the key window's session
/// (published by `ContentView` as a focused scene value) and are disabled
/// when no editor window is focused.
private struct EditorCommands: Commands {
    @AppStorage("loadRemoteImages") private var loadRemote = false
    @FocusedValue(\.editorSession) private var session
    @Environment(\.openWindow) private var openWindow

    var body: some Commands {
        // File. Replacing `.saveItem` also removes SwiftUI's own Close /
        // Close All, which would bypass the unsaved-changes check.
        CommandGroup(replacing: .newItem) {
            Button(
                Localization.text("New"), systemImage: "square.and.pencil"
            ) {
                openWindow(id: "editor")
            }
            .keyboardShortcut("n")

            Button(Localization.text("Open…"), systemImage: "folder") {
                session?.open()
            }
            .keyboardShortcut("o")
            .disabled(session == nil)
        }
        CommandGroup(replacing: .saveItem) {
            Button(
                Localization.text("Save"),
                systemImage: "square.and.arrow.down"
            ) {
                session?.save()
            }
            .keyboardShortcut("s")
            .disabled(session == nil)

            Button(
                Localization.text("Save As…"),
                systemImage: "square.and.arrow.down.on.square"
            ) {
                session?.startExport()
            }
            .keyboardShortcut("s", modifiers: [.command, .shift])
            .disabled(session == nil)

            Divider()

            Button(Localization.text("Close"), systemImage: "xmark") {
                if let session {
                    session.requestClose()
                } else {
                    NSApp.keyWindow?.performClose(nil)
                }
            }
            .keyboardShortcut("w")

            Button(
                Localization.text("Close All"), systemImage: "xmark.square"
            ) {
                closeAllWindows()
            }
            .keyboardShortcut("w", modifiers: [.command, .option])
        }

        // Edit
        CommandGroup(replacing: .undoRedo) {
            Button(
                Localization.text("Undo"),
                systemImage: "arrow.uturn.backward"
            ) {
                NSApp.sendAction(Selector(("undo:")), to: nil, from: nil)
            }
            .keyboardShortcut("z")

            Button(
                Localization.text("Redo"),
                systemImage: "arrow.uturn.forward"
            ) {
                NSApp.sendAction(Selector(("redo:")), to: nil, from: nil)
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(replacing: .pasteboard) {
            textAction("Cut", "scissors", #selector(NSText.cut(_:)))
                .keyboardShortcut("x")
            textAction(
                "Copy", "document.on.document", #selector(NSText.copy(_:))
            )
            .keyboardShortcut("c")
            textAction(
                "Paste", "document.on.clipboard",
                #selector(NSText.paste(_:))
            )
            .keyboardShortcut("v")

            Divider()

            textAction("Delete", "trash", #selector(NSText.delete(_:)))
            textAction(
                "Select All", "checkmark.circle",
                #selector(NSText.selectAll(_:))
            )
            .keyboardShortcut("a")
        }
        CommandGroup(replacing: .textEditing) {
            // The editor's find / replace bar (`findNavigator`, macOS 26).
            Button(
                Localization.text("Find…"), systemImage: "magnifyingglass"
            ) {
                session?.isShowingFind = true
            }
            .keyboardShortcut("f")
            .disabled(session == nil)
        }

        // View. There is no toolbar or sidebar: these items take the
        // sidebar group's place, which also drops SwiftUI's (unlocalized)
        // Toggle Sidebar and its separator.
        CommandGroup(replacing: .sidebar) {
            Toggle(isOn: $loadRemote) {
                Label(
                    Localization.text("Load Remote Images"),
                    systemImage: "photo.on.rectangle"
                )
            }
            let showsPreview = session?.showPreview ?? true
            Button(
                Localization.text(
                    showsPreview ? "Hide Preview" : "Show Preview"
                ),
                systemImage: showsPreview ? "eye.slash" : "eye"
            ) {
                session?.togglePreview()
            }
            .keyboardShortcut("p", modifiers: [.command, .shift])
            .disabled(session == nil)

            Divider()

            Button(
                Localization.text("Enter Full Screen"),
                systemImage: "arrow.up.left.and.arrow.down.right"
            ) {
                NSApp.sendAction(
                    #selector(NSWindow.toggleFullScreen(_:)),
                    to: nil, from: nil
                )
            }
            .keyboardShortcut("f", modifiers: [.command, .control])
        }
        // App menu and Help (the Window menu is the system default).
        CommandGroup(replacing: .appInfo) {
            Button(
                Localization.text("About Markdown Editor"),
                systemImage: "info.circle"
            ) {
                NSApp.orderFrontStandardAboutPanel(nil)
            }
        }
        CommandGroup(replacing: .help) {
            Button(
                Localization.text("How to Write Markdown"),
                systemImage: "questionmark.circle"
            ) {
                session?.isShowingHelp = true
            }
            .keyboardShortcut("?")
            .disabled(session == nil)
        }
    }

    /// A first-responder text action (cut, copy, …) for the Edit menu.
    private func textAction(
        _ title: String, _ symbol: String, _ action: Selector
    ) -> some View {
        Button(Localization.text(title), systemImage: symbol) {
            NSApp.sendAction(action, to: nil, from: nil)
        }
    }

    /// Closes every window; editor windows with unsaved changes ask first.
    private func closeAllWindows() {
        DocumentReview.start { approved in
            guard approved else { return }
            let sessions = EditorSession.openSessions
            let editors = sessions.compactMap(\.window)
            for window in NSApp.windows
            where window.isVisible && !editors.contains(window) {
                window.performClose(nil)
            }
            for session in sessions {
                session.requestClose(discardApproved: true)
            }
        }
    }
}
