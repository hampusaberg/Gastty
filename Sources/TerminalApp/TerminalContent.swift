import Foundation

/// Policy for text supplied by a terminal surface.
enum TerminalContent {
    static func link(_ value: String) -> URL? {
        guard value.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: value), url.password == nil else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard url.host?.isEmpty == false else { return nil }
        case "mailto":
            guard !url.path.isEmpty else { return nil }
        case "ssh":
            guard let host = url.host, !host.isEmpty, !host.hasPrefix("-"),
                  url.path.isEmpty || url.path == "/", url.query == nil, url.fragment == nil else { return nil }
        default:
            return nil
        }
        return url
    }

    static func title(_ text: String) -> String {
        let scalars = text.unicodeScalars.prefix(512).filter {
            !$0.properties.isBidiControl && !CharacterSet.newlines.contains($0) && $0.properties.generalCategory != .control
        }
        return String(String.UnicodeScalarView(scalars)).trimmingCharacters(in: .whitespaces)
    }
}
