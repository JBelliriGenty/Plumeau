import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Fichier annexe déplacé avec le fichier principal, et remis en place avec lui.
public struct MovedFile: Codable, Sendable, Equatable {
    public let originalPath: String
    public let trashPath: String
    public let identity: FileIdentity
}

public struct JournalEntry: Codable, Identifiable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case started, trashed, failed, restored, emptied

        public var label: String {
            switch self {
            case .started: return "Interrompu, à vérifier"
            case .trashed: return "Mis à la corbeille"
            case .failed: return "Échec"
            case .restored: return "Remis en place"
            case .emptied: return "Vidé définitivement"
            }
        }
    }
    public let id: UUID
    public let date: Date
    public let originalPath: String
    public let purpose: Purpose
    public let size: Int64
    public var state: State
    public var trashPath: String?
    public var trashedIdentity: FileIdentity?
    public var message: String?
    public var companions: [MovedFile]?

    /// « History.db » seul ne dit pas de quel navigateur il s'agit.
    public var title: String {
        let name = (originalPath as NSString).lastPathComponent
        guard purpose == .privacy,
              let library = originalPath.range(of: "/Library/"),
              let match = Browser.match(String(originalPath[originalPath.index(after: library.lowerBound)...]))
        else { return name }
        return "\(match.browser.name) : \(match.trace.title)"
    }
}

/// Trace de chaque opération, écrite avant et après. Une ligne JSON par changement d'état.
public final class Journal: @unchecked Sendable {
    private let url: URL
    private let lock = NSLock()

    /// Ne crée rien : le fichier apparaît à la première opération.
    public init(url: URL) { self.url = url }

    public func append(_ entry: JournalEntry) throws {
        lock.lock(); defer { lock.unlock() }
        var line = try JSONEncoder().encode(entry)
        line.append(0x0A)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        // O_APPEND : l'interface et la commande peuvent écrire en même temps sans s'écraser.
        let descriptor = open(url.path, O_WRONLY | O_APPEND | O_CREAT, 0o600)
        guard descriptor >= 0 else { throw CocoaError(.fileWriteUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: false)
        defer { try? handle.close() }
        try handle.write(contentsOf: line)
        try handle.synchronize()
    }

    /// Dernier état connu de chaque opération, la plus récente d'abord.
    public func entries() -> [JournalEntry] {
        lock.lock(); defer { lock.unlock() }
        guard let data = try? Data(contentsOf: url) else { return [] }
        let decoder = JSONDecoder()
        var latest: [UUID: JournalEntry] = [:]
        for line in data.split(separator: 0x0A) {
            if let entry = try? decoder.decode(JournalEntry.self, from: Data(line)) { latest[entry.id] = entry }
        }
        return latest.values.sorted { $0.date > $1.date }
    }
}
