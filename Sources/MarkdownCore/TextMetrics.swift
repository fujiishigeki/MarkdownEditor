/// Immutable document statistics and a sparse UTF-16 to character index.
/// Checkpoints also bound the work for a single very long line.
public struct TextMetrics: Sendable {
    private struct Checkpoint: Sendable {
        var index: String.Index
        var offset = 0
        var position = TextPosition(line: 1, column: 1)
        var count = 0

        mutating func advance(in text: String) {
            let character = text[index]
            offset += character.utf16.count
            count += 1
            if character.isNewline {
                position.line += 1
                position.column = 1
            } else {
                position.column += 1
            }
            text.formIndex(after: &index)
        }
    }

    private let text: String
    private var points: [Checkpoint] = []
    public let words: Int
    public let characters: Int
    public let lines: Int

    public init(_ text: String) throws {
        self.text = text
        var cursor = Checkpoint(index: text.startIndex)
        var inWord = false
        var total = 0
        points.append(cursor)
        while cursor.index < text.endIndex {
            let word = !text[cursor.index].isWhitespace
            if word && !inWord { total += 1 }
            inWord = word
            cursor.advance(in: text)
            if cursor.count.isMultiple(of: 256) {
                try Task.checkCancellation()
                points.append(cursor)
            }
        }
        words = total
        characters = cursor.count
        lines = cursor.position.line - (cursor.position.column == 1 ? 1 : 0)
    }

    private func lookup(_ offset: Int) -> Checkpoint {
        var low = 0
        var high = points.count
        while low + 1 < high {
            let mid = (low + high) / 2
            if points[mid].offset <= offset {
                low = mid
            } else {
                high = mid
            }
        }
        var cursor = points[low]
        while cursor.offset < offset, cursor.index < text.endIndex {
            cursor.advance(in: text)
        }
        return cursor
    }

    public func selection(_ range: Range<Int>) -> (TextPosition, Int) {
        let start = lookup(range.lowerBound)
        let count = range.isEmpty ? 0 : lookup(range.upperBound).count
            - start.count
        return (start.position, count)
    }
}
