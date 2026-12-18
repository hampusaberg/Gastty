import AppKit
import Foundation

final class SettingsStore {
    static let shared = SettingsStore()

    static let quickTerminalChanged = Notification.Name("SettingsStore.quickTerminalChanged")
    static let layoutOnlyKey = "layoutOnly"
    static let changedNotification = Notification.Name("TerminalSettingsDidChange")

    private let persistent: Bool

    private(set) var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
            if persistent { save() }
            var previous = oldValue
            previous.quickTerminalWidth = settings.quickTerminalWidth
            previous.quickTerminalHeight = settings.quickTerminalHeight
            previous.quickTerminalAutoHide = settings.quickTerminalAutoHide
            previous.quickTerminalEnabled = settings.quickTerminalEnabled
            if previous != oldValue { NotificationCenter.default.post(name: Self.quickTerminalChanged, object: self) }
            guard previous != settings else { return }

            previous.tabLayout = settings.tabLayout
            previous.sidebarRowDensity = settings.sidebarRowDensity
            let layoutOnly = previous == settings
            if persistent && !layoutOnly { writeRuntimeConf() }
            NotificationCenter.default.post(name: Self.changedNotification, object: self, userInfo: [Self.layoutOnlyKey: layoutOnly])
        }
    }

    init(inMemory settings: AppSettings) {
        persistent = false
        self.settings = settings
    }

    private init() {
        persistent = true
        if let url = Self.settingsURL(),
           let data = try? PrivateStorage.read(url),
           let decoded = try? JSONDecoder().decode(AppSettings.self, from: data) {
            self.settings = decoded
        } else {
            self.settings = AppSettings()
        }
        writeRuntimeConf()
    }

    func update(_ mutate: (inout AppSettings) -> Void) {
        var copy = settings
        mutate(&copy)
        settings = copy
    }

    static func runtimeConfPath() -> String? {
        runtimeConfURL()?.path
    }

    private func save() {
        if let url = Self.settingsURL() {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            if let data = try? encoder.encode(settings) {
                try? PrivateStorage.write(data, to: url)
            }
        }
    }

    private func writeRuntimeConf() {
        if let url = Self.themeURL() {
            try? PrivateStorage.writeIfChanged(Data(settings.renderTheme().utf8), to: url)
        }
        guard let url = Self.runtimeConfURL() else { return }
        try? PrivateStorage.writeIfChanged(Data(settings.renderConfigFile().utf8), to: url)
    }

    static func themeURL() -> URL? {
        PrivateStorage.supportDirectory()?.appendingPathComponent("theme.conf")
    }

    private static func settingsURL() -> URL? {
        PrivateStorage.supportDirectory()?.appendingPathComponent("settings.json")
    }

    private static func runtimeConfURL() -> URL? {
        PrivateStorage.supportDirectory()?.appendingPathComponent("runtime.conf")
    }
}
