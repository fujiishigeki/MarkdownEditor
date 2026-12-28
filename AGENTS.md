# Markdown Editor

A SwiftUI macOS app (Markdown viewer + editor) built with Swift Package
Manager. No `.xcodeproj`, no external dependencies. Licensed under the
MIT License (`LICENSE`).

- macOS 27 only (`swift-tools-version: 6.4`, `.macOS(.v27)`). Use
  APIs newer than macOS 14 freely, but check them in the SDK's
  `SwiftUI.swiftinterface` before relying on them. Do not lower the
  target without updating `README.md` and re-checking 27-only APIs
  (e.g. `findNavigator` and the `AttributedString` `TextEditor` are
  macOS 26+, `defaultWindowPlacement` macOS 15+).
- Besides the standard SwiftPM layout, scripts live in `scripts/`
  and all generated output (app bundle, disk image) in `build/`, so
  the root holds only sources, one ignore rule covers the output,
  and `rm -rf build` cleans it.

## Coding and Commit Guidelines

- Keep every line at most 79 characters. Exception: the verbatim spec
  fixtures in `Tests/MarkdownCoreTests/Resources/`.
- Follow PEP 8 for Python code.
- The UI is localized in English and Japanese. Code identifiers and
  comments are English.
- Write Git commit messages in English.

## GitHub Operations

- Always use the local `gh` CLI for GitHub operations, including
  creating or reviewing pull requests, retrieving diffs, and viewing
  issues.
- Use only local `git` and `gh` commands for these workflows. Do not
  use web integrations or external connectors.
- Write pull request titles in English.

## Development

- Verified commands (Xcode 27.3 / Swift 6.4.4): `swift build`,
  `swift test`, `swift run MarkdownEditor`. There is no lint,
  formatter, or CI configured — do not invent one.
- `scripts/build-app.sh` builds a release
  `build/Markdown Editor.app`, replacing the existing one; run it
  with `open "build/Markdown Editor.app"`. `scripts/release.sh`
  runs it, then signs (Developer ID, hardened runtime), builds
  `build/MarkdownEditor-<version>.dmg`, and notarizes and staples it
  (`SKIP_NOTARIZE=1` signs only). Signing must stay the last change
  to the bundle. The application menu (app name / About / Quit)
  only appears in the bundle: a raw `swift run` binary
  has no `Info.plist`, so AppKit omits it.
- App icon source is `Assets/AppIcon.svg`; `scripts/build-app.sh`
  renders it with `rsvg-convert` and packs it with `iconutil` into
  `Contents/Resources/AppIcon.icns` (`CFBundleIconFile` = `AppIcon`).
  Without those tools the bundle is still built, but iconless.
- Edit sources under `Sources/` and `Tests/`. `.build/` and
  `build/` are generated output; do not edit or commit them.
- To check preview layout without the GUI, copy
  `MarkdownPreview.swift` into a scratch package depending on
  `MarkdownCore` and render it with `ImageRenderer`. Gotcha:
  `ImageRenderer` draws `ScrollView` contents blank and AppKit
  controls (e.g. `Link`) as a placeholder, so swap those out in the
  copy before judging the result.

## Architecture

- `MarkdownCore` is a SwiftUI-free library (parser, AST, HTML
  renderer, `MarkdownDocument` state, `TextPosition`) so it can be
  unit-tested; `MarkdownEditor` is the executable with all SwiftUI
  views. Keep parsing and document logic in `MarkdownCore`, not in
  views.
- The app target uses `.defaultIsolation(MainActor.self)`: do not add
  `@MainActor` by hand. Work that must leave the main actor is marked
  `@concurrent` (the preview is parsed that way in `ContentView`,
  cancelled by `.task(id:)` on each edit). `MarkdownCore` stays
  nonisolated and `Sendable`.
- The editor is `TextEditor(text: Binding<AttributedString>,
  selection:)` holding plain Markdown (`EditorAttributes`, an empty
  `attributedTextFormattingDefinition`, strips pasted formatting).
  Syntax colors come from `MarkdownHighlighter` (core, line-based,
  linear) and are drawn by `EditorHighlighter` as TextKit 2 rendering
  attributes for the visible text only. Do not write styles into the
  binding (SwiftUI then replaces the text: IME input is committed
  mid-composition and Undo breaks) or into the text storage (every
  keystroke converts them all back, ~0.5 s at 200 KB); store the
  binding's value unchanged. `invalidateRenderingAttributes` alone
  does not redraw — set the attributes directly. Such behavior can be
  checked without the GUI by hosting the view in an offscreen
  `NSWindow` and driving its `NSTextView` (`insertText`,
  `setMarkedText`, `undoManager`, `cacheDisplay` for screenshots).
- One `@Observable EditorSession` per window, owned by that window's
  `ContentView` and published with `.focusedSceneValue`; the menus
  read it via `@FocusedValue(\.editorSession)` and are disabled when
  it is nil. "New" opens a new window (only the first window shows the
  sample).
- Actions that would lose edits (Open, Close, the close button, Close
  All, Quit) go through the session's Save / Don't Save / Cancel flow:
  the close button is redirected by `CloseButtonInterceptor` (SwiftUI
  cannot veto a close; do not replace the window delegate), and Quit
  by `AppDelegate.applicationShouldTerminate`. Close windows with
  `EditorSession.requestClose()`, never `NSWindow.close()` directly.
- Menus are defined in `EditorCommands` (`.commands` in
  `MarkdownEditorApp`, as `CommandGroup`s). There is
  no toolbar — all actions and shortcuts live in the menu bar only.
  Items carry SF Symbols (shown in menus on macOS 26+). Replace, don't
  append to, SwiftUI's groups: `.saveItem` (its own Close / Close All
  skip the unsaved-changes check), `.sidebar` (an unlocalized Toggle
  Sidebar), `.help` (an empty Help item). `MenuSeparatorTidier` hides
  the separators SwiftUI leaves around empty groups. To inspect the
  real menu bar, temporarily dump `NSApp.mainMenu` (titles,
  `isHidden`, `isAlternate`) from the `.app` — hidden alternates such
  as the fn-key Dictation / Emoji items are normal.
  First-responder actions use `#selector(NSText.cut(_:))` etc. for
  cut/copy/paste/delete/selectAll, but string `Selector(("undo:"))`
  for undo/redo — macOS 27's headers do not declare `undo:`/`redo:`.
- `MarkdownFileDocument` conforms to `FileDocument` and uses
  `ReadConfiguration` / `WriteConfiguration` (not `ReadingOptions`).
  The newer `Document` protocol is macOS 27-only and has different
  reader/writer semantics — check `fileImporter`/`fileExporter`
  overloads before migrating.
- Keep English and Japanese UI strings in sync in the `en.lproj` and
  `ja.lproj` directories under `Sources/MarkdownEditor/Resources/`.
  Keys are the English text; use
  `Localization.text` for labels and `Localization.format` for
  `%@` / `%lld` strings — never bare SwiftUI string literals, which
  would miss the SwiftPM resource bundle under `swift run`.
  `LocalizationTests` checks that the tables match each other and the
  source keys. AppKit localizes its own menu items (Hide, Quit,
  Window, …) only in the `.app` bundle. The sample document and the
  core's "Untitled.md" are not localized (use
  `EditorSession.displayTitle` for display).
- If settings are ever persisted (e.g. `@AppStorage`), preserve
  existing keys and stored identifiers when changing labels so users
  retain their settings.

## Markdown Parser

- Hand-rolled (no library); implements CommonMark 0.31.2 plus GFM
  extensions (tables, strikethrough, task lists, extended autolinks)
  behind `MarkdownParser.Options`. Adding syntax requires parser +
  `MarkdownPreview` rendering + tests together.
- `SpecConformanceTests` must keep passing all 652 spec examples
  (strict `.commonMark` mode) and the GFM examples (`.gfm` mode); it
  compares against `MarkdownHTMLRenderer`, which must keep the
  reference HTML format.
- The parser must stay linear-time and must not recurse on input
  size: `testPathologicalInputsAreFast` covers cmark's pathological
  cases. Inline nodes are torn down iteratively and nesting is capped.
- SwiftUI cannot render HTML: `HTMLTag` / `HTMLText` (in
  `MarkdownCore`) tokenize it, and `InlineRenderer.applyTag` in
  `MarkdownPreview.swift` maps tags to text styles. Support a new tag
  there; unknown tags are hidden, never shown as source.
- Generated / third-party data — regenerate, never hand-edit:
  `Tests/MarkdownCoreTests/Resources/commonmark-spec-0.31.2.json` is
  `https://spec.commonmark.org/0.31.2/spec.json` verbatim;
  `gfm-extensions.json` holds the `example table` / `strikethrough` /
  `autolink` / `disabled` (task list) examples of cmark-gfm's
  `test/spec.txt`; `Sources/MarkdownCore/HTMLEntities.swift` is
  generated from WHATWG `entities.json` (names ending in `;` only).
  Attribution for these is in `README.md`.
