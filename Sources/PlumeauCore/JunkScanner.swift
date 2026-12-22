import Foundation

/// Caches, journaux et fichiers de développement que les applis recréent seules.
public struct JunkScanner: Sendable {
    let pathGuard: PathGuard
    let walker = DiskWalker()
    let running: RunningApps
    let now: Date

    public init(pathGuard: PathGuard, running: RunningApps, now: Date = Date()) {
        self.pathGuard = pathGuard; self.running = running; self.now = now
    }

    public static let logAge: TimeInterval = 7 * 86_400
    public static let quietTime: TimeInterval = 86_400

    public func scan() -> [CleanItem] {
        (caches() + logs() + developer()).filter { $0.size > 0 }.sorted { $0.size > $1.size }
    }

    func caches() -> [CleanItem] {
        walker.children(of: pathGuard.home + "/Library/Caches").compactMap { entry in
            guard (try? pathGuard.check(entry.path, purpose: .cache)) != nil else { return nil }
            let inUse = running.isUsing(entry.name)
            let recent = now.timeIntervalSince(entry.identity.modifiedDate) < Self.quietTime
            let known = Self.isRecognizable(entry.name)
            let note = inUse ? "Appli ouverte : fermez-la d'abord."
                : recent ? "Utilisé dans les dernières 24 heures."
                : known ? nil : "Nom non reconnu, à vérifier avant de cocher."
            return CleanItem(path: entry.path, name: entry.name, purpose: .cache,
                             size: walker.allocatedSize(of: entry.path), identity: entry.identity,
                             owner: entry.name, preselected: known && !inUse && !recent, note: note)
        }
    }

    /// Sans identifiant d'appli (« com.editeur.appli »), on ne sait pas à qui est le cache : rien n'est coché d'office.
    static func isRecognizable(_ name: String) -> Bool {
        ["homebrew", "pip", "yarn", "go-build"].contains(name.lowercased())
            || (name.split(separator: ".").count >= 3 && AppScanner.isUsableBundleID(name))
    }

    /// Uniquement des fichiers, un par un, et seulement s'ils ont plus d'une semaine.
    func logs() -> [CleanItem] {
        var items: [CleanItem] = []
        var stack = [pathGuard.home + "/Library/Logs"]
        while let folder = stack.popLast() {
            if Task.isCancelled { return items }
            for entry in walker.children(of: folder) {
                if entry.identity.kind == .directory {
                    if !PathGuard.isAppleOwned(entry.name) { stack.append(entry.path) }
                } else if entry.identity.kind == .file,
                          now.timeIntervalSince(entry.identity.modifiedDate) > Self.logAge,
                          (try? pathGuard.check(entry.path, purpose: .log)) != nil {
                    items.append(CleanItem(path: entry.path, name: entry.name, purpose: .log,
                                           size: entry.identity.allocated, identity: entry.identity,
                                           preselected: true))
                }
            }
        }
        return items
    }

    /// Jamais coché d'office : la recompilation ou le retéléchargement peut être long.
    func developer() -> [CleanItem] {
        PathGuard.developerRoots.flatMap { root in
            walker.children(of: pathGuard.home + "/" + root).compactMap { entry -> CleanItem? in
                guard (try? pathGuard.check(entry.path, purpose: .developer)) != nil else { return nil }
                let xcode = root.contains("Xcode") || root.contains("Simulator")
                return CleanItem(path: entry.path, name: entry.name, purpose: .developer,
                                 size: walker.allocatedSize(of: entry.path), identity: entry.identity,
                                 owner: xcode ? "com.apple.dt.Xcode" : nil,
                                 note: "Sera reconstruit ou retéléchargé au besoin.")
            }
        }
    }
}
