import Foundation

/// Fichiers au contenu strictement identique, du plus ancien au plus récent.
public struct DuplicateGroup: Identifiable, Sendable, Equatable {
    public let items: [CleanItem]
    public var id: String { items[0].path }
    /// Place gagnée en ne gardant qu'un exemplaire.
    public var reclaimable: Int64 { items.dropFirst().reduce(0) { $0 + $1.size } }
}

public struct DuplicateScanner: Sendable {
    let pathGuard: PathGuard
    let walker = DiskWalker()
    let minimumSize: Int64
    let isCloudItem: @Sendable (String) -> Bool

    public init(pathGuard: PathGuard, minimumSize: Int64 = 1_000_000,
                isCloudItem: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.pathGuard = pathGuard; self.minimumSize = minimumSize; self.isCloudItem = isCloudItem
    }

    public func scan() -> [DuplicateGroup] {
        var bySize: [Int64: [CleanItem]] = [:]
        for item in candidates() { bySize[item.identity.size, default: []].append(item) }

        var groups: [DuplicateGroup] = []
        for (_, items) in bySize where items.count > 1 {
            if Task.isCancelled { return [] }
            var byStart: [Data: [CleanItem]] = [:]
            for item in items {
                if let start = Self.start(of: item.path) { byStart[start, default: []].append(item) }
            }
            for (_, similar) in byStart where similar.count > 1 {
                var sets: [[CleanItem]] = []
                for item in similar {
                    if Task.isCancelled { return [] }
                    if let index = sets.firstIndex(where: { Self.sameContent($0[0].path, item.path) }) {
                        sets[index].append(item)
                    } else {
                        sets.append([item])
                    }
                }
                groups += sets.filter { $0.count > 1 }.map { set in
                    DuplicateGroup(items: set.sorted {
                        ($0.identity.modified, $0.path) < ($1.identity.modified, $1.path)
                    })
                }
            }
        }
        return groups.sorted { ($0.reclaimable, $1.id) > ($1.reclaimable, $0.id) }
    }

    /// Les projets de code sont ignorés : leurs copies sont voulues.
    private func candidates() -> [CleanItem] {
        var items: [CleanItem] = []
        guard let homeIdentity = FileIdentity.read(pathGuard.home) else { return [] }
        var seen = Set<UInt64>()
        var stack = walker.children(of: pathGuard.home)
            .filter { $0.identity.kind == .directory && !$0.name.hasPrefix(".")
                && !["library", "applications"].contains($0.name.lowercased()) }
            .map(\.path)
        while let folder = stack.popLast() {
            if Task.isCancelled { return [] }
            let entries = walker.children(of: folder)
            if entries.contains(where: { $0.name == ".git" }) { continue }
            for entry in entries where !entry.name.hasPrefix(".") {
                let id = entry.identity
                guard id.device == homeIdentity.device, !id.isDataless else { continue }
                if id.kind == .directory {
                    if !PathGuard.isPackage(entry.name), entry.name != "node_modules" { stack.append(entry.path) }
                } else if id.kind == .file, id.size >= minimumSize,
                          (try? pathGuard.check(entry.path, purpose: .userFile)) != nil,
                          !isCloudItem(entry.path), seen.insert(id.inode).inserted {
                    items.append(CleanItem(path: entry.path, name: entry.name, purpose: .userFile,
                                           size: id.allocated, identity: id))
                }
            }
        }
        return items
    }

    private static func start(of path: String) -> Data? {
        guard let handle = FileHandle(forReadingAtPath: path) else { return nil }
        defer { try? handle.close() }
        return try? handle.read(upToCount: 4096)
    }

    /// Comparaison octet par octet : aucune empreinte, donc aucune collision possible.
    static func sameContent(_ first: String, _ second: String) -> Bool {
        guard first != second, let a = FileHandle(forReadingAtPath: first) else { return false }
        defer { try? a.close() }
        guard let b = FileHandle(forReadingAtPath: second) else { return false }
        defer { try? b.close() }
        while true {
            // Libère chaque bloc aussitôt : ces fichiers peuvent peser plusieurs gigaoctets.
            let step: Bool? = pooled {
                guard let left = try? a.read(upToCount: 1 << 20) ?? Data(),
                      let right = try? b.read(upToCount: 1 << 20) ?? Data(), left == right else { return false }
                return left.isEmpty ? true : nil
            }
            if let step { return step }
            if Task.isCancelled { return false }
        }
    }

    private static func pooled<T>(_ body: () -> T) -> T {
        #if canImport(Darwin)
        return autoreleasepool(invoking: body)
        #else
        return body()
        #endif
    }
}
