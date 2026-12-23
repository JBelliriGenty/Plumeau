import Foundation

public struct UsageError: Error, Equatable, LocalizedError {
    public let text: String
    public init(_ text: String) { self.text = text }
    public var errorDescription: String? { text }
}

/// Lecture des arguments de la commande `plumeau`. Tout argument inconnu est une erreur.
public struct CommandOptions: Equatable, Sendable {
    public enum Command: String, CaseIterable, Sendable {
        case etat, processus, arreter, reseau, ports, nettoyer, gros, doublons, traces, applis, desinstaller, maj, carte
        case sophos, demarrage, entretien, securite, historique, restaurer, version, aide

        /// Commandes qui peuvent mettre des fichiers à la corbeille.
        public var removes: Bool { [.nettoyer, .gros, .doublons, .traces, .desinstaller].contains(self) }
        /// `--tout` n'a pas de sens pour des documents ou des sessions ouvertes : il faut les nommer.
        var allowsAll: Bool { [.nettoyer, .doublons, .desinstaller].contains(self) }
        var arguments: ClosedRange<Int> {
            switch self {
            case .desinstaller, .restaurer, .arreter: return 1...1
            case .carte, .entretien, .processus, .ports, .version, .sophos, .aide: return 0...1
            case .demarrage: return 0...2
            default: return 0...0
            }
        }
    }

    public var command: Command = .aide
    public var arguments: [String] = []
    public var apply = false
    public var all = false
    public var force = false
    public var json = false
    public var minimumMB: Int64?
    public var only: [String] = []

    public static func parse(_ raw: [String], currentDirectory: String) throws -> CommandOptions {
        var options = CommandOptions()
        var rest = raw[...]
        guard let first = rest.popFirst() else { return options }
        if ["-h", "--help", "--aide"].contains(first) { return options }
        guard let command = Command(rawValue: first) else { throw UsageError("Commande inconnue : \(first)") }
        options.command = command
        while let argument = rest.popFirst() {
            switch argument {
            case "--appliquer": options.apply = true
            case "--tout": options.all = true
            case "--forcer": options.force = true
            case "--json": options.json = true
            case "--min":
                guard let text = rest.popFirst(), let value = Int64(text), (1...1_000_000).contains(value) else {
                    throw UsageError("--min attend une taille en Mo.")
                }
                options.minimumMB = value
            case "--seulement":
                guard let path = rest.popFirst(), !path.isEmpty, !path.hasPrefix("--") else {
                    throw UsageError("--seulement attend un chemin.")
                }
                options.only.append(path.hasPrefix("/") ? path : currentDirectory + "/" + path)
            case "-h", "--help", "--aide":
                return CommandOptions()
            default:
                if argument.hasPrefix("-") { throw UsageError("Option inconnue : \(argument)") }
                options.arguments.append(argument)
            }
        }
        guard command.arguments.contains(options.arguments.count) else {
            throw UsageError("Nombre d'arguments incorrect pour « \(command.rawValue) ».")
        }
        if command == .sophos {
            guard options.arguments.isEmpty || ["mesurer", "vider"].contains(options.arguments[0]) else {
                throw UsageError("« sophos » accepte mesurer ou vider.")
            }
            if options.apply, options.arguments != ["vider"] { throw UsageError("--appliquer ne sert ici qu'à « sophos vider ».") }
        }
        if !command.removes, (options.apply && command != .sophos && command != .arreter) || options.all || !options.only.isEmpty {
            throw UsageError("« \(command.rawValue) » n'accepte ni --appliquer, ni --tout, ni --seulement.")
        }
        if options.force, command != .arreter { throw UsageError("--forcer ne sert qu'à « arreter ».") }
        if options.minimumMB != nil, command != .gros, command != .doublons {
            throw UsageError("--min ne sert qu'à « gros » et « doublons ».")
        }
        if options.all, !command.allowsAll {
            throw UsageError("« \(command.rawValue) » demande de nommer chaque fichier avec --seulement.")
        }
        if options.all, !options.only.isEmpty { throw UsageError("--tout et --seulement s'excluent.") }
        return options
    }

    /// Éléments retenus. Un chemin absent de l'analyse arrête tout, plutôt que d'être ignoré.
    public func choose(from items: [CleanItem]) throws -> [CleanItem] {
        if all { return items }
        guard !only.isEmpty else { return items.filter(\.preselected) }
        let byPath = Dictionary(items.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var seen = Set<String>()
        return try only.filter { seen.insert($0).inserted }.map { path in
            guard let item = byPath[path] else { throw UsageError("Absent de l'analyse, rien n'a été fait : \(path)") }
            return item
        }
    }
}
