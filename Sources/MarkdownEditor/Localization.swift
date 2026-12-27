import Foundation

/// Looks up user-facing text in `Resources/<language>.lproj`
/// (DigitalClock pattern). Keys are the English text.
enum Localization {
    // The app embeds the tables directly. SwiftPM uses a resource bundle.
    static let bundle: Bundle = Bundle.main.bundleURL.pathExtension == "app"
        ? .main : .module

    static func text(_ key: String) -> String {
        bundle.localizedString(forKey: key, value: nil, table: nil)
    }

    /// `text(key)` used as a format string, e.g. for `%@` or `%lld`.
    static func format(_ key: String, _ arguments: any CVarArg...) -> String {
        String(format: text(key), locale: .current, arguments: arguments)
    }
}
