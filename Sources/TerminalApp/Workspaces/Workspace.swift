import Foundation

struct Workspace: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var name: String
    var iconSymbol: String
}

enum WorkspaceIconCatalog {
    static let defaultIcon = "house.fill"

    static let all: [String] = [
        "house.fill",
        "person.fill",
        "heart.fill",
        "gamecontroller.fill",
        "book.fill",
        "music.note",

        "briefcase.fill",
        "building.2.fill",
        "chart.bar.fill",
        "pencil.tip",
        "envelope.fill",
        "doc.text.fill",

        "terminal.fill",
        "server.rack",
        "cloud.fill",
        "network",
        "bolt.fill",
        "wrench.and.screwdriver.fill",

        "star.fill",
        "flag.fill",
        "key.fill",
        "lock.fill",
        "shield.fill",
        "globe",
    ]
}
