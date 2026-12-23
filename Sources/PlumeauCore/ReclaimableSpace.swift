import Foundation

/// Explique la place que macOS compte déjà comme libre, mais qui est encore occupée sur le disque.
public enum ReclaimableSpace {
    /// `snapshots` vient de `tmutil listlocalsnapshots`. Un instantané « dataless » ne retient plus rien.
    public static func label(snapshots: [String]) -> (name: String, note: String) {
        if snapshots.contains(where: { $0.contains("com.apple.TimeMachine") && !$0.contains("(dataless)") }) {
            return ("Time Machine local",
                    "Surtout des fichiers déjà effacés, que Time Machine garde pour pouvoir les restaurer. macOS rend cette place seul, en général sous 24 heures. L'Aperçu la compte donc comme libre.")
        }
        return ("Libérable par macOS",
                "Caches et copies que macOS effacera seul quand la place manquera. L'Aperçu la compte donc comme libre.")
    }
}
