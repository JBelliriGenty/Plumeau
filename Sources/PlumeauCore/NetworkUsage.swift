import Foundation

/// Octets par seconde, dans chaque sens.
public struct NetworkRate: Equatable, Sendable, Encodable {
    public var received: Double
    public var sent: Double
    public init(received: Double = 0, sent: Double = 0) { self.received = received; self.sent = sent }
    public var total: Double { received + sent }
}

/// Trafic de chaque processus, lu dans la sortie CSV de `nettop -P -x -L 1`.
public enum NetworkUsage {
    /// Octets échangés par les connexions encore ouvertes.
    public struct Total: Equatable, Sendable {
        public let name: String
        public let received: Double
        public let sent: Double
    }

    public static func parse(_ text: String) -> [Int32: Total] {
        var totals: [Int32: Total] = [:]
        for line in text.split(separator: "\n") {
            // Un nom peut contenir une virgule ou un point : la ligne « nom.pid,reçus,envoyés, » se lit par la fin.
            let fields = line.split(separator: ",", omittingEmptySubsequences: false)
            guard fields.count >= 4, fields[fields.count - 1].isEmpty,
                  let received = Double(fields[fields.count - 3]), let sent = Double(fields[fields.count - 2]) else { continue }
            let label = fields[..<(fields.count - 3)].joined(separator: ",")
            guard let dot = label.lastIndex(of: "."), let pid = Int32(label[label.index(after: dot)...]) else { continue }
            totals[pid] = Total(name: String(label[..<dot]), received: received, sent: sent)
        }
        return totals
    }

    /// Un total baisse quand une connexion se ferme : le débit est alors pris pour nul.
    public static func rates(from old: [Int32: Total], to new: [Int32: Total], seconds: Double) -> [Int32: NetworkRate] {
        guard seconds > 0 else { return [:] }
        return new.reduce(into: [:]) { rates, entry in
            let last = old[entry.key]
            rates[entry.key] = NetworkRate(received: max(0, entry.value.received - (last?.received ?? 0)) / seconds,
                                           sent: max(0, entry.value.sent - (last?.sent ?? 0)) / seconds)
        }
    }

    /// Cartes réseau réelles. Un VPN passe par elles : le compter aussi doublerait le débit.
    public static func isPhysical(_ interface: String) -> Bool {
        interface.hasPrefix("en") || interface.hasPrefix("pdp_ip")
    }
}
