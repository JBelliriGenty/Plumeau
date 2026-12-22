import Foundation

/// Tâches sans droits administrateur, qui ne touchent à aucun document.
public enum Maintenance: String, CaseIterable, Identifiable, Sendable {
    case quicklook, dock, finder
    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .quicklook: return "Refaire les aperçus"
        case .dock: return "Relancer le Dock"
        case .finder: return "Relancer le Finder"
        }
    }

    public var detail: String {
        switch self {
        case .quicklook: return "Utile si des vignettes de fichiers sont fausses ou vides."
        case .dock: return "Utile si le Dock ou Mission Control se fige."
        case .finder: return "Ferme et rouvre le Finder. À éviter pendant une copie de fichiers."
        }
    }

    public var done: String {
        switch self {
        case .quicklook: return "Les aperçus seront refaits à la demande."
        case .dock: return "Le Dock a été relancé."
        case .finder: return "Le Finder a été relancé."
        }
    }

    /// Renvoie un message d'erreur, ou `nil` si tout va bien.
    public func run() -> String? {
        let output: SystemProbe.Output
        switch self {
        case .quicklook: output = SystemProbe.run("/usr/bin/qlmanage", ["-r", "cache"])
        case .dock: output = SystemProbe.run("/usr/bin/killall", ["Dock"])
        case .finder: output = SystemProbe.run("/usr/bin/killall", ["Finder"])
        }
        return output.status == 0 ? nil : "Échec : \(output.text)"
    }

    public static func localSnapshots() -> [String] {
        SystemProbe.run("/usr/bin/tmutil", ["listlocalsnapshots", "/"]).text
            .split(separator: "\n").map(String.init).filter { $0.hasPrefix("com.apple.TimeMachine.") }
    }
}
