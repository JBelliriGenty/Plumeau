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
