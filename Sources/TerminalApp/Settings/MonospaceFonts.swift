import AppKit

enum MonospaceFonts {
    static let builtInTitle = "JetBrains Mono (built-in)"
    static let builtInPostScriptName = "JetBrainsMono-Regular"

    struct Candidate {
        let family: String
        let fixedPitch: Bool
    }

    static func families(from candidates: [Candidate]) -> [String] {
        var seen = Set<String>()
        return candidates
            .filter { $0.fixedPitch && !$0.family.hasPrefix(".") && !$0.family.hasPrefix("Symbols Nerd Font") }
            .map(\.family)
            .filter { seen.insert($0).inserted }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func installed(manager: NSFontManager = .shared) -> [String] {
        families(from: manager.availableFontFamilies.map {
            Candidate(family: $0, fixedPitch: isFixedPitch($0, manager: manager))
        })
    }

    static func isFixedPitch(_ family: String, manager: NSFontManager = .shared) -> Bool {
        let fixed = NSFontTraitMask.fixedPitchFontMask.rawValue
        return manager.availableMembers(ofFontFamily: family)?.contains { member in
            member.count > 3 && ((member[3] as? NSNumber)?.uintValue ?? 0) & fixed != 0
        } ?? false
    }

    static func title(for family: String, installed: Bool) -> String {
        if family.isEmpty { return builtInTitle }
        return installed ? family : "\(family) (not installed)"
    }
}
