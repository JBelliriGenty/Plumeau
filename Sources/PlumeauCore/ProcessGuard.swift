import Foundation

/// Dit quels processus Plumeau accepte d'arrêter.
public enum ProcessGuard {
    /// Leur arrêt ferme la session en cours, ou bloque le Mac.
    static let session: Set<String> = ["kernel_task", "launchd", "loginwindow", "windowserver", "runningboardd", "logd"]
    static let security = ["wazuh", "sophos"]

    /// Raison du refus, ou `nil` si l'arrêt est permis. `user` est le compte qui lance Plumeau, `own` son processus.
    public static func refusal(pid: Int32, owner: UInt32?, path: String, user: UInt32, own: Int32) -> String? {
        if pid == own { return "C'est Plumeau." }
        let folded = path.lowercased()
        if pid <= 1 || session.contains((folded as NSString).lastPathComponent) { return "Indispensable à macOS." }
        if security.contains(where: folded.contains) { return "Logiciel de sécurité." }
        guard let owner else { return "Compte inconnu." }
        return owner == user ? nil : "Appartient à macOS ou à un autre compte."
    }
}
