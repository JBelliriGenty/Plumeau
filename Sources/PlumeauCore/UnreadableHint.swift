import Foundation

/// Explique la place que Plumeau ne peut pas mesurer, quand un dossier illisible est connu pour grossir.
public enum UnreadableHint {
    private static let known = [
        SophosCache.path: "Peut-être le cache de Sophos : voir Nettoyage",
        "/Library/Caches/com.sophos.sdr": "Peut-être le cache de Sophos, connu pour gonfler",
    ]

    /// Une petite part inexpliquée n'accuse personne : un cache déjà vidé reste illisible.
    public static func note(for unreadable: [String], size: Int64) -> String {
        for path in unreadable where size >= 20_000_000_000 {
            if let hint = known.first(where: { path == $0.key || path.hasPrefix($0.key + "/") }) { return hint.value }
        }
        return "Dossiers illisibles, autres comptes, instantanés"
    }
}
