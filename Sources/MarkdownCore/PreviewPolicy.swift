import Foundation

public enum PreviewPolicy {
    public enum Action: Sendable {
        case open, reveal, block
    }

    public static func action(for url: URL) -> Action {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto": return .open
        case "file":
            let host = url.host?.lowercased() ?? ""
            return host.isEmpty || host == "localhost" ? .reveal : .block
        default: return .block
        }
    }

    public static func permitsImage(_ url: URL, remote: Bool) -> Bool {
        if url.isFileURL { return action(for: url) == .reveal }
        guard remote, let scheme = url.scheme?.lowercased() else {
            return false
        }
        return scheme == "https" || scheme == "http"
    }

    public static let byteLimit = 10 * 1024 * 1024

    public static func permitsSize(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= 16_000_000 / height
    }
}
