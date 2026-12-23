import Foundation

/// Ports ouverts et connexions d'un processus, lus dans la sortie CSV de `nettop -L 1 -n -x`, en mode TCP puis UDP.
/// Contrairement à `lsof`, `nettop` montre aussi, sans droits administrateur, les services de macOS et les autres comptes.
public struct PortUse: Equatable, Sendable, Encodable {
    public struct Listening: Hashable, Sendable, Encodable {
        public let port: Int
        public let udp: Bool
        /// Vrai si seules les applis de ce Mac peuvent s'y connecter.
        public let localOnly: Bool
    }

    public struct Connections: Hashable, Sendable, Encodable {
        public let port: Int
        public let udp: Bool
        public let count: Int
    }

    public let pid: Int32
    /// Coupé à quinze caractères par `nettop`.
    public let name: String
    public private(set) var listening: [Listening] = []
    /// Connexions ouvertes par ce processus, par port distant.
    public private(set) var connections: [Connections] = []
    /// Connexions reçues, par port de ce Mac.
    public private(set) var incoming: [Connections] = []

    private struct Port: Hashable { let number: Int, udp: Bool }

    /// `nil` si la sortie n'a pas d'en-tête : le relevé n'est alors pas disponible, ce qui ne veut pas dire « aucun port ».
    public static func parse(_ text: String) -> [PortUse]? {
        var names: [Int32: String] = [:], open: [Int32: [Port: Bool]] = [:], pairs: [Int32: [(local: Port, remote: Port)]] = [:]
        var current: Int32?, valid = false
        for line in text.split(separator: "\n") {
            if line.hasPrefix("time,") { valid = true; current = nil; continue }
            guard let comma = line.firstIndex(of: ",") else { continue }
            let rest = line[line.index(after: comma)...]
            let fields = rest.split(separator: ",", omittingEmptySubsequences: false)
            guard let socket = parseSocket(fields[0]) else {
                // Une ligne de processus : « nom.pid » puis des colonnes vides. Le nom peut contenir une virgule.
                current = nil
                guard let end = rest.range(of: ",,") else { continue }
                let label = rest[..<end.lowerBound]
                guard let dot = label.lastIndex(of: "."), let pid = Int32(label[label.index(after: dot)...]) else { continue }
                names[pid] = String(label[..<dot])
                current = pid
                continue
            }
            guard let pid = current, let number = socket.local.port else { continue }
            let state = fields.count > 2 ? fields[2] : "", local = Port(number: number, udp: socket.udp)
            if let remote = socket.remote.port {
                if socket.udp || state == "Established" { pairs[pid, default: []].append((local, Port(number: remote, udp: socket.udp))) }
            } else if socket.udp || state == "Listen" {
                // Ouvert à la fois en local et sur le réseau : c'est le réseau qui compte.
                let isLocal = ["127.0.0.1", "::1", "localhost"].contains(socket.local.host)
                open[pid, default: [:]][local] = (open[pid]?[local] ?? true) && isLocal
            }
        }
        guard valid else { return nil }
        return names.sorted { $0.key < $1.key }.compactMap { pid, name in
            var use = PortUse(pid: pid, name: name)
            let ports = open[pid] ?? [:]
            use.listening = ports.map { Listening(port: $0.key.number, udp: $0.key.udp, localOnly: $0.value) }
                .sorted { ($0.udp ? 1 : 0, $0.port) < ($1.udp ? 1 : 0, $1.port) }
            var sent: [Port: Int] = [:], received: [Port: Int] = [:]
            for (local, remote) in pairs[pid] ?? [] {
                // macOS ouvre ses connexions depuis un port provisoire, à partir de 49152 : plus bas, elle est reçue.
                if ports[local] != nil || (local.number < 49152 && (!local.udp || remote.number >= 49152)) {
                    received[local, default: 0] += 1
                } else {
                    sent[remote, default: 0] += 1
                }
            }
            use.connections = ordered(sent)
            use.incoming = ordered(received)
            return use.listening.isEmpty && use.connections.isEmpty && use.incoming.isEmpty ? nil : use
        }
    }

    private init(pid: Int32, name: String) { self.pid = pid; self.name = name }

    private static func ordered(_ counts: [Port: Int]) -> [Connections] {
        counts.map { Connections(port: $0.key.number, udp: $0.key.udp, count: $0.value) }
            .sorted { ($0.count, $1.port, $1.udp ? 1 : 0) > ($1.count, $0.port, $0.udp ? 1 : 0) }
    }

    /// « tcp4 127.0.0.1:8081<->*:* » ou « tcp6 ::1.8081<->*.* » : le séparateur du port dépend de la version d'IP.
    private static func parseSocket(_ text: Substring) -> (udp: Bool, local: (host: String, port: Int?), remote: (host: String, port: Int?))? {
        guard let space = text.firstIndex(of: " "), let arrow = text.range(of: "<->"), space < arrow.lowerBound else { return nil }
        let kind = text[..<space]
        guard ["tcp4", "tcp6", "udp4", "udp6", "quic4", "quic6"].contains(kind) else { return nil }
        let separator: Character = kind.hasSuffix("4") ? ":" : "."
        func split(_ address: Substring) -> (host: String, port: Int?) {
            guard let mark = address.lastIndex(of: separator) else { return (String(address), nil) }
            return (String(address[..<mark]), Int(address[address.index(after: mark)...]))
        }
        return (!kind.hasPrefix("tcp"), split(text[text.index(after: space)..<arrow.lowerBound]), split(text[arrow.upperBound...]))
    }

    /// Par exemple « Écoute : TCP 8081 (ce Mac seulement), UDP 5353 · Connexions reçues : TCP 22 · Connexions : TCP 443 (11) ».
    public var summary: String {
        var parts: [String] = []
        if !listening.isEmpty {
            parts.append("Écoute : " + Self.join(listening.map { "\($0.udp ? "UDP" : "TCP") \($0.port)\($0.localOnly ? " (ce Mac seulement)" : "")" }))
        }
        for (title, counts) in [("Connexions reçues", incoming), ("Connexions", connections)] where !counts.isEmpty {
            parts.append(title + " : " + Self.join(counts.map { "\($0.udp ? "UDP" : "TCP") \($0.port)\($0.count > 1 ? " (\($0.count))" : "")" }))
        }
        return parts.joined(separator: " · ")
    }

    private static func join(_ items: [String]) -> String {
        items.prefix(5).joined(separator: ", ") + (items.count > 5 ? " et \(items.count - 5) de plus" : "")
    }

    /// Usage habituel d'un port connu. Rien n'oblige une appli à le respecter.
    public static func usualService(_ port: Int, udp: Bool) -> String? {
        switch (port, udp) {
        case (22, false): return "SSH"
        case (53, _): return "DNS"
        case (80, false), (8080, false): return "Web"
        case (443, _): return "Web chiffré"
        case (88, _): return "Kerberos"
        case (123, true): return "Heure"
        case (137, true), (138, true): return "NetBIOS"
        case (445, false): return "Partage de fichiers"
        case (500, true), (4500, true): return "VPN IPsec"
        case (631, _): return "Impression"
        case (3283, _): return "Gestion à distance"
        case (3306, false): return "MySQL"
        case (5353, true): return "Bonjour"
        case (5432, false): return "PostgreSQL"
        case (5900, false): return "Partage d'écran"
        default: return nil
        }
    }
}
