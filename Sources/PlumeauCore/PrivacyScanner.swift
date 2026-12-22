import Foundation

public struct Browser: Sendable {
    public let name: String
    public let bundleID: String
    let folder: String
    /// Fichiers permis, et eux seuls, avec leur description.
    let traces: [String: String]

    func isProfile(_ name: String) -> Bool {
        folder == Self.firefoxFolder || name == "Default" || name.hasPrefix("Profile ")
    }

    static let firefoxFolder = "Firefox/Profiles"

    private static let chromium = [
        "History": "Historique", "Top Sites": "Sites les plus visités",
        "Network/Cookies": "Cookies : vous serez déconnecté des sites",
        "Cookies": "Cookies : vous serez déconnecté des sites",
    ]

    public static let all = [
        Browser(name: "Chrome", bundleID: "com.google.Chrome", folder: "Google/Chrome", traces: chromium),
        Browser(name: "Edge", bundleID: "com.microsoft.edgemac", folder: "Microsoft Edge", traces: chromium),
        Browser(name: "Brave", bundleID: "com.brave.Browser", folder: "BraveSoftware/Brave-Browser", traces: chromium),
        Browser(name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi", folder: "Vivaldi", traces: chromium),
        Browser(name: "Arc", bundleID: "company.thebrowser.Browser", folder: "Arc/User Data", traces: chromium),
        // L'historique de Firefox partage son fichier avec les favoris : on n'y touche pas.
        Browser(name: "Firefox", bundleID: "org.mozilla.firefox", folder: firefoxFolder, traces: [
            "cookies.sqlite": "Cookies : vous serez déconnecté des sites",
            "formhistory.sqlite": "Saisies dans les formulaires",
        ]),
    ]
}

/// Traces laissées par les navigateurs. Rien n'est coché d'office.
public struct PrivacyScanner: Sendable {
    let pathGuard: PathGuard
    let running: RunningApps

    public init(pathGuard: PathGuard, running: RunningApps) {
        self.pathGuard = pathGuard; self.running = running
    }

    public func scan() -> [CleanItem] {
        Browser.all.flatMap { browser -> [CleanItem] in
            let root = pathGuard.home + "/Library/Application Support/" + browser.folder
            let open = running.isUsing(browser.bundleID)
            return DiskWalker().children(of: root)
                .filter { $0.identity.kind == .directory && browser.isProfile($0.name) }
                .sorted { $0.name < $1.name }
                .flatMap { profile in
                    browser.traces.sorted { $0.key < $1.key }.compactMap { file, label -> CleanItem? in
                        let path = profile.path + "/" + file
                        guard let identity = try? pathGuard.check(path, purpose: .privacy), !hasPendingWrites(path)
                        else { return nil }
                        return CleanItem(path: path, name: "\(browser.name), \(profile.name)", purpose: .privacy,
                                         size: identity.allocated, identity: identity, owner: browser.bundleID,
                                         note: open ? "Navigateur ouvert : fermez-le d'abord." : label)
                    }
                }
        }
    }

    private func hasPendingWrites(_ path: String) -> Bool {
        ["-wal", "-journal"].contains { (FileIdentity.read(path + $0)?.size ?? 0) > 0 }
    }
}
