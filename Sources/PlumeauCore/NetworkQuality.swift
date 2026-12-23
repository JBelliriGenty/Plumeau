import Foundation

/// Temps de réponse, lu dans la sortie de `ping -q`.
public struct Latency: Equatable, Sendable, Encodable {
    /// Moyenne en millisecondes, absente si rien n'a répondu.
    public let milliseconds: Double?
    /// Part des paquets perdus, de 0 à 1.
    public let loss: Double

    public static func parse(_ text: String) -> Latency? {
        guard let end = text.range(of: "% packet loss"),
              let loss = Double(text[..<end.lowerBound].split(whereSeparator: { $0 == " " || $0 == "," }).last ?? "") else { return nil }
        var average: Double?
        if let start = text.range(of: "stddev = ") {
            let fields = text[start.upperBound...].split(separator: "/")
            if fields.count >= 2 { average = Double(fields[1]) }
        }
        return Latency(milliseconds: average, loss: loss / 100)
    }
}

/// Traduit les valeurs de CoreWLAN.
public enum WiFiDescription {
    public enum Level: String, Sendable, Encodable { case good, fair, poor, unknown }

    /// `rssi` est en dBm : plus il est proche de zéro, meilleur est le signal.
    public static func signal(_ rssi: Int) -> (text: String, level: Level) {
        switch rssi {
        case 0...: return ("Inconnu", .unknown)
        case (-60)...: return ("Excellent", .good)
        case (-67)...: return ("Bon", .good)
        case (-75)...: return ("Moyen", .fair)
        default: return ("Faible", .poor)
        }
    }

    /// Numéros de `CWSecurity`.
    public static func security(_ value: Int) -> (text: String, level: Level) {
        switch value {
        case 0: return ("Aucune, réseau ouvert", .poor)
        case 1, 6: return ("WEP, dépassée", .poor)
        case 2: return ("WPA, dépassée", .poor)
        case 3: return ("WPA et WPA2", .fair)
        case 4: return ("WPA2", .good)
        case 5: return ("WPA, version non précisée", .unknown)
        case 7: return ("WPA Entreprise, dépassée", .poor)
        case 8: return ("WPA et WPA2 Entreprise", .fair)
        case 9: return ("WPA2 Entreprise", .good)
        case 10: return ("Entreprise, version non précisée", .unknown)
        case 11: return ("WPA3", .good)
        case 12: return ("WPA3 Entreprise", .good)
        case 13: return ("WPA2 et WPA3", .good)
        case 14: return ("Ouvert mais chiffré (OWE)", .fair)
        case 15: return ("Ouvert, chiffré si possible (OWE)", .fair)
        default: return ("Inconnue", .unknown)
        }
    }

    /// Numéros de `CWPHYMode`.
    public static func generation(_ value: Int) -> String? {
        switch value {
        case 1: return "802.11a"
        case 2: return "802.11b"
        case 3: return "802.11g"
        case 4: return "Wi-Fi 4"
        case 5: return "Wi-Fi 5"
        case 6: return "Wi-Fi 6"
        case 7: return "Wi-Fi 7"
        default: return nil
        }
    }
}
