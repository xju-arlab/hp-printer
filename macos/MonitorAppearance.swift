import AppKit

enum MonitorAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let defaults = UserDefaults(suiteName: "top.icthub.printer")!
    static let key = "monitorAppearance"

    static var selected: Self {
        Self(rawValue: defaults.string(forKey: key) ?? "") ?? .system
    }

    var id: Self { self }

    var label: String {
        switch self {
        case .system: return "跟随系统"
        case .light: return "浅色"
        case .dark: return "深色"
        }
    }

    var windowAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}
