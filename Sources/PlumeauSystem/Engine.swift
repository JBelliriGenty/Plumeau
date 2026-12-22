import Foundation
import PlumeauCore

/// Point de départ commun à l'interface et à la commande : même garde, même journal, même corbeille.
public struct Engine: Sendable {
    public let home: String
    public let pathGuard: PathGuard
    public let journal: Journal
    public let cleaner: Cleaner

    public init() {
        var home = NSHomeDirectory()
        var roots: [String]?
        #if DEBUG
        // Essais seulement : travailler sur un faux dossier personnel.
        if let fake = ProcessInfo.processInfo.environment["PLUMEAU_HOME"] {
            home = fake
            roots = [fake + "/Applications"]
        }
        #endif
        self.home = home
        let pathGuard = PathGuard(home: home, applicationRoots: roots)
        self.pathGuard = pathGuard
        let journal = Journal(url: URL(fileURLWithPath: home + "/Library/Application Support/Plumeau/journal.jsonl"))
        self.journal = journal
        cleaner = Cleaner(pathGuard: pathGuard, journal: journal, trasher: SystemTrash(),
                          running: { SystemProbe.runningApps() }, isOpen: { SystemProbe.isOpen($0) })
    }

    public static let isCloudItem: @Sendable (String) -> Bool = {
        FileManager.default.isUbiquitousItem(at: URL(fileURLWithPath: $0))
    }

    public static var linkCommand: String {
        "sudo mkdir -p /usr/local/bin && sudo ln -sf '\(Bundle.main.bundlePath)/Contents/Helpers/plumeau' /usr/local/bin/plumeau"
    }
}
