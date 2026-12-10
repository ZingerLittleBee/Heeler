import Foundation

package enum HostIcon: String, CaseIterable, Codable, Hashable, Sendable, Identifiable {
    case server
    case desktop
    case laptop
    case macMini
    case macStudio
    case macPro
    case pc
    case cloud
    case board
    case nas
    case container
    case home

    package var id: String { rawValue }

    package var symbolName: String {
        switch self {
        case .server: "server.rack"
        case .desktop: "desktopcomputer"
        case .laptop: "laptopcomputer"
        case .macMini: "macmini"
        case .macStudio: "macstudio"
        case .macPro: "macpro.gen3"
        case .pc: "pc"
        case .cloud: "cloud"
        case .board: "cpu"
        case .nas: "externaldrive"
        case .container: "shippingbox"
        case .home: "house"
        }
    }

    package var title: String {
        switch self {
        case .server:
            String(localized: "Host icon Server", defaultValue: "Server", comment: "A Host icon choice in Edit Host: a rack server")
        case .desktop:
            String(localized: "Desktop", comment: "A Host icon choice in Edit Host: a desktop computer")
        case .laptop:
            String(localized: "Laptop", comment: "A Host icon choice in Edit Host: a laptop computer")
        case .macMini:
            String(localized: "Mac mini", comment: "A Host icon choice in Edit Host: the Apple product")
        case .macStudio:
            String(localized: "Mac Studio", comment: "A Host icon choice in Edit Host: the Apple product")
        case .macPro:
            String(localized: "Mac Pro", comment: "A Host icon choice in Edit Host: the Apple product")
        case .pc:
            String(localized: "PC", comment: "A Host icon choice in Edit Host: a tower PC")
        case .cloud:
            String(localized: "Cloud", comment: "A Host icon choice in Edit Host: a cloud machine")
        case .board:
            String(localized: "Host icon Board", defaultValue: "Board", comment: "A Host icon choice in Edit Host: a single-board computer")
        case .nas:
            String(localized: "NAS", comment: "A Host icon choice in Edit Host: network-attached storage")
        case .container:
            String(localized: "Container", comment: "A Host icon choice in Edit Host: a container")
        case .home:
            String(localized: "Host icon Home", defaultValue: "Home", comment: "A Host icon choice in Edit Host: a machine at home")
        }
    }
}
