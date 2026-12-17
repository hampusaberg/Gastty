import Foundation

enum TerminalContent {
    static func link(_ value: String) -> URL? {
        guard value.rangeOfCharacter(from: .controlCharacters) == nil,
              let url = URL(string: value), url.password == nil else { return nil }
        switch url.scheme?.lowercased() {
        case "http", "https":
            guard url.user == nil, let host = url.host, !host.isEmpty, host.utf8.count <= 253 else { return nil }
        case "mailto":
            guard !url.path.isEmpty else { return nil }
        case "ssh":
            guard SSHFields.validSSHURL(value, allowTrailingSlash: true) else { return nil }
        default:
            return nil
        }
        return url
    }

    static func pastePreview(_ text: String, limit: Int = 160) -> String {
        var preview = ""
        for scalar in text.unicodeScalars {
            let visible: String
            switch scalar {
            case "\n": visible = "\\n"
            case "\r": visible = "\\r"
            case "\t": visible = "\\t"
            case "\\": visible = "\\\\"
            default:
                if scalar.properties.isBidiControl || CharacterSet.controlCharacters.contains(scalar)
                    || CharacterSet.newlines.contains(scalar) {
                    visible = "\\u{\(String(scalar.value, radix: 16))}"
                } else {
                    visible = String(scalar)
                }
            }
            if preview.utf8.count + visible.utf8.count > limit { return preview + "…" }
            preview += visible
        }
        return preview
    }

    static func notification(title: String, body: String) -> (title: String, body: String)? {
        let title = Self.title(title)
        let body = Self.title(body)
        return title.isEmpty && body.isEmpty ? nil : (title, body)
    }

    private static func titleScalars(_ text: String) -> some Sequence<Unicode.Scalar> {
        text.unicodeScalars.prefix(512).lazy.filter {
            !$0.properties.isBidiControl && !CharacterSet.newlines.contains($0) && $0.properties.generalCategory != .control
        }
    }

    static func hasTitle(_ text: String) -> Bool {
        titleScalars(text).contains { !CharacterSet.whitespaces.contains($0) }
    }

    static func title(_ text: String) -> String {
        String(String.UnicodeScalarView(titleScalars(text))).trimmingCharacters(in: .whitespaces)
    }
}
