import Foundation
#if canImport(Darwin)
import Darwin
#else
import Glibc
#endif

/// Ce que l'utilisateur est en train de faire : chaque usage a son propre périmètre.
public enum Purpose: String, Codable, Sendable {
    case cache, log, developer, appBundle, leftover, userFile, privacy
}

public enum GuardError: Error, Equatable, LocalizedError {
    case malformedPath, outsideScope, protectedPath, symbolicLink, missing
    case wrongKind, otherVolume, notOwner, changedSinceScan, inUse, fileOpen, cloudItem

    public var errorDescription: String? {
        switch self {
        case .malformedPath: return "Chemin invalide."
        case .outsideScope: return "Hors du périmètre autorisé pour cette action."
        case .protectedPath: return "Emplacement protégé."
        case .symbolicLink: return "Le chemin passe par un lien symbolique."
        case .missing: return "L'élément n'existe plus."
        case .wrongKind: return "Type d'élément inattendu."
        case .otherVolume: return "L'élément est sur un autre volume."
        case .notOwner: return "L'élément appartient à un autre utilisateur."
        case .changedSinceScan: return "L'élément a changé depuis l'analyse."
        case .inUse: return "L'appli concernée est ouverte."
        case .fileOpen: return "Un programme utilise encore ce fichier. Quittez le navigateur, puis réessayez."
        case .cloudItem: return "Élément synchronisé dans le nuage : le retirer l'effacerait partout."
        }
    }
}

/// Seul point de passage avant une suppression. Tout ce qui n'est pas explicitement permis est refusé.
public struct PathGuard: Sendable {
    public let home: String
    public let applicationRoots: [String]

    public init(home: String, applicationRoots: [String]? = nil) {
        self.home = home
        self.applicationRoots = applicationRoots ?? ["/Applications", home + "/Applications"]
    }

    public static let leftoverFolders = [
        "Application Support", "Caches", "Preferences", "Containers", "Group Containers",
        "Saved Application State", "HTTPStorages", "WebKit", "Logs", "LaunchAgents",
        "Application Scripts", "Cookies",
    ]

    public static let developerRoots = [
        "Library/Developer/Xcode/DerivedData",
        "Library/Developer/CoreSimulator/Caches",
        ".npm/_cacache",
    ]

    /// Jamais touchés, quel que soit l'usage.
    static let protectedInHome = [
        "Library/Keychains", "Library/Mail", "Library/Messages", "Library/Mobile Documents",
        "Library/CloudStorage", "Library/Accounts", "Library/Calendars", "Library/Safari",
        "Library/Photos", "Library/IdentityServices", "Library/Application Support/AddressBook",
        "Library/Application Support/MobileSync", "Library/Application Support/CloudDocs",
        "Library/Application Support/Plumeau",
        "Library/Caches/CloudKit", "Library/Caches/FamilyCircle",
        ".ssh", ".gnupg", ".config", ".Trash",
    ]

    /// Caches de macOS dont le nom ne commence pas par « com.apple ».
    static let appleCaches: Set<String> = [
        "geoservices", "passkit", "cloudkit", "familycircle", "askpermissiond", "gamekit", "maps", "metadata",
        "tokencache", "sirittsservice", "mediaanalysisd", "knowledge-agent", "applemediaservices", "icloud",
        "akd", "ckpttokencache", "storekit", "storedownloadd", "storeaccountd", "temporaryitems",
    ]

    /// Dossiers qui se présentent comme un seul document : on n'y fouille pas.
    public static let packageExtensions: Set<String> = [
        "app", "photoslibrary", "photolibrary", "musiclibrary", "tvlibrary", "imovielibrary",
        "fcpbundle", "logicx", "band", "sparsebundle", "rtfd", "pages", "numbers", "key",
        "bundle", "framework", "plugin", "kext", "xcodeproj", "xcworkspace", "utm", "pvm",
        "vmwarevm", "vbox", "backupbundle", "aplibrary", "lrlibrary", "lrdata", "dtbase2",
    ]

    func roots(for purpose: Purpose) -> [String] {
        switch purpose {
        case .cache: return [home + "/Library/Caches"]
        case .log: return [home + "/Library/Logs"]
        case .developer: return Self.developerRoots.map { home + "/" + $0 }
        case .appBundle: return applicationRoots
        case .leftover: return Self.leftoverFolders.map { home + "/Library/" + $0 }
        case .userFile: return [home]
        case .privacy: return Browser.all.flatMap(\.locations).map { home + "/" + $0.root }
        }
    }

    /// Valide `path` et renvoie son identité actuelle.
    @discardableResult
    public func check(_ path: String, purpose: Purpose, expected: FileIdentity? = nil) throws -> FileIdentity {
        // 1. Forme : absolu, sans « . », « .. », double barre ni octet nul.
        guard path.hasPrefix("/"), !path.utf8.contains(0) else { throw GuardError.malformedPath }
        let parts = path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
        guard !parts.isEmpty, !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else {
            throw GuardError.malformedPath
        }

        // 2. Périmètre : strictement sous une racine permise, jamais la racine elle-même.
        guard let root = roots(for: purpose).first(where: { path.hasPrefix($0 + "/") }) else {
            throw GuardError.outsideScope
        }
        let relative = path.dropFirst(root.count + 1).split(separator: "/").map(String.init)
        guard let last = relative.last else { throw GuardError.outsideScope }

        // 3. Protections, sans tenir compte de la casse (APFS l'ignore par défaut).
        // Les navigateurs rangent favoris et mots de passe à côté des traces : seule une liste fermée de fichiers
        // est permise, y compris dans le dossier de Safari, protégé pour tous les autres usages.
        if purpose == .privacy, Browser.matchIncludingCompanions(String(path.dropFirst(home.count + 1))) == nil {
            throw GuardError.protectedPath
        }
        let folded = path.lowercased()
        for item in Self.protectedInHome where purpose != .privacy {
            let protected = (home + "/" + item).lowercased()
            if folded == protected || folded.hasPrefix(protected + "/") || protected.hasPrefix(folded + "/") {
                throw GuardError.protectedPath
            }
        }

        // 4. Règles propres à chaque usage.
        switch purpose {
        case .cache, .leftover:
            guard relative.count == 1 else { throw GuardError.outsideScope }
            if Self.isAppleOwned(last) || (purpose == .cache && Self.appleCaches.contains(last.lowercased())) {
                throw GuardError.protectedPath
            }
        case .log:
            if let first = relative.first, Self.isAppleOwned(first) { throw GuardError.protectedPath }
        case .developer:
            break
        case .privacy:
            break // Déjà limité à une liste fermée, plus haut.
        case .appBundle:
            guard relative.count <= 2, last.lowercased().hasSuffix(".app"),
                  !relative.dropLast().contains(where: { $0.lowercased().hasSuffix(".app") })
            else { throw GuardError.outsideScope }
        case .userFile:
            guard relative.count >= 2, let first = relative.first?.lowercased(),
                  first != "library", first != "applications",
                  !relative.contains(where: { $0.hasPrefix(".") })
            else { throw GuardError.protectedPath }
            if relative.dropLast().contains(where: { Self.isPackage($0) }) { throw GuardError.protectedPath }
        }

        // 5. État réel sur le disque.
        guard let identity = FileIdentity.read(path) else { throw GuardError.missing }
        guard identity.kind != .symlink else { throw GuardError.symbolicLink }
        try checkNoSymlink(root: root, parents: Array(relative.dropLast()))
        if identity.isDataless { throw GuardError.cloudItem }

        switch purpose {
        case .appBundle:
            guard identity.kind == .directory else { throw GuardError.wrongKind }
        case .userFile, .privacy:
            guard identity.kind == .file else { throw GuardError.wrongKind }
        default:
            guard identity.kind == .file || identity.kind == .directory else { throw GuardError.wrongKind }
        }

        // Une appli peut appartenir à root ; tout le reste doit être à l'utilisateur.
        if purpose != .appBundle, identity.owner != UInt32(getuid()) { throw GuardError.notOwner }
        guard let rootIdentity = FileIdentity.read(root), rootIdentity.device == identity.device else {
            throw GuardError.otherVolume
        }

        // 6. Rien n'a été remplacé depuis l'analyse.
        if let expected, !expected.isSameObject(as: identity) { throw GuardError.changedSinceScan }
        return identity
    }

    /// Aucun dossier entre le dossier personnel (ou /Applications) et l'élément ne doit être un lien.
    private func checkNoSymlink(root: String, parents: [String]) throws {
        let base = root == home || root.hasPrefix(home + "/") ? home : root
        var current = base
        var components = root.dropFirst(base.count).split(separator: "/").map(String.init)
        components += parents
        if base != home, FileIdentity.read(base)?.kind == .symlink { throw GuardError.symbolicLink }
        for component in components {
            current += "/" + component
            guard let identity = FileIdentity.read(current) else { throw GuardError.missing }
            guard identity.kind == .directory else { throw GuardError.symbolicLink }
        }
    }

    public static func isAppleOwned(_ name: String) -> Bool {
        let folded = name.lowercased()
        return folded == "apple" || folded.hasPrefix("com.apple.") || folded == "com.apple"
            || folded.hasPrefix("group.com.apple.") || folded.contains(".com.apple.")
            || folded.hasPrefix("systemgroup.")
    }

    public static func isPackage(_ name: String) -> Bool {
        packageExtensions.contains((name as NSString).pathExtension.lowercased())
    }
}
