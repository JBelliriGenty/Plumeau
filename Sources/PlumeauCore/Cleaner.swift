import Foundation

/// Met un élément à la corbeille et renvoie son nouvel emplacement.
public protocol Trashing: Sendable {
    func trash(_ path: String) throws -> String
}

public enum RestoreError: Error, Equatable, LocalizedError {
    case notRestorable, missingFromTrash, replacedInTrash, originalExists, parentMissing

    public var errorDescription: String? {
        switch self {
        case .notRestorable: return "Cette opération ne peut pas être annulée."
        case .missingFromTrash: return "L'élément n'est plus dans la corbeille."
        case .replacedInTrash: return "L'élément de la corbeille n'est plus celui d'origine."
        case .originalExists: return "Un élément existe déjà à l'emplacement d'origine."
        case .parentMissing: return "Le dossier d'origine n'existe plus."
        }
    }
}

public struct CleanReport: Sendable {
    public var trashed: [JournalEntry] = []
    public var failures: [(path: String, reason: String)] = []
    public var bytes: Int64 { trashed.reduce(0) { $0 + $1.size } }
}

/// Seul code de Plumeau qui déplace des fichiers. Il n'efface jamais : tout va à la corbeille.
public struct Cleaner: Sendable {
    let pathGuard: PathGuard
    let journal: Journal
    let trasher: Trashing
    let running: @Sendable () -> RunningApps

    public init(pathGuard: PathGuard, journal: Journal, trasher: Trashing,
                running: @escaping @Sendable () -> RunningApps) {
        self.pathGuard = pathGuard; self.journal = journal; self.trasher = trasher; self.running = running
    }

    public func clean(_ items: [CleanItem]) -> CleanReport {
        var report = CleanReport()
        for item in items {
            var entry = JournalEntry(id: UUID(), date: Date(), originalPath: item.path, purpose: item.purpose,
                                     size: item.size, state: .started)
            do {
                if let owner = item.owner, running().isUsing(owner) { throw GuardError.inUse }
                try pathGuard.check(item.path, purpose: item.purpose, expected: item.identity)
                // Sans trace écrite, pas de suppression.
                try journal.append(entry)
            } catch {
                report.failures.append((item.path, error.localizedDescription))
                continue
            }
            do {
                let destination = try trasher.trash(item.path)
                entry.state = .trashed
                entry.trashPath = destination
                entry.trashedIdentity = FileIdentity.read(destination) ?? item.identity
                report.trashed.append(entry)
            } catch {
                entry.state = .failed
                entry.message = error.localizedDescription
                report.failures.append((item.path, error.localizedDescription))
            }
            do { try journal.append(entry) } catch {
                report.failures.append((item.path, "Journal illisible, arrêt : \(error.localizedDescription)"))
                return report
            }
        }
        return report
    }

    /// Retire des copies en relisant, octet par octet, un exemplaire conservé juste avant chaque déplacement.
    public func cleanDuplicates(_ groups: [DuplicateGroup], selected: Set<String>) -> CleanReport {
        var report = CleanReport()
        for group in groups {
            let kept = group.items.filter { !selected.contains($0.path) }
            for item in group.items where selected.contains(item.path) {
                let hasTwin = kept.contains { twin in
                    guard let now = FileIdentity.read(twin.path), twin.identity.isSameObject(as: now) else { return false }
                    return DuplicateScanner.sameContent(twin.path, item.path)
                }
                guard hasTwin else {
                    report.failures.append((item.path, "Aucune copie identique ne resterait."))
                    continue
                }
                let one = clean([item])
                report.trashed += one.trashed
                report.failures += one.failures
            }
        }
        return report
    }

    public func restore(_ entry: JournalEntry) throws {
        guard entry.state == .trashed, let trashPath = entry.trashPath else { throw RestoreError.notRestorable }
        guard let current = FileIdentity.read(trashPath) else { throw RestoreError.missingFromTrash }
        guard let expected = entry.trashedIdentity, expected.isSameObject(as: current) else {
            throw RestoreError.replacedInTrash
        }
        guard FileIdentity.read(entry.originalPath) == nil else { throw RestoreError.originalExists }
        let parent = (entry.originalPath as NSString).deletingLastPathComponent
        guard FileIdentity.read(parent)?.kind == .directory else { throw RestoreError.parentMissing }
        // moveItem échoue si la destination existe : aucun écrasement possible.
        try FileManager.default.moveItem(atPath: trashPath, toPath: entry.originalPath)
        var restored = entry
        restored.state = .restored
        try journal.append(restored)
    }
}
