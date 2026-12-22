import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

public struct Browser: Sendable {
    struct Trace: Sendable {
        let file: String
        let title: String
        var note: String?
    }

    enum Profiles: Sendable { case none, chromium, uuid, any }

    /// Un dossier, relatif au dossier personnel, et les seuls fichiers permis dans ce dossier ou ses profils.
    struct Location: Sendable {
        let root: String
        let profiles: Profiles
        let traces: [Trace]

        func isProfile(_ name: String) -> Bool {
            switch profiles {
            case .none: return false
            case .chromium: return name == "Default" || name.hasPrefix("Profile ")
            case .uuid: return UUID(uuidString: name) != nil
            case .any: return !name.hasPrefix(".")
            }
        }
    }

    public let name: String
    public let bundleID: String
    let locations: [Location]

    private static let signsOut = "Vous serez déconnecté des sites."

    private static func chromium(_ name: String, _ bundleID: String, _ folder: String) -> Browser {
        Browser(name: name, bundleID: bundleID, locations: [
            Location(root: "Library/Application Support/" + folder, profiles: .chromium, traces: [
                Trace(file: "History", title: "Historique"),
                Trace(file: "Top Sites", title: "Sites les plus visités"),
                Trace(file: "Network/Cookies", title: "Cookies", note: signsOut),
                Trace(file: "Cookies", title: "Cookies", note: signsOut),
            ]),
        ])
    }

    private static let safariData = "Library/Containers/com.apple.Safari/Data/Library/"
    private static let safariHistory = Trace(
        file: "History.db", title: "Historique",
        note: "Avec iCloud, il peut revenir : effacez-le alors depuis le menu Historique de Safari.")

    public static let safari = Browser(name: "Safari", bundleID: "com.apple.Safari", locations: [
        // Favoris, liste de lecture et réglages sont dans le même dossier : ils n'apparaissent pas ici.
        Location(root: "Library/Safari", profiles: .none, traces: [
            safariHistory,
            Trace(file: "Downloads.plist", title: "Liste des téléchargements", note: "Les fichiers téléchargés restent en place."),
            Trace(file: "RecentlyClosedTabs.plist", title: "Onglets fermés récemment"),
        ]),
        Location(root: "Library/Safari/Profiles", profiles: .uuid, traces: [safariHistory]),
        Location(root: safariData + "Cookies", profiles: .none, traces: [
            Trace(file: "Cookies.binarycookies", title: "Cookies", note: signsOut),
        ]),
        Location(root: safariData + "WebKit/WebsiteDataStore", profiles: .uuid, traces: [
            Trace(file: "Cookies/Cookies.binarycookies", title: "Cookies", note: signsOut),
        ]),
    ])

    public static let all = [
        safari,
        chromium("Chrome", "com.google.Chrome", "Google/Chrome"),
        chromium("Edge", "com.microsoft.edgemac", "Microsoft Edge"),
        chromium("Brave", "com.brave.Browser", "BraveSoftware/Brave-Browser"),
        chromium("Vivaldi", "com.vivaldi.Vivaldi", "Vivaldi"),
        chromium("Arc", "company.thebrowser.Browser", "Arc/User Data"),
        // L'historique de Firefox partage son fichier avec les favoris : on n'y touche pas.
        Browser(name: "Firefox", bundleID: "org.mozilla.firefox", locations: [
            Location(root: "Library/Application Support/Firefox/Profiles", profiles: .any, traces: [
                Trace(file: "cookies.sqlite", title: "Cookies", note: signsOut),
                Trace(file: "formhistory.sqlite", title: "Saisies dans les formulaires"),
            ]),
        ]),
    ]

    /// Fichiers annexes de SQLite. Le journal « -wal » part en premier : resté seul, il abîmerait la base suivante.
    static let companionSuffixes = ["-wal", "-journal", "-shm"]

    struct Match { let browser: Browser; let location: Location; let trace: Trace; let profile: String? }

    /// Retrouve la trace décrite par un chemin, relatif au dossier personnel. `nil` si elle n'est pas dans la liste.
    static func match(_ relative: String) -> Match? {
        for browser in all {
            for location in browser.locations where relative.hasPrefix(location.root + "/") {
                var rest = String(relative.dropFirst(location.root.count + 1))
                var profile: String?
                if location.profiles != .none {
                    guard let slash = rest.firstIndex(of: "/") else { continue }
                    let name = String(rest[..<slash])
                    guard location.isProfile(name) else { continue }
                    profile = name
                    rest = String(rest[rest.index(after: slash)...])
                }
                if let trace = location.traces.first(where: { $0.file == rest }) {
                    return Match(browser: browser, location: location, trace: trace, profile: profile)
                }
            }
        }
        return nil
    }

    static func matchIncludingCompanions(_ relative: String) -> Match? {
        if let match = match(relative) { return match }
        for suffix in companionSuffixes where relative.hasSuffix(suffix) { return match(String(relative.dropLast(suffix.count))) }
        return nil
    }
}

/// Traces laissées par les navigateurs. Rien n'est coché d'office.
public struct PrivacyScanner: Sendable {
    let pathGuard: PathGuard
    let running: RunningApps

    public init(pathGuard: PathGuard, running: RunningApps) {
        self.pathGuard = pathGuard; self.running = running
    }

    /// macOS cache les données de Safari aux applis sans « Accès complet au disque ».
    public var isSafariHidden: Bool {
        Browser.safari.locations.contains { location in
            let descriptor = open(pathGuard.home + "/" + location.root, O_RDONLY)
            if descriptor >= 0 { close(descriptor); return false }
            return errno == EPERM || errno == EACCES
        }
    }

    public func scan() -> [CleanItem] {
        Browser.all.flatMap { browser -> [CleanItem] in
            let open = running.isUsing(browser.bundleID)
            return browser.locations.flatMap { location -> [CleanItem] in
                let root = pathGuard.home + "/" + location.root
                let folders: [(path: String, profile: String?)] = location.profiles == .none
                    ? [(root, nil)]
                    : DiskWalker().children(of: root)
                        .filter { $0.identity.kind == .directory && location.isProfile($0.name) }
                        .sorted { $0.name < $1.name }
                        .map { ($0.path, $0.name) }
                return folders.flatMap { folder in
                    location.traces.compactMap { item(browser, $0, in: folder.path, profile: folder.profile, open: open) }
                }
            }
        }
    }

    private func item(_ browser: Browser, _ trace: Browser.Trace, in folder: String, profile: String?, open: Bool) -> CleanItem? {
        let path = folder + "/" + trace.file
        guard let identity = try? pathGuard.check(path, purpose: .privacy) else { return nil }
        let companions = Browser.companionSuffixes.compactMap { FileIdentity.read(path + $0)?.allocated }
        var name = browser.name
        if let profile, profile != "Default" { name += ", profil \(UUID(uuidString: profile) == nil ? profile : String(profile.prefix(8)))" }
        return CleanItem(path: path, name: "\(name) : \(trace.title)", purpose: .privacy,
                         size: companions.reduce(identity.allocated, +), identity: identity, owner: browser.bundleID,
                         note: [open ? "Navigateur ouvert : fermez-le d'abord." : nil, trace.note].compactMap { $0 }.joined(separator: " ").nilIfEmpty)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self
    }
}
