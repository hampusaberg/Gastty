import Foundation

enum LayoutPreference: String, Codable, CaseIterable {
    case top, sidebar
}

enum SidebarRowDensity: String, Codable, CaseIterable {
    case rich, minimal

    var height: CGFloat { self == .rich ? 42 : 26 }
}

struct AppSettings: Codable, Equatable {
    var quickTerminalEnabled = true
    var quickTerminalAutoHide = true
    var quickTerminalHeight = 40
    var quickTerminalWidth = 60
    var fontFamily: String = ""
    var fontSize: Double = 13
    var fontThicken = false
    var cursorStyle: CursorStyle = .bar
    var theme: String = "TokyoNight Storm"
    var matchesSystemAppearance = false
    var lightTheme = "TokyoNight Day"
    var darkTheme = "TokyoNight Storm"
    var ligatures = true
    var agentIcons = true
    var tabLayout: LayoutPreference = .top
    var sidebarRowDensity: SidebarRowDensity = .rich
    var windowOpacity: Double = 1.0 {
        didSet { windowOpacity = Self.snappedOpacity(windowOpacity) }
    }
    var backgroundBlurRadius = 0 {
        didSet { backgroundBlurRadius = Self.clampedBlurRadius(backgroundBlurRadius) }
    }
    var hasCompletedOnboarding: Bool = false

    enum CursorStyle: String, Codable, CaseIterable {
        case bar, block, underline
    }

    static let fontSizeRange = 8.0...32.0

    static func snappedFontSize(_ value: Double) -> Double {
        guard value.isFinite else { return 13 }
        return min(fontSizeRange.upperBound, max(fontSizeRange.lowerBound, (value * 2).rounded() / 2))
    }

    static func formattedFontSize(_ value: Double) -> String {
        String(format: "%g", snappedFontSize(value))
    }

    static let opacityRange = 0.2...1.0
    static let opacityTickCount = 17
    static let blurRange = 0...64
    static let translucentBlurRadius = 20

    static func clampedBlurRadius(_ radius: Int) -> Int {
        min(blurRange.upperBound, max(blurRange.lowerBound, radius))
    }

    static func snappedOpacity(_ value: Double) -> Double {
        guard value.isFinite else { return 1 }
        return min(opacityRange.upperBound, max(opacityRange.lowerBound, (value * 20).rounded() / 20))
    }

    static let blurOpacity = 0.85

    static func opacity(_ opacity: Double, enablingBlur blur: Bool) -> Double {
        blur && opacity >= 1 ? blurOpacity : opacity
    }

    static func migratedOpacity(legacy value: Double) -> Double {
        let clamped = value.isFinite ? min(1, max(0, value)) : 1
        return snappedOpacity(1 - (1 - clamped) * (1 - clamped))
    }

    private enum LegacyKeys: String, CodingKey {
        case backgroundOpacity, blurLevel, backgroundBlur
    }

    init() {}
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let legacy = try decoder.container(keyedBy: LegacyKeys.self)
        quickTerminalEnabled = (try? container.decode(Bool.self, forKey: .quickTerminalEnabled)) ?? quickTerminalEnabled
        quickTerminalAutoHide = (try? container.decode(Bool.self, forKey: .quickTerminalAutoHide)) ?? quickTerminalAutoHide
        let height = (try? container.decode(Int.self, forKey: .quickTerminalHeight)) ?? quickTerminalHeight
        quickTerminalHeight = QuickTerminalGeometry.clamp(height, to: QuickTerminalGeometry.heightLimits)
        let width = (try? container.decode(Int.self, forKey: .quickTerminalWidth)) ?? quickTerminalWidth
        quickTerminalWidth = QuickTerminalGeometry.clamp(width, to: QuickTerminalGeometry.widthLimits)
        fontFamily = (try? container.decode(String.self, forKey: .fontFamily)) ?? fontFamily
        let size = (try? container.decode(Double.self, forKey: .fontSize)) ?? fontSize
        fontSize = Self.snappedFontSize(size)
        fontThicken = (try? container.decode(Bool.self, forKey: .fontThicken)) ?? fontThicken
        cursorStyle = (try? container.decode(CursorStyle.self, forKey: .cursorStyle)) ?? cursorStyle
        theme = (try? container.decode(String.self, forKey: .theme)) ?? theme
        matchesSystemAppearance = (try? container.decode(Bool.self, forKey: .matchesSystemAppearance)) ?? matchesSystemAppearance
        lightTheme = (try? container.decode(String.self, forKey: .lightTheme)) ?? lightTheme
        darkTheme = (try? container.decode(String.self, forKey: .darkTheme)) ?? darkTheme
        ligatures = (try? container.decode(Bool.self, forKey: .ligatures)) ?? ligatures
        agentIcons = (try? container.decode(Bool.self, forKey: .agentIcons)) ?? agentIcons
        tabLayout = (try? container.decode(LayoutPreference.self, forKey: .tabLayout)) ?? tabLayout
        sidebarRowDensity = (try? container.decode(SidebarRowDensity.self, forKey: .sidebarRowDensity)) ?? sidebarRowDensity
        if let opacity = try? container.decode(Double.self, forKey: .windowOpacity) {
            windowOpacity = Self.snappedOpacity(opacity)
        } else if let opacity = try? legacy.decode(Double.self, forKey: .backgroundOpacity) {
            windowOpacity = Self.migratedOpacity(legacy: opacity)
        }
        if let radius = try? container.decode(Int.self, forKey: .backgroundBlurRadius) {
            backgroundBlurRadius = Self.clampedBlurRadius(radius)
        } else if let blur = try? legacy.decode(Bool.self, forKey: .backgroundBlur) {
            backgroundBlurRadius = blur ? Self.translucentBlurRadius : 0
        } else if let level = try? legacy.decode(String.self, forKey: .blurLevel) {
            backgroundBlurRadius = ["light": 10, "medium": 20, "strong": 40][level] ?? 0
        }
        hasCompletedOnboarding = (try? container.decode(Bool.self, forKey: .hasCompletedOnboarding)) ?? hasCompletedOnboarding
    }

    private func isSingleLine(_ value: String) -> Bool {
        !value.isEmpty && value.rangeOfCharacter(from: .newlines) == nil && !value.contains("\0")
    }

    func renderTheme() -> String {
        if matchesSystemAppearance {
            guard [lightTheme, darkTheme].allSatisfy({
                isSingleLine($0) && $0.rangeOfCharacter(from: CharacterSet(charactersIn: ",:=")) == nil
            }) else { return "" }
            return "theme = light:\(lightTheme),dark:\(darkTheme)\n"
        }
        return isSingleLine(theme) ? "theme = \(theme)\n" : ""
    }

    func renderConfigFile() -> String {
        var lines: [String] = ["# Auto-generated by Gastty — do not edit."]
        if isSingleLine(fontFamily) {
            lines.append("font-family = \"\"")
            lines.append("font-family = \(fontFamily)")
        }
        lines.append("font-size = \(Self.formattedFontSize(fontSize))")
        if fontThicken { lines.append("font-thicken = true") }
        lines.append("cursor-style = \(cursorStyle.rawValue)")
        if !ligatures { lines.append("font-feature = -calt,-liga,-dlig") }
        lines.append("background-opacity = \(String(format: "%.2f", windowOpacity))")
        lines.append("background-blur = \(backgroundBlurRadius == 0 ? "false" : String(backgroundBlurRadius))")
        return lines.joined(separator: "\n") + "\n"
    }
}

struct WindowBackdrop: Equatable {
    let opacity: Double
    let blurRadius: Int

    init(opacity: Double, blurRadius: Int, fullScreen: Bool, reduceTransparency: Bool, increaseContrast: Bool) {
        let opaque = fullScreen || reduceTransparency || increaseContrast || opacity >= 1
        self.opacity = opaque ? 1 : opacity
        self.blurRadius = opaque ? 0 : AppSettings.clampedBlurRadius(blurRadius)
    }

    var translucent: Bool { opacity < 1 }
}
