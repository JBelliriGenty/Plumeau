import Foundation

/// Gros fichiers des dossiers personnels. Rien n'est jamais coché d'office.
public struct LargeFileScanner: Sendable {
    let pathGuard: PathGuard
    let walker = DiskWalker()
    let minimumSize: Int64
    /// Vrai si le fichier est synchronisé (iCloud) ; fourni par l'appli, qui a accès à cette information.
    let isCloudItem: @Sendable (String) -> Bool

    public init(pathGuard: PathGuard, minimumSize: Int64 = 100_000_000,
                isCloudItem: @escaping @Sendable (String) -> Bool = { _ in false }) {
        self.pathGuard = pathGuard; self.minimumSize = minimumSize; self.isCloudItem = isCloudItem
    }

    public func scan() -> [CleanItem] {
        var items: [CleanItem] = []
        guard let homeIdentity = FileIdentity.read(pathGuard.home) else { return [] }
        var stack = walker.children(of: pathGuard.home)
            .filter { $0.identity.kind == .directory && !$0.name.hasPrefix(".")
                && !["library", "applications"].contains($0.name.lowercased()) }
            .map(\.path)
        while let folder = stack.popLast() {
            if Task.isCancelled { break }
            for entry in walker.children(of: folder) where !entry.name.hasPrefix(".") {
                guard entry.identity.device == homeIdentity.device, !entry.identity.isDataless else { continue }
                if entry.identity.kind == .directory {
                    if !PathGuard.isPackage(entry.name) { stack.append(entry.path) }
                } else if entry.identity.kind == .file, entry.identity.allocated >= minimumSize,
                          (try? pathGuard.check(entry.path, purpose: .userFile)) != nil,
                          !isCloudItem(entry.path) {
                    items.append(CleanItem(path: entry.path, name: entry.name, purpose: .userFile,
                                           size: entry.identity.allocated, identity: entry.identity))
                }
            }
        }
        return items.sorted { $0.size > $1.size }
    }
}
