import Foundation

public struct InstalledApp: Identifiable, Sendable, Equatable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let bundleID: String
    public let version: String?
    public let identity: FileIdentity
    /// Installe des composants système : seul le désinstalleur de l'éditeur les retire proprement.
    public let hasSystemComponents: Bool
    /// CFBundleVersion, comparé au flux de mise à jour de l'éditeur.
    public let build: String?
    public let feed: URL?
    public let isFromAppStore: Bool
}

public struct UninstallPlan: Sendable {
    public let app: InstalledApp
    public let bundle: CleanItem
    public let leftovers: [CleanItem]
    /// Restes qui demandent des droits administrateur : montrés, jamais supprimés.
    public let systemLeftovers: [String]
}

public struct AppScanner: Sendable {
    let pathGuard: PathGuard
    let walker = DiskWalker()
    let systemLibrary: String

    public init(pathGuard: PathGuard, systemLibrary: String = "/Library") {
        self.pathGuard = pathGuard; self.systemLibrary = systemLibrary
    }

    public func installedApps() -> [InstalledApp] {
        var apps: [InstalledApp] = []
        for root in pathGuard.applicationRoots {
            for entry in walker.children(of: root) where entry.identity.kind == .directory {
                if entry.name.lowercased().hasSuffix(".app") {
                    if let app = read(entry) { apps.append(app) }
                } else {
                    apps += walker.children(of: entry.path)
                        .filter { $0.identity.kind == .directory && $0.name.lowercased().hasSuffix(".app") }
                        .compactMap(read)
                }
            }
        }
        return apps.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func read(_ entry: DiskWalker.Entry) -> InstalledApp? {
        guard let data = FileManager.default.contents(atPath: entry.path + "/Contents/Info.plist"),
              let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
              let bundleID = plist["CFBundleIdentifier"] as? String,
              Self.isUsableBundleID(bundleID), !PathGuard.isAppleOwned(bundleID)
        else { return nil }
        let components = ["Contents/Library/SystemExtensions", "Contents/Library/LaunchDaemons",
                          "Contents/Library/LaunchServices"]
            .contains { !walker.children(of: entry.path + "/" + $0).isEmpty }
        return InstalledApp(path: entry.path, name: (entry.name as NSString).deletingPathExtension,
                            bundleID: bundleID, version: plist["CFBundleShortVersionString"] as? String,
                            identity: entry.identity, hasSystemComponents: components,
                            build: plist["CFBundleVersion"] as? String,
                            feed: (plist["SUFeedURL"] as? String).flatMap(URL.init(string:)).flatMap { $0.scheme == "https" ? $0 : nil },
                            isFromAppStore: FileIdentity.read(entry.path + "/Contents/_MASReceipt/receipt") != nil)
    }

    /// Un identifiant trop court ou exotique ferait correspondre les fichiers d'autres applis.
    static func isUsableBundleID(_ id: String) -> Bool {
        let parts = id.split(separator: ".", omittingEmptySubsequences: false)
        return parts.count >= 2 && id.count >= 6 && parts.allSatisfy { part in
            !part.isEmpty && part.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "-" || $0 == "_") }
        }
    }

    public func plan(for app: InstalledApp, installed: [InstalledApp]) -> UninstallPlan {
        let bundle = CleanItem(path: app.path, name: app.name + ".app", purpose: .appBundle,
                               size: walker.allocatedSize(of: app.path), identity: app.identity,
                               owner: app.bundleID, preselected: true)
        let others = installed.filter { $0.path != app.path }
        // Une autre copie de la même appli utilise encore ces données.
        if others.contains(where: { $0.bundleID.lowercased() == app.bundleID.lowercased() }) {
            return UninstallPlan(app: app, bundle: bundle, leftovers: [], systemLeftovers: [])
        }
        let otherIDs = others.map(\.bundleID)
        let otherNames = Set(others.map { $0.name.lowercased() })

        var leftovers: [CleanItem] = []
        for folder in PathGuard.leftoverFolders {
            for entry in walker.children(of: pathGuard.home + "/Library/" + folder) {
                guard (try? pathGuard.check(entry.path, purpose: .leftover)) != nil,
                      let match = Self.match(entry.name, folder: folder, app: app,
                                             otherIDs: otherIDs, otherNames: otherNames)
                else { continue }
                leftovers.append(CleanItem(
                    path: entry.path, name: folder + "/" + entry.name, purpose: .leftover,
                    size: walker.allocatedSize(of: entry.path), identity: entry.identity,
                    owner: app.bundleID, preselected: match == .exact,
                    note: match == .exact ? nil : "Lien probable, à vérifier avant de cocher."))
            }
        }

        var system: [String] = []
        for folder in ["Application Support", "LaunchAgents", "LaunchDaemons", "PrivilegedHelperTools", "Preferences"] {
            for entry in walker.children(of: systemLibrary + "/" + folder)
            where Self.match(entry.name, folder: folder, app: app, otherIDs: otherIDs, otherNames: otherNames) != nil {
                system.append(entry.path)
            }
        }
        return UninstallPlan(app: app, bundle: bundle, leftovers: leftovers.sorted { $0.size > $1.size },
                             systemLeftovers: system.sorted())
    }

    enum Match { case exact, probable }

    /// Exact : le nom est l'identifiant de l'appli. Probable : composant, groupe partagé ou simple nom.
    static func match(_ fileName: String, folder: String, app: InstalledApp,
                      otherIDs: [String], otherNames: Set<String>) -> Match? {
        var name = fileName.lowercased()
        for suffix in [".savedstate", ".plist", ".binarycookies"] where name.hasSuffix(suffix) {
            name.removeLast(suffix.count)
            break
        }
        let id = app.bundleID.lowercased()
        if name == id { return folder == "Group Containers" ? .probable : .exact }

        func related(_ candidate: String) -> Bool {
            name.hasPrefix(candidate + ".") || (folder == "Group Containers" && name.hasSuffix("." + candidate))
        }
        // Le fichier d'une autre appli installée, au nom plus précis, ne nous appartient pas.
        let claimed = otherIDs.map { $0.lowercased() }
            .contains { (name == $0 || related($0)) && $0.count > id.count }
        if claimed { return nil }
        if related(id) { return .probable }
        if name == app.name.lowercased(), !otherNames.contains(name),
           folder == "Application Support" || folder == "Logs" || folder == "Caches" {
            return .probable
        }
        return nil
    }
}
