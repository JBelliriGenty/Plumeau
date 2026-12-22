import Foundation

/// Parcours en lecture seule : ne suit aucun lien, ne change pas de volume, ne télécharge rien.
public struct DiskWalker: Sendable {
    public init() {}

    public struct Entry: Sendable {
        public let path: String
        public let name: String
        public let identity: FileIdentity
    }

    public func children(of path: String) -> [Entry] {
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: path) else { return [] }
        return names.compactMap { name in
            let full = path == "/" ? "/" + name : path + "/" + name
            guard let identity = FileIdentity.read(full) else { return nil }
            return Entry(path: full, name: name, identity: identity)
        }
    }

    /// Place occupée sur le disque. Un fichier à plusieurs liens physiques ne compte qu'une fois.
    public func allocatedSize(of path: String, skipping: Set<String> = []) -> Int64 {
        guard let root = FileIdentity.read(path) else { return 0 }
        guard root.kind == .directory else { return root.kind == .file ? root.allocated : 0 }
        var total = root.allocated
        var seen = Set<UInt64>()
        var stack = [path]
        while let current = stack.popLast() {
            if Task.isCancelled { return total }
            for entry in children(of: current) where !skipping.contains(entry.path) {
                let id = entry.identity
                guard id.device == root.device else { continue }
                if id.kind == .directory {
                    total += id.allocated
                    if !id.isDataless { stack.append(entry.path) }
                } else if id.links < 2 || seen.insert(id.inode).inserted {
                    total += id.allocated
                }
            }
        }
        return total
    }
}
