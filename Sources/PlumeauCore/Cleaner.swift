import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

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
    /// macOS a refusé un déplacement : réglages de confidentialité ou droits administrateur.
    public var permissionDenied = false
    public var bytes: Int64 { trashed.reduce(0) { $0 + $1.size } }
}

/// Seul code de Plumeau qui déplace des fichiers. Il n'efface jamais : tout va à la corbeille.
public struct Cleaner: Sendable {
    let pathGuard: PathGuard
    let journal: Journal
    let trasher: Trashing
    let running: @Sendable () -> RunningApps
    /// Vrai si un programme tient un de ces fichiers ouvert.
    let isOpen: @Sendable ([String]) -> Bool

    public init(pathGuard: PathGuard, journal: Journal, trasher: Trashing,
                running: @escaping @Sendable () -> RunningApps,
                isOpen: @escaping @Sendable ([String]) -> Bool = { _ in false }) {
        self.pathGuard = pathGuard; self.journal = journal; self.trasher = trasher
        self.running = running; self.isOpen = isOpen
    }

    public func clean(_ items: [CleanItem]) -> CleanReport {
        var report = CleanReport()
        for item in items {
            var entry = JournalEntry(id: UUID(), date: Date(), originalPath: item.path, purpose: item.purpose,
                                     size: item.size, state: .started)
            var companions: [(path: String, identity: FileIdentity)] = []
            do {
                if let owner = item.owner, running().isUsing(owner) { throw GuardError.inUse }
                try pathGuard.check(item.path, purpose: item.purpose, expected: item.identity)
                if item.purpose == .privacy {
                    companions = try Browser.companionSuffixes.map { item.path + $0 }
                        .filter { FileIdentity.read($0) != nil }
                        .map { ($0, try pathGuard.check($0, purpose: .privacy)) }
                    if isOpen([item.path] + companions.map(\.path)) { throw GuardError.fileOpen }
                }
                // Sans trace écrite, pas de suppression.
                try journal.append(entry)
            } catch {
                report.failures.append((item.path, error.localizedDescription))
                continue
            }
            var moved: [MovedFile] = []
            do {
                for companion in companions {
                    let destination = try trasher.trash(companion.path)
                    moved.append(MovedFile(originalPath: companion.path, trashPath: destination,
                                           identity: FileIdentity.read(destination) ?? companion.identity))
                }
                let destination = try trasher.trash(item.path)
                entry.state = .trashed
                entry.trashPath = destination
                entry.trashedIdentity = FileIdentity.read(destination) ?? item.identity
                entry.companions = moved.isEmpty ? nil : moved
                report.trashed.append(entry)
            } catch {
                // Tout ou rien : une base séparée de ses annexes serait abîmée.
                for file in moved.reversed() { try? FileManager.default.moveItem(atPath: file.trashPath, toPath: file.originalPath) }
                entry.state = .failed
                entry.message = error.localizedDescription
                if Self.isPermissionError(error) { report.permissionDenied = true }
                report.failures.append((item.path, error.localizedDescription))
            }
            do { try journal.append(entry) } catch {
                report.failures.append((item.path, "Journal illisible, arrêt : \(error.localizedDescription)"))
                return report
            }
        }
        return report
    }

    /// L'appli d'abord. Si elle ne peut pas partir, ses données restent : une appli sans ses réglages serait cassée.
    public func uninstall(_ items: [CleanItem]) -> CleanReport {
        // Déjà supprimée depuis le Finder : il ne reste que ses fichiers à retirer.
        let bundles = items.filter { $0.purpose == .appBundle && FileIdentity.read($0.path) != nil }
        let others = items.filter { $0.purpose != .appBundle }
        var report = clean(bundles)
        guard report.failures.isEmpty else {
            report.failures += others.map { ($0.path, "Gardé, car l'appli n'a pas pu être retirée.") }
            return report
        }
        let rest = clean(others)
        report.trashed += rest.trashed
        report.failures += rest.failures
        report.permissionDenied = rest.permissionDenied
        return report
    }

    static func isPermissionError(_ error: Error) -> Bool {
        var current: NSError? = error as NSError
        while let next = current {
            if next.domain == NSCocoaErrorDomain, [CocoaError.fileWriteNoPermission.rawValue, CocoaError.fileReadNoPermission.rawValue].contains(next.code) { return true }
            if next.domain == NSPOSIXErrorDomain, [Int(EPERM), Int(EACCES)].contains(next.code) { return true }
            current = next.userInfo[NSUnderlyingErrorKey] as? NSError
        }
        return false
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
        guard let identity = entry.trashedIdentity else { throw RestoreError.notRestorable }
        let files = (entry.companions ?? []) + [MovedFile(originalPath: entry.originalPath, trashPath: trashPath, identity: identity)]
        for file in files {
            guard let current = FileIdentity.read(file.trashPath) else { throw RestoreError.missingFromTrash }
            guard file.identity.isSameObject(as: current) else { throw RestoreError.replacedInTrash }
            guard FileIdentity.read(file.originalPath) == nil else { throw RestoreError.originalExists }
            let parent = (file.originalPath as NSString).deletingLastPathComponent
            guard FileIdentity.read(parent)?.kind == .directory else { throw RestoreError.parentMissing }
        }
        var done: [MovedFile] = []
        do {
            for file in files {
                // moveItem échoue si la destination existe : aucun écrasement possible.
                try FileManager.default.moveItem(atPath: file.trashPath, toPath: file.originalPath)
                done.append(file)
            }
        } catch {
            for file in done.reversed() { try? FileManager.default.moveItem(atPath: file.originalPath, toPath: file.trashPath) }
            throw error
        }
        var restored = entry
        restored.state = .restored
        try journal.append(restored)
    }
}
