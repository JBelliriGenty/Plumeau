import Foundation

public struct CleanItem: Identifiable, Sendable, Equatable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let purpose: Purpose
    public let size: Int64
    public let identity: FileIdentity
    /// Identifiant d'appli lié à l'élément, pour ne pas y toucher si elle est ouverte.
    public let owner: String?
    /// Coché d'office uniquement quand l'élément se régénère et ne sert pas en ce moment.
    public let preselected: Bool
    public let note: String?

    public init(path: String, name: String, purpose: Purpose, size: Int64, identity: FileIdentity,
                owner: String? = nil, preselected: Bool = false, note: String? = nil) {
        self.path = path; self.name = name; self.purpose = purpose; self.size = size
        self.identity = identity; self.owner = owner; self.preselected = preselected; self.note = note
    }
}

/// Applis ouvertes, sous forme de texte pour rester testable hors de macOS.
public struct RunningApps: Sendable {
    public let bundleIDs: Set<String>
    public let names: Set<String>

    public init(bundleIDs: Set<String> = [], names: Set<String> = []) {
        self.bundleIDs = Set(bundleIDs.map { $0.lowercased() })
        self.names = Set(names.map { $0.lowercased() })
    }

    /// Vrai si `owner` désigne une appli ouverte, un de ses composants, ou son nom affiché.
    public func isUsing(_ owner: String) -> Bool {
        let folded = owner.lowercased()
        if names.contains(folded) { return true }
        return bundleIDs.contains { $0 == folded || folded.hasPrefix($0 + ".") || $0.hasPrefix(folded + ".") }
    }
}
