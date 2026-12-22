import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Empreinte d'un élément au moment de l'analyse, revérifiée juste avant toute suppression.
public struct FileIdentity: Codable, Equatable, Sendable {
    public enum Kind: String, Codable, Sendable { case file, directory, symlink, other }

    public let device: UInt64
    public let inode: UInt64
    public let kind: Kind
    public let size: Int64
    public let allocated: Int64
    public let modified: Double
    public let owner: UInt32
    public let links: UInt64
    /// Contenu resté dans le nuage : le lire le téléchargerait.
    public let isDataless: Bool

    /// `lstat` : ne suit jamais un lien symbolique.
    public static func read(_ path: String) -> FileIdentity? {
        var st = stat()
        guard lstat(path, &st) == 0 else { return nil }
        let kind: Kind
        switch UInt32(st.st_mode) & 0o170000 {
        case 0o100000: kind = .file
        case 0o040000: kind = .directory
        case 0o120000: kind = .symlink
        default: kind = .other
        }
        #if canImport(Darwin)
        let time = Double(st.st_mtimespec.tv_sec) + Double(st.st_mtimespec.tv_nsec) / 1e9
        let dataless = (st.st_flags & 0x4000_0000) != 0
        #else
        let time = Double(st.st_mtim.tv_sec) + Double(st.st_mtim.tv_nsec) / 1e9
        let dataless = false
        #endif
        return FileIdentity(
            device: UInt64(truncatingIfNeeded: st.st_dev), inode: UInt64(st.st_ino), kind: kind,
            size: Int64(st.st_size), allocated: Int64(st.st_blocks) * 512, modified: time,
            owner: UInt32(st.st_uid), links: UInt64(st.st_nlink), isDataless: dataless)
    }

    /// Même objet qu'à l'analyse. Un dossier de cache vit, donc seule son identité compte ;
    /// un fichier doit aussi avoir gardé sa taille et sa date.
    public func isSameObject(as other: FileIdentity) -> Bool {
        guard device == other.device, inode == other.inode, kind == other.kind else { return false }
        return kind == .directory || (size == other.size && modified == other.modified)
    }

    public var modifiedDate: Date { Date(timeIntervalSince1970: modified) }
}

func realPath(_ path: String) -> String? {
    guard let pointer = realpath(path, nil) else { return nil }
    defer { free(pointer) }
    return String(cString: pointer)
}
