import AppKit
import CoreText
import GhosttyKit

final class FontPreviewView: NSView {
    static let sample = "if (x != 0 && y >= 1) => a -> b; www \u{E0A0} main"
    static let maxPointSize: CGFloat = 20

    let label = NSTextField(labelWithString: "")
    private(set) var renderedFont: NSFont?

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        wantsLayer = true
        layer?.cornerRadius = 6
        layer?.borderWidth = 1
        label.translatesAutoresizingMaskIntoConstraints = false
        label.lineBreakMode = .byClipping
        label.usesSingleLineMode = true
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.setAccessibilityLabel("Font preview")
        addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            label.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            label.centerYAnchor.constraint(equalTo: centerYAnchor),
            label.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 32),
        ])
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        render(SettingsStore.shared.settings)
    }

    func render(_ settings: AppSettings) {
        let size = min(CGFloat(settings.fontSize), Self.maxPointSize)
        let base = Self.font(family: settings.fontFamily, size: size)
        let font = settings.ligatures ? base : Self.withoutLigatures(base)
        renderedFont = font
        let runtime = GhosttyRuntime.shared
        let foreground = runtime.foreground.map(Self.color) ?? .textColor
        let background = runtime.background.map(Self.color) ?? .textBackgroundColor
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = background.cgColor
            layer?.borderColor = NSColor.separatorColor.cgColor
        }
        var attributes: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: foreground,
            .ligature: settings.ligatures ? 1 : 0,
        ]
        if settings.fontThicken {
            attributes[.strokeWidth] = -1
            attributes[.strokeColor] = foreground
        }
        label.attributedStringValue = NSAttributedString(string: Self.sample, attributes: attributes)
    }

    static func font(family: String, size: CGFloat) -> NSFont {
        if !family.isEmpty,
           let font = NSFontManager.shared.font(withFamily: family, traits: [], weight: 5, size: size) {
            return font
        }
        return NSFont(name: MonospaceFonts.builtInPostScriptName, size: size)
            ?? GhosttyRuntime.shared.terminalFont(size: size)
            ?? .monospacedSystemFont(ofSize: size, weight: .regular)
    }

    static func withoutLigatures(_ font: NSFont) -> NSFont {
        let off: [[NSFontDescriptor.FeatureKey: Int]] = [
            [.typeIdentifier: Int(kLigaturesType), .selectorIdentifier: Int(kCommonLigaturesOffSelector)],
            [.typeIdentifier: Int(kLigaturesType), .selectorIdentifier: Int(kRareLigaturesOffSelector)],
            [.typeIdentifier: Int(kContextualAlternatesType), .selectorIdentifier: Int(kContextualAlternatesOffSelector)],
        ]
        let descriptor = font.fontDescriptor.addingAttributes([.featureSettings: off])
        return NSFont(descriptor: descriptor, size: font.pointSize) ?? font
    }

    private static func color(_ value: ghostty_config_color_s) -> NSColor {
        NSColor(srgbRed: CGFloat(value.r) / 255, green: CGFloat(value.g) / 255, blue: CGFloat(value.b) / 255, alpha: 1)
    }
}
