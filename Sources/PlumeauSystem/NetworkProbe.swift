import CoreWLAN
import Darwin
import Foundation
import PlumeauCore
import SystemConfiguration

public struct NetworkCounters: Sendable {
    public var received: UInt64 = 0
    public var sent: UInt64 = 0

    /// `nil` si un compteur a reculé, par exemple quand une carte réseau vient d'être débranchée.
    public func rate(since last: NetworkCounters, seconds: Double) -> NetworkRate? {
        guard seconds > 0, received >= last.received, sent >= last.sent else { return nil }
        return NetworkRate(received: Double(received - last.received) / seconds, sent: Double(sent - last.sent) / seconds)
    }
}

public struct ConnectionInfo: Sendable, Encodable {
    /// Nom lisible, comme « Wi-Fi ».
    public var name = "Hors ligne"
    public var interface: String?
    public var address: String?
    public var router: String?
    public var dns: [String] = []

    public init() {}
}

public struct WiFiInfo: Sendable, Encodable {
    /// Absent tant que macOS n'autorise pas Plumeau à le lire.
    public var name: String?
    public var signal = 0
    public var noise = 0
    public var security = 0
    public var channel: String?
    public var generation: String?
    /// Débit du lien avec la borne, en Mbit/s.
    public var linkSpeed = 0.0
}

public struct TrafficSample: Sendable {
    let date: ContinuousClock.Instant
    let totals: [Int32: NetworkUsage.Total]
}

/// Un port qui attend des connexions.
public struct OpenPort: Identifiable, Sendable, Encodable {
    public var id: String { "\(pid)-\(udp)-\(port)" }
    public let port: Int
    public let udp: Bool
    public let localOnly: Bool
    public let pid: Int32
    public let name: String
    public var proto: String { udp ? "UDP" : "TCP" }
}

public struct AppTraffic: Identifiable, Sendable, Encodable {
    public let id: Int32
    public let name: String
    public let rate: NetworkRate
    public let ports: PortUse?
}

/// Lecture de l'état du réseau. Rien n'est modifié ; seul `ping` envoie quelque chose.
public enum NetworkProbe {
    /// Répond au ping partout dans le monde. Appartient à Cloudflare.
    public static let internetTarget = "1.1.1.1"

    // MARK: Débit total

    /// Compteurs 64 bits de chaque carte : ceux de `getifaddrs` reviennent à zéro tous les 4 Go.
    public static func counters() -> NetworkCounters {
        var total = NetworkCounters()
        var mib: [Int32] = [CTL_NET, PF_ROUTE, 0, 0, NET_RT_IFLIST2, 0]
        var size = 0
        guard sysctl(&mib, UInt32(mib.count), nil, &size, nil, 0) == 0, size > 0 else { return total }
        size += 4096
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, UInt32(mib.count), &buffer, &size, nil, 0) == 0 else { return total }
        buffer.withUnsafeBytes { bytes in
            var offset = 0
            while offset + MemoryLayout<if_msghdr>.size <= size {
                let header = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr.self)
                let length = Int(header.ifm_msglen)
                guard length > 0 else { break }
                if Int32(header.ifm_type) == RTM_IFINFO2, offset + MemoryLayout<if_msghdr2>.size <= size {
                    let message = bytes.loadUnaligned(fromByteOffset: offset, as: if_msghdr2.self)
                    var name = [CChar](repeating: 0, count: Int(IF_NAMESIZE))
                    if if_indextoname(UInt32(message.ifm_index), &name) != nil, NetworkUsage.isPhysical(String(cString: name)) {
                        total.received += message.ifm_data.ifi_ibytes
                        total.sent += message.ifm_data.ifi_obytes
                    }
                }
                offset += length
            }
        }
        return total
    }

    // MARK: Connexion

    public static func connection() -> ConnectionInfo {
        var info = ConnectionInfo()
        guard let store = SCDynamicStoreCreate(nil, "Plumeau" as CFString, nil, nil) else { return info }
        func read(_ key: String) -> [String: Any] { SCDynamicStoreCopyValue(store, key as CFString) as? [String: Any] ?? [:] }
        info.dns = read("State:/Network/Global/DNS")["ServerAddresses"] as? [String] ?? []
        let ipv4 = read("State:/Network/Global/IPv4"), ipv6 = read("State:/Network/Global/IPv6")
        guard let interface = (ipv4["PrimaryInterface"] ?? ipv6["PrimaryInterface"]) as? String else { return info }
        info.interface = interface
        info.router = (ipv4["Router"] ?? ipv6["Router"]) as? String
        info.address = (read("State:/Network/Interface/\(interface)/IPv4")["Addresses"] as? [String])?.first
            ?? (read("State:/Network/Interface/\(interface)/IPv6")["Addresses"] as? [String])?.first
        let known = (SCNetworkInterfaceCopyAll() as? [SCNetworkInterface] ?? [])
            .first { SCNetworkInterfaceGetBSDName($0) as String? == interface }
        info.name = known.flatMap { SCNetworkInterfaceGetLocalizedDisplayName($0) as String? }
            ?? (["utun", "ipsec", "ppp"].contains(where: interface.hasPrefix) ? "VPN" : interface)
        return info
    }

    /// `nil` sans carte Wi-Fi, ou si elle est éteinte ou sans réseau.
    public static func wifi() -> WiFiInfo? {
        guard let card = CWWiFiClient.shared().interface(), card.powerOn(), card.rssiValue() != 0 else { return nil }
        var info = WiFiInfo()
        info.name = card.ssid()
        info.signal = card.rssiValue()
        info.noise = card.noiseMeasurement()
        info.security = card.security().rawValue
        info.generation = WiFiDescription.generation(card.activePHYMode().rawValue)
        info.linkSpeed = card.transmitRate()
        if let channel = card.wlanChannel() {
            let band: String
            switch channel.channelBand {
            case .band2GHz: band = " (2,4 GHz)"
            case .band5GHz: band = " (5 GHz)"
            case .band6GHz: band = " (6 GHz)"
            default: band = ""
            }
            info.channel = "\(channel.channelNumber)\(band)"
        }
        return info
    }

    /// Trois essais, trois secondes au plus. Seule une adresse IP est acceptée.
    public static func latency(to address: String) -> Latency? {
        guard !address.isEmpty, address.allSatisfy({ $0.isNumber || $0 == "." }) else { return nil }
        return Latency.parse(SystemProbe.run("/sbin/ping", ["-q", "-n", "-c", "3", "-i", "0.3", "-t", "3", address]).text)
    }

    // MARK: Applis

    /// Relevé des totaux de chaque processus. Un débit demande deux relevés : `nettop` sait les faire seul,
    /// mais occupe plus d'un cœur en attendant le second.
    public static func traffic() -> TrafficSample {
        let output = SystemProbe.run("/usr/bin/nettop", ["-P", "-x", "-L", "1", "-t", "external", "-J", "bytes_in,bytes_out"])
        return TrafficSample(date: .now, totals: NetworkUsage.parse(output.text))
    }

    /// `nil` si macOS n'a rien répondu : cela ne veut pas dire qu'aucun port n'est ouvert.
    public static func ports() -> [PortUse]? {
        PortUse.parse(["tcp", "udp"].map { SystemProbe.run("/usr/bin/nettop", ["-L", "1", "-n", "-x", "-m", $0]).text }.joined(separator: "\n"))
    }

    /// Ports en attente de connexions, par numéro. Les noms viennent de `ps`, car `nettop` les coupe.
    public static func openPorts(_ uses: [PortUse], names: [Int32: String]) -> [OpenPort] {
        uses.flatMap { use in
            use.listening.map { OpenPort(port: $0.port, udp: $0.udp, localOnly: $0.localOnly, pid: use.pid, name: names[use.pid] ?? use.name) }
        }
        .sorted { ($0.port, $0.udp ? 1 : 0, $0.pid) < ($1.port, $1.udp ? 1 : 0, $1.pid) }
    }

    public static func processNames() -> [Int32: String] {
        Dictionary(SystemProbe.processes().map { ($0.id, $0.name) }, uniquingKeysWith: { first, _ in first })
    }

    /// Débit entre deux relevés et ports de chaque processus, les plus actifs d'abord.
    public static func apps(from old: TrafficSample, to new: TrafficSample, ports uses: [PortUse], names: [Int32: String]) -> [AppTraffic] {
        let rates = NetworkUsage.rates(from: old.totals, to: new.totals, seconds: seconds(from: old.date, to: new.date))
        let ports = Dictionary(uses.map { ($0.pid, $0) }, uniquingKeysWith: { first, _ in first })
        return Set(rates.keys).union(ports.keys).map { pid in
            AppTraffic(id: pid, name: names[pid] ?? new.totals[pid]?.name ?? ports[pid]?.name ?? "Processus \(pid)",
                       rate: rates[pid] ?? NetworkRate(), ports: ports[pid])
        }
        .filter { $0.rate.total > 0 || $0.ports != nil }
        .sorted { ($0.rate.total, $1.name, $1.id) > ($1.rate.total, $0.name, $0.id) }
    }

    public static func seconds(from start: ContinuousClock.Instant, to end: ContinuousClock.Instant) -> Double {
        let elapsed = start.duration(to: end).components
        return Double(elapsed.seconds) + Double(elapsed.attoseconds) / 1e18
    }
}
