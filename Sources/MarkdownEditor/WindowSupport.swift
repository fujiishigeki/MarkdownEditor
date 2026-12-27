import AppKit
import SwiftUI

extension FocusedValues {
    /// The session of the key window, for the menu commands.
    @Entry var editorSession: EditorSession?
}

/// Hands the hosting `NSWindow` to `onWindow` once the view is in one.
struct WindowAccessor: NSViewRepresentable {
    let onWindow: (NSWindow) -> Void

    func makeNSView(context: Context) -> NSView {
        AccessorView(onWindow: onWindow)
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class AccessorView: NSView {
        let onWindow: (NSWindow) -> Void

        init(onWindow: @escaping (NSWindow) -> Void) {
            self.onWindow = onWindow
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if let window { onWindow(window) }
        }
    }
}

/// Routes the window's close button through `EditorSession.requestClose`
/// so unsaved changes are confirmed. SwiftUI offers no way to veto a
/// close, and replacing the window delegate would fight SwiftUI, so only
/// the button's target/action is redirected.
final class CloseButtonInterceptor: NSObject {
    private weak var session: EditorSession?

    init(session: EditorSession) {
        self.session = session
    }

    func install(in window: NSWindow) {
        guard let button = window.standardWindowButton(.closeButton) else {
            return
        }
        button.target = self
        button.action = #selector(closeClicked(_:))
    }

    @objc private func closeClicked(_ sender: Any?) {
        session?.requestClose()
    }
}

/// Confirms quitting while any window has unsaved changes, and tidies
/// the main menu's separators.
final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        MenuSeparatorTidier.start()
    }

    func applicationShouldTerminate(_ sender: NSApplication)
        -> NSApplication.TerminateReply
    {
        let dirty = EditorSession.dirtySessions
        guard !dirty.isEmpty else { return .terminateNow }
        let alert = NSAlert()
        alert.alertStyle = .warning
        if dirty.count == 1 {
            alert.messageText = Localization.format(
                "“%@” has unsaved changes. Quit anyway?",
                dirty[0].displayTitle
            )
        } else {
            alert.messageText = Localization.format(
                "%lld documents have unsaved changes. Quit anyway?",
                dirty.count
            )
        }
        alert.informativeText = Localization.text(
            "Your changes will be lost if you quit without saving."
        )
        alert.addButton(withTitle: Localization.text("Cancel"))
        alert.addButton(withTitle: Localization.text("Quit Anyway"))
            .hasDestructiveAction = true
        return alert.runModal() == .alertSecondButtonReturn
            ? .terminateNow : .terminateCancel
    }
}

/// Hides separators that SwiftUI leaves next to empty command groups
/// (leading, trailing or doubled) in the main menu. SwiftUI rebuilds
/// menus as state changes, so this reruns whenever items are added.
enum MenuSeparatorTidier {
    private static var isScheduled = false
    private static var observer: NSObjectProtocol?

    static func start() {
        observer = NotificationCenter.default.addObserver(
            forName: NSMenu.didAddItemNotification, object: nil,
            queue: .main
        ) { _ in
            MainActor.assumeIsolated { schedule() }
        }
        schedule()
    }

    private static func schedule() {
        guard !isScheduled else { return }
        isScheduled = true
        DispatchQueue.main.async {
            isScheduled = false
            for item in NSApp.mainMenu?.items ?? [] {
                if let menu = item.submenu { tidy(menu) }
            }
        }
    }

    static func tidy(_ menu: NSMenu) {
        var previousVisible: NSMenuItem?
        for item in menu.items {
            if item.isSeparatorItem {
                item.isHidden = previousVisible == nil
                    || previousVisible?.isSeparatorItem == true
            } else {
                item.submenu.map(tidy)
            }
            if !item.isHidden { previousVisible = item }
        }
        // A separator left at the end.
        if let last = menu.items.last(where: { !$0.isHidden }),
           last.isSeparatorItem {
            last.isHidden = true
        }
    }
}
