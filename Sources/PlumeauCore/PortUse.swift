import Foundation

/// Ports ouverts et connexions d'un processus, lus dans la sortie de `lsof -nP -i -F pcPnT`.
public struct PortUse: Equatable, Sendable, Encodable {
    public struct Listening: Hashable, Sendable, Encodable {
        public let port: Int
        public let udp: Bool
        /// Vrai si seules les applis de ce Mac peuvent s'y connecter.
        public let localOnly: Bool
    }

    public let pid: Int32
    public let command: String
    public private(set) var listening: [Listening] = []
    /// Nombre de connexions ouvertes par ce processus, par port distant.
    public private(set) var connections: [Int: Int] = [:]
    /// Nombre de connexions reçues, par port de ce Mac.
    public private(set) var incoming: [Int: Int] = [:]

    public static func parse(_ text: String) -> [PortUse] {
        var found: [PortUse] = [], ports: [Int: Bool] = [:], udpPorts: [Int: Bool] = [:]
        // Une même connexion peut avoir plusieurs descripteurs : l'adresse complète la compte une fois.
        var pairs: [String: (local: Int, remote: Int, udp: Bool)] = [:]
        var name: String?, udp = false, state = ""

        func closeFile() {
            defer { name = nil; state = "" }
            guard let name, !found.isEmpty else { return }
            if let arrow = name.range(of: "->") {
                guard udp || state == "ESTABLISHED", let local = split(name[..<arrow.lowerBound])?.port,
                      let remote = split(name[arrow.upperBound...])?.port else { return }
                pairs[name + (udp ? " UDP" : "")] = (local, remote, udp)
            } else if udp || state == "LISTEN", let (host, port) = split(name[...]) {
                let local = ["127.0.0.1", "[::1]", "localhost"].contains(host)
                // Ouvert à la fois en local et sur le réseau : c'est le réseau qui compte.
                if udp { udpPorts[port] = (udpPorts[port] ?? true) && local } else { ports[port] = (ports[port] ?? true) && local }
            }
        }
        func closeProcess() {
            closeFile()
            guard !found.isEmpty else { return }
            found[found.count - 1].listening = ports.sorted { $0.key < $1.key }.map { Listening(port: $0.key, udp: false, localOnly: $0.value) }
                + udpPorts.sorted { $0.key < $1.key }.map { Listening(port: $0.key, udp: true, localOnly: $0.value) }
            for (local, remote, udp) in pairs.values {
                // macOS ouvre ses connexions depuis un port provisoire, à partir de 49152 : plus bas, elle est reçue.
                if ports[local] != nil || udpPorts[local] != nil || (local < 49152 && (!udp || remote >= 49152)) {
                    found[found.count - 1].incoming[local, default: 0] += 1
                } else {
                    found[found.count - 1].connections[remote, default: 0] += 1
                }
            }
            ports = [:]; udpPorts = [:]; pairs = [:]
        }
        for line in text.split(separator: "\n") {
            let value = String(line.dropFirst())
            switch line.first {
            case "p":
                closeProcess()
                guard let pid = Int32(value) else { return [] }
                found.append(PortUse(pid: pid, command: ""))
            case "c" where !found.isEmpty: found[found.count - 1] = PortUse(pid: found[found.count - 1].pid, command: value)
            case "f": closeFile()
            case "P": udp = value == "UDP"
            case "n": name = value
            case "T" where value.hasPrefix("ST="): state = String(value.dropFirst(3))
            default: break
            }
        }
        closeProcess()
        return found.filter { !$0.listening.isEmpty || !$0.connections.isEmpty || !$0.incoming.isEmpty }
    }

    init(pid: Int32, command: String) { self.pid = pid; self.command = command }

    private static func split(_ address: Substring) -> (host: String, port: Int)? {
        guard let colon = address.lastIndex(of: ":"), let port = Int(address[address.index(after: colon)...]) else { return nil }
        return (String(address[..<colon]), port)
    }

    /// Par exemple « Écoute : 8081 (ce Mac seulement), 5353 UDP · Connexions reçues : 22 · Connexions : 443 (11), 993 ».
    public var summary: String {
        var parts: [String] = []
        if !listening.isEmpty {
            parts.append("Écoute : " + Self.join(listening.map { "\($0.port)\($0.udp ? " UDP" : "")\($0.localOnly ? " (ce Mac seulement)" : "")" }))
        }
        for (title, counts) in [("Connexions reçues", incoming), ("Connexions", connections)] where !counts.isEmpty {
            let ordered = counts.sorted { ($0.value, $1.key) > ($1.value, $0.key) }
            parts.append(title + " : " + Self.join(ordered.map { $0.value > 1 ? "\($0.key) (\($0.value))" : "\($0.key)" }))
        }
        return parts.joined(separator: " · ")
    }

    private static func join(_ items: [String]) -> String {
        items.prefix(5).joined(separator: ", ") + (items.count > 5 ? " et \(items.count - 5) de plus" : "")
    }
}
