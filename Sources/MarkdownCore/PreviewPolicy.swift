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

    /// ImageIO decodes pixels. AppKit lays out images in 72-point inches.
    public static func pointSize(
        width: Int, height: Int, dpiX: Double?, dpiY: Double?
    ) -> CGSize {
        func points(_ pixels: Int, _ dpi: Double?) -> Double {
            let fallback = Double(pixels)
            guard let dpi, dpi.isFinite, dpi > 0 else { return fallback }
            let result = fallback * 72 / dpi
            return result.isFinite && result > 0 ? result : fallback
        }
        return CGSize(width: points(width, dpiX), height: points(height, dpiY))
    }

    public static let byteLimit = 10 * 1024 * 1024

    public static func permitsSize(width: Int, height: Int) -> Bool {
        width > 0 && height > 0 && width <= 16_000_000 / height
    }
}
