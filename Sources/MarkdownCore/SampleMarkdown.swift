import Foundation

/// Initial content shown on launch, exercising the supported syntax.
public enum SampleMarkdown {
    public static let text = """
    # Markdown Editor

    Edit on the left and the **preview** on the right updates in
    real time. The parser implements CommonMark 0.31.2 and GitHub
    Flavored Markdown.

    Supported Syntax
    ----------------

    - Headings (ATX `#` and Setext underlines), paragraphs
    - **Bold**, *italic*, ~~strikethrough~~, inline `code`
    - [Links](https://www.swift.org), autolinks such as
      www.swift.org and <https://commonmark.org>
    - Images: `![alt](path/to/image.png)`, resolved relative to the
      saved file
    - Nested lists, block quotes, tables and code blocks
      1. Ordered lists can start at any number
      2. and nest inside other lists

    > Block quotes can contain *any* other blocks:
    >
    > - even lists

    ## Task List

    - [x] Open a file
    - [x] Edit it
    - [ ] Save it with <kbd>⌘S</kbd>

    ## Table

    | Feature  | Status    |
    | :------- | --------: |
    | Editor   | Supported |
    | Preview  | Supported |

    ```swift
    let greeting = "Hello, Markdown!"
    print(greeting)
    ```

    ---

    Inline HTML such as <mark>highlighted</mark> and H<sub>2</sub>O is
    rendered too.
    """
}
