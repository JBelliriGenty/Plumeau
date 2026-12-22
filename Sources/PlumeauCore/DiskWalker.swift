import Foundation

/// Parcours en lecture seule : ne suit aucun lien, ne change pas de volume, ne télécharge rien.
public struct DiskWalker: Sendable {
    public init() {}

    public struct Entry: Sendable {
        public let path: String
        public let name: String
        public let identity: FileIdentity
    }

    public func children(of path: String) -> [Entry] { listing(of: path).entries }

    /// `denied` : le dossier existe, mais son contenu est refusé.
    public func listing(of path: String) -> (entries: [Entry], denied: Bool) {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else {
            return ([], FileIdentity.read(path)?.kind == .directory)
        }
        return (names.compactMap { name in
            let full = path == "/" ? "/" + name : path + "/" + name
            guard let identity = FileIdentity.read(full) else { return nil }
            return Entry(path: full, name: name, identity: identity)
        }, false)
    }

    public struct Measure: Sendable {
        public var size: Int64 = 0
        public var unreadable: [String] = []
    }

    /// Place occupée sur le disque. Un fichier à plusieurs liens physiques ne compte qu'une fois.
    public func allocatedSize(of path: String, skipping: Set<String> = []) -> Int64 {
        measure(path, skipping: skipping).size
    }

    public func measure(_ path: String, skipping: Set<String> = []) -> Measure {
        var result = Measure()
        guard let root = FileIdentity.read(path) else { return result }
        guard root.kind == .directory else {
            result.size = root.kind == .file ? root.allocated : 0
            return result
        }
        result.size = root.allocated
        guard !root.isDataless else { return result }
        var seen = Set<UInt64>()
        var stack = [path]
        while let current = stack.popLast() {
            if Task.isCancelled { return result }
            let (entries, denied) = listing(of: current)
            if denied { result.unreadable.append(current) }
            for entry in entries where !skipping.contains(entry.path) {
                let id = entry.identity
                guard id.device == root.device else { continue }
                if id.kind == .directory {
                    result.size += id.allocated
                    if !id.isDataless { stack.append(entry.path) }
                } else if id.links < 2 || seen.insert(id.inode).inserted {
                    result.size += id.allocated
                }
            }
        }
        return result
    }
}
