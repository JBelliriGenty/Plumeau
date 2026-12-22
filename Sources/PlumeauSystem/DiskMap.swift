import Darwin
import Foundation
import PlumeauCore

public struct MapRow: Identifiable, Sendable, Encodable {
    public enum Kind: String, Sendable, Encodable { case folder, file, other }
    public var id: String { path ?? name }
    /// Absent pour ce qui n'est pas un dossier, comme la mémoire d'échange.
    public let path: String?
    public let name: String
    public let size: Int64
    public let kind: Kind
    public var note: String?
}

public struct DiskMap: Sendable {
    public var rows: [MapRow] = []
    /// Dossiers que macOS n'a pas laissé lire : leur taille n'est pas comptée.
    public var unreadable: [String] = []
    public init() {}

    /// Contenu du disque pour « / », sinon d'un dossier. Lecture seule, un résultat partiel après chaque élément.
    public static func scan(_ path: String, progress: (DiskMap) -> Void = { _ in }) -> DiskMap {
        let walker = DiskWalker()
        let wholeDisk = path == "/"
        let dataRoot = "/System/Volumes/Data"
        var map = DiskMap()
        var counted: Int64 = 0
        let (children, denied) = walker.listing(of: wholeDisk ? dataRoot : path)
        if denied { map.unreadable.append(path) }
        for child in children where child.identity.kind != .symlink {
            if Task.isCancelled { return map }
            // Les données apparaissent aussi à la racine : /System/Volumes/Data/Users est /Users.
            var shown = child.path
            if wholeDisk, let twin = FileIdentity.read("/" + child.name),
               twin.inode == child.identity.inode, twin.device == child.identity.device { shown = "/" + child.name }
            let measure = walker.measure(shown)
            counted += measure.size
            map.unreadable += measure.unreadable
            guard measure.size > 0 else { continue }
            let folder = child.identity.kind == .directory && !child.identity.isDataless
            map.add(MapRow(path: shown, name: child.name, size: measure.size, kind: folder ? .folder : .file))
            progress(map)
        }
        if wholeDisk, let volumes = volumes() {
            for volume in volumes.others { map.add(MapRow(path: nil, name: volume.name, size: volume.size, kind: .other)) }
            let hidden = volumes.data - counted
            if hidden > 0 {
                map.add(MapRow(path: nil, name: "Non lisible par Plumeau", size: hidden, kind: .other,
                               note: "Instantanés Time Machine, autres comptes et dossiers protégés par macOS"))
            }
        }
        return map
    }

    private mutating func add(_ row: MapRow) {
        rows.append(row)
        rows.sort { $0.size > $1.size }
    }

    private static func volumes() -> VolumeUsage? {
        var info = statfs()
        guard statfs("/System/Volumes/Data", &info) == 0 else { return nil }
        let device = withUnsafeBytes(of: info.f_mntfromname) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        let output = SystemProbe.run("/usr/sbin/diskutil", ["apfs", "list", "-plist"])
        guard output.status == 0 else { return nil }
        return VolumeUsage.parse(Data(output.text.utf8), device: (device as NSString).lastPathComponent)
    }
}
