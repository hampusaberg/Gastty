import Foundation

enum DropPaths {
    /// POSIX single-quoted words. Keep LF literal inside quotes (command
    /// substitution strips trailing newlines). Never paste terminal controls.
    static func text(_ paths: [String]) -> String {
        paths.map { path in
            var word = "'"
            for scalar in path.unicodeScalars {
                switch scalar {
                case "'": word += "'\\''"
                case "\\": word += "'\\\\'" // Fish also interprets escapes inside single quotes.
                case "\n": word += "\n"
                case _ where scalar.value < 32 || scalar.value == 127:
                    word += "'\"$(printf '\\" + String(scalar.value, radix: 8) + "')\"'"
                default: word.unicodeScalars.append(scalar)
                }
            }
            return word + "'"
        }.joined(separator: " ")
    }

    /// The PWD callback has no authenticated host. Require an explicit sheet
    /// and never silently use a directory suggested by a remote process.
    static func suggestion(_ pwd: String?) -> String {
        guard let pwd, pwd.hasPrefix("/"), pwd.utf8.count <= 1024,
              pwd.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !pwd.unicodeScalars.contains(where: { $0.properties.isBidiControl }) else { return "~" }
        return pwd
    }
}
