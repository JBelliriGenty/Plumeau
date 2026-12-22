import Foundation

/// Explique la place que Plumeau ne peut pas mesurer, quand un dossier illisible est connu pour grossir.
public enum UnreadableHint {
    private static let known = [
        "/Library/Caches/com.sophos.cg": "Peut-être le cache de Sophos, connu pour gonfler",
        "/Library/Caches/com.sophos.sdr": "Peut-être le cache de Sophos, connu pour gonfler",
    ]

    public static func note(for unreadable: [String]) -> String {
        for path in unreadable {
            if let hint = known.first(where: { path == $0.key || path.hasPrefix($0.key + "/") }) { return hint.value }
        }
        return "Dossiers illisibles, autres comptes, instantanés"
    }
}
