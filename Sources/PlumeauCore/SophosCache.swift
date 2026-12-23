import Foundation

/// Cache de CryptoGuard, la protection de Sophos contre les rançongiciels. De fausses alertes peuvent le faire gonfler.
/// Seule exception aux règles de Plumeau : il faut les droits administrateur, et le contenu est effacé sans corbeille.
/// Chemin et commandes sont fixes et suivent la fiche de Sophos.
public enum SophosCache {
    public static let path = "/Library/Caches/com.sophos.cg"
    public static let help = URL(string: "https://support.home.sophos.com/hc/en-us/articles/360000129706-Sophos-Home-Known-Issues")!

    public enum Action: Sendable { case measure, empty }

    public struct Result: Equatable, Sendable {
        /// Place encore occupée, en octets.
        public let size: Int64
        /// Faux si des fichiers n'ont pas pu être effacés.
        public let complete: Bool
    }

    public enum Problem: Error, Equatable, LocalizedError {
        case cancelled, unexpectedFolder, unexpectedOwner, protected, failed(String)

        public var errorDescription: String? {
            switch self {
            case .cancelled: return "Annulé. Rien n'a été fait."
            case .unexpectedFolder: return "Le dossier de Sophos est absent ou n'a pas la forme attendue. Rien n'a été fait."
            case .unexpectedOwner: return "Le dossier de Sophos appartient à un compte d'utilisateur, pas au système. Par prudence, rien n'a été fait."
            case .protected: return "macOS ou Sophos protège ce dossier. Rien n'a été effacé. Plumeau s'est arrêté et n'essaie pas de contourner cette protection."
            case .failed(let text): return "Échec : \(text)"
            }
        }
    }

    /// `/Library/Caches` est ouvert à tous : le dossier doit être un vrai dossier, et appartenir à root ou à un compte
    /// de service, comme celui de Sophos. Sur macOS, les comptes d'utilisateur commencent à 500.
    public static func script(_ action: Action) -> String {
        script(action, path: path, ownersBelow: 500)
    }

    static func script(_ action: Action, path: String, ownersBelow limit: Int) -> String {
        var lines = [
            "export LC_ALL=C PATH=/usr/bin:/bin:/usr/sbin:/sbin",
            "p=\(path)",
            "[ -d \"$p\" ] && [ ! -L \"$p\" ] || exit 3",
            "[ \"$(stat -f %u \"$p\")\" -lt \(limit) ] || exit 5",
            "ls \"$p\" >/dev/null 2>&1 || exit 4",
            "r=0",
        ]
        if action == .empty {
            lines += [
                "[ -z \"$(chflags -R nouchg,noschg \"$p\" 2>&1 | grep -m1 'not permitted')\" ] || exit 4",
                // Dès ici des fichiers partent : un refus compte comme « en partie », jamais comme « rien n'a été fait ».
                "find -x \"$p\" -mindepth 1 -delete >/dev/null 2>&1",
                "[ -z \"$(ls -A \"$p\")\" ] || r=1",
            ]
        }
        lines.append("echo \"$(du -skx \"$p\" 2>/dev/null | cut -f1) $r\"")
        return lines.joined(separator: "\n")
    }

    /// Demande de mot de passe faite par macOS : Plumeau ne le voit pas.
    public static func appleScript(_ action: Action) -> String {
        let prompt = action == .measure ? "Plumeau veut mesurer le cache de Sophos." : "Plumeau veut vider le cache de Sophos, définitivement."
        let quoted = script(action).replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        return "do shell script \"\(quoted)\" with prompt \"\(prompt)\" with administrator privileges"
    }

    /// Lit la réponse d'`osascript`, dont les erreurs finissent par leur numéro entre parenthèses.
    public static func parse(status: Int32, text: String) throws -> Result {
        guard status == 0 else {
            if text.hasSuffix("(-128)") { throw Problem.cancelled }
            if text.hasSuffix("(3)") { throw Problem.unexpectedFolder }
            if text.hasSuffix("(4)") { throw Problem.protected }
            if text.hasSuffix("(5)") { throw Problem.unexpectedOwner }
            throw Problem.failed(text)
        }
        let fields = text.split(separator: " ")
        guard fields.count == 2, let kilobytes = Int64(fields[0]), kilobytes >= 0, kilobytes < Int64.max / 1024 else {
            throw Problem.failed("réponse illisible.")
        }
        return Result(size: kilobytes * 1024, complete: fields[1] == "0")
    }

    /// Le journal est écrit avant : sans journal, rien n'est effacé.
    public static func empty(measured: Int64, journal: Journal, run: () throws -> Result) throws -> Result {
        var entry = JournalEntry(id: UUID(), date: Date(), originalPath: path, purpose: .cache, size: measured, state: .started)
        try journal.append(entry)
        do {
            let result = try run()
            entry.state = .emptied
            if !result.complete { entry.message = "en partie" }
            try? journal.append(entry)
            return result
        } catch {
            entry.state = .failed
            entry.message = error.localizedDescription
            try? journal.append(entry)
            throw error
        }
    }
}
