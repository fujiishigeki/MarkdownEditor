# Markdown Editor

A macOS Markdown viewer and editor written in SwiftUI.
Edit in the editor on the left and the preview on the right updates
in real time.

## Requirements

- macOS 27.0 or later
- Swift 6.4 toolchain (Xcode 27.3 or later)

## Usage

```sh
swift run MarkdownEditor   # launch the app (development)
swift build                # build only
swift test                 # run the tests
```

To show the application menu ("Markdown Editor" / "About Markdown
Editor" / "Quit"), run the app as a `.app` bundle. A raw binary has
no `Info.plist`, so AppKit omits the application menu.

```sh
scripts/build-app.sh  # build a release version as build/*.app
open "build/Markdown Editor.app"
```

To distribute the app, `scripts/release.sh` signs it with a Developer
ID Application certificate, packs it into
`build/MarkdownEditor-<version>.dmg`,
and notarizes and staples the disk image. Store notary credentials
once with `xcrun notarytool store-credentials notary --apple-id <Apple
ID> --team-id <Team ID>`. Set `SIGN_ID` to choose the identity,
`NOTARY_PROFILE` for another keychain profile, or `SKIP_NOTARIZE=1` to
sign only.

The menus and UI are available in English and Japanese, following the
system language (run the `.app` bundle to get AppKit's own menu items
localized too). A sample document is shown on launch. All actions are
in the menus (File / Edit / View / Window / Help); there is no
toolbar.

- File: New (⌘N, opens a new window), Open… (⌘O), Save (⌘S),
  Save As… (⌘⇧S), Close (⌘W), Close All (⌥⌘W)
- Edit: Undo, Redo, Cut, Copy, Paste, Delete, Select All, Find…
  (⌘F, a find and replace bar), Writing Tools
- View: Load Remote Images, Show/Hide Preview (⌘⇧P),
  Enter Full Screen (⌃⌘F)
- Help: How to Write Markdown (⌘?)

Each window edits its own document. Opening a file or closing a
window with unsaved changes asks whether to save them first, and
Close All and Quit review one document at a time. Cancel stops the
review before any windows close. Saving preserves the UTF-8 BOM. For
hard links, updating all links writes in place and can leave partial
data if interrupted. Use Save As to create an independent copy.

The status bar shows the file name,
whether there are unsaved changes, the caret's line and column (and
the selection length), and the word, character, and line counts. The
editor colors Markdown syntax as you type (headings, emphasis, code,
links, HTML, list and quote markers); pasted rich text becomes plain
Markdown. The preview is parsed in the background, so typing never
waits for it.

## Supported Markdown

The parser implements [CommonMark 0.31.2](https://spec.commonmark.org/0.31.2/)
and passes all 652 of its spec examples. On top of that it supports
these [GitHub Flavored Markdown](https://github.github.com/gfm/)
extensions:

- Tables (left, center, and right alignment)
- ~~Strikethrough~~
- Task list items (`- [ ]` / `- [x]`)
- Extended autolinks (`www.example.com`, `https://…`, and email
  addresses without `<…>`)

CommonMark itself covers ATX and Setext headings, emphasis, code spans,
fenced and indented code blocks, block quotes and lists (arbitrarily
nested), links and images (inline and reference style), autolinks,
raw HTML, entity references, and hard line breaks.

Preview links open HTTP, HTTPS and mailto URLs. Local file links reveal
the target in Finder. Other schemes are ignored. Local images resolve
relative to the saved file. Network images are disabled by default.
View > Load Remote Images enables HTTP and HTTPS requests in all
windows, which can disclose your IP address to image hosts. Images
are limited to 10 MiB and 16 million pixels each. Only the first frame
is displayed.

SwiftUI cannot render
HTML itself, so the preview interprets common tags (`<b>`, `<i>`,
`<a>`, `<img>`, `<br>`, `<kbd>`, `<mark>`, `<sub>`, `<sup>`,
`<details>`, …) and hides the rest. Task checkboxes are read-only.

The parser is a hand-rolled implementation with no external
libraries, and it does not depend on SwiftUI. It runs in linear time,
including on cmark's pathological inputs. Block nesting deeper than 50
levels and inline nesting deeper than 64 levels are left as text.

## Layout

- `Sources/MarkdownCore/` — the parser (`MarkdownParser`, built on
  `BlockParser` and `InlineParser`), its AST (`MarkdownAST.swift`), an
  HTML renderer used to check spec conformance, and the document state
  (`MarkdownDocument`). It does not import SwiftUI, so it can be
  unit-tested.
- `Sources/MarkdownEditor/` — the SwiftUI views (`ContentView`,
  `MarkdownPreview`) and `MarkdownFileDocument` for file input and
  output.
- `Tests/MarkdownCoreTests/` — tests for the parser and for opening
  and saving. `SpecConformanceTests` runs every CommonMark spec example
  and the GFM extension examples from `Resources/`.

## License

Markdown Editor is licensed under the [MIT License](LICENSE).

The following third-party data retains its original licenses.

- `Tests/MarkdownCoreTests/Resources/commonmark-spec-0.31.2.json` is
  derived from the CommonMark Spec by John MacFarlane, and
  `gfm-extensions.json` from the GitHub Flavored Markdown Spec. Both
  are licensed under CC BY-SA 4.0.
- `Sources/MarkdownCore/HTMLEntities.swift` is generated from the
  WHATWG HTML Standard's entity list (CC BY 4.0).
