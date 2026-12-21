import AppKit
import Foundation

final class SettingsStore {
    static let shared = SettingsStore(directory: PrivateStorage.supportDirectory())

    static let quickTerminalChanged = Notification.Name("SettingsStore.quickTerminalChanged")
    static let layoutOnlyKey = "layoutOnly"
    static let changedNotification = Notification.Name("TerminalSettingsDidChange")

    private let file: JSONFile?
    private var persistent: Bool { file?.isReadOnly == false }

    private(set) var settings: AppSettings {
        didSet {
            guard settings != oldValue else { return }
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
            if !layoutOnly { writeRuntimeConf() }
            NotificationCenter.default.post(name: Self.changedNotification, object: self, userInfo: [Self.layoutOnlyKey: layoutOnly])
        }
    }

    init(inMemory settings: AppSettings) {
        file = nil
        self.settings = settings
    }

    private struct Document: Decodable {
        let settings: AppSettings
        let recovered: Bool

        init(from decoder: Decoder) throws {
            var invalid = false
            settings = try AppSettings(from: decoder) { invalid = true }
            recovered = invalid
        }
    }

    init(directory: URL?) {
        file = directory.map { JSONFile($0.appendingPathComponent("settings.json")) }
        let document = try? file?.read(Document.self)
        settings = document?.settings ?? AppSettings()
        if document?.recovered == true { file?.preserveMalformedFields() }
        if persistent { writeRuntimeConf() }
    }

    func shouldOnboard(hadStorageIssue: Bool = false) -> Bool {
        persistent && !hadStorageIssue && !settings.hasCompletedOnboarding
    }

    func update(_ mutate: (inout AppSettings) -> Void) {
        var copy = settings
        guard let file, persistent else {
            mutate(&copy)
            settings = copy
            return
        }
        do {
            try StorageLock.withLock(in: file.url.deletingLastPathComponent()) {
                if let data = try? file.changedData(), let document = try? JSONDecoder().decode(Document.self, from: data) {
                    if document.recovered {
                        _ = try? file.read(Document.self)
                        file.preserveMalformedFields()
                    } else {
                        copy = document.settings
                    }
                }
                let previous = copy
                mutate(&copy)
                if previous != copy && !file.isReadOnly { _ = try? file.save(copy) }
            }
        } catch {
            StorageIssue.report(file.url, .write)
            mutate(&copy)
        }
        settings = copy
    }

    static func runtimeConfPath() -> String? {
        runtimeConfURL()?.path
    }

    private func writeRuntimeConf() {
        guard let directory = file?.url.deletingLastPathComponent() else { return }
        try? PrivateStorage.writeIfChanged(Data(settings.renderTheme().utf8), to: directory.appendingPathComponent("theme.conf"))
        try? PrivateStorage.writeIfChanged(Data(settings.renderConfigFile().utf8), to: directory.appendingPathComponent("runtime.conf"))
    }

    static func themeURL() -> URL? {
        PrivateStorage.supportDirectory()?.appendingPathComponent("theme.conf")
    }

    private static func runtimeConfURL() -> URL? {
        PrivateStorage.supportDirectory()?.appendingPathComponent("runtime.conf")
    }
}
