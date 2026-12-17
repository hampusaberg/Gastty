import Foundation

enum DropPaths {
    static func text(_ paths: [String]) -> String {
        paths.map { path in
            var word = "'"
            for scalar in path.unicodeScalars {
                switch scalar {
                case "'": word += "'\\''"
                case "\\": word += "'\\\\'"
                case "\n": word += "\n"
                case _ where scalar.value < 32 || scalar.value == 127:
                    word += "'\"$(printf '\\" + String(scalar.value, radix: 8) + "')\"'"
                default: word.unicodeScalars.append(scalar)
                }
            }
            return word + "'"
        }.joined(separator: " ")
    }

    static func suggestion(_ pwd: String?) -> String {
        guard let pwd, pwd.hasPrefix("/"), pwd.utf8.count <= 1024,
              pwd.rangeOfCharacter(from: .controlCharacters.union(.newlines)) == nil,
              !pwd.unicodeScalars.contains(where: { $0.properties.isBidiControl }) else { return "~" }
        return pwd
    }
}
