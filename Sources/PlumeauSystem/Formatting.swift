import Foundation

private let french = Locale(identifier: "fr_FR")

/// Tailles sur le disque, en base 10 comme dans le Finder.
public func format(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .file, spellsOutZero: false).locale(french))
}

/// Mémoire vive, en base 2 : un Mac de 64 Go affiche 64 Go.
public func formatMemory(_ bytes: Int64) -> String {
    bytes.formatted(.byteCount(style: .memory, spellsOutZero: false).locale(french))
}

public func counted(_ count: Int, _ singular: String, _ plural: String) -> String {
    "\(count) \(count < 2 ? singular : plural)"
}

/// Débit par seconde, en base 10. Reste court : il s'affiche aussi dans la barre des menus.
public func formatRate(_ bytes: Double) -> String {
    let value = max(0, bytes)
    func text(_ number: Double, _ unit: String) -> String {
        number.formatted(.number.precision(.fractionLength(number < 9.95 ? 1 : 0)).locale(french)) + " " + unit
    }
    switch value {
    case ..<999_500: return "\(Int((value / 1000).rounded())) ko/s"
    case ..<999_500_000: return text(value / 1e6, "Mo/s")
    default: return text(value / 1e9, "Go/s")
    }
}
