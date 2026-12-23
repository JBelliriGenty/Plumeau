import Foundation

/// Place occupée par chaque volume APFS qui partage le disque avec les données de l'utilisateur.
public struct VolumeUsage: Equatable, Sendable {
    public struct Volume: Equatable, Sendable { public let name: String; public let size: Int64 }
    public let data: Int64
    public let others: [Volume]

    /// Sépare ce que les dossiers n'expliquent pas : d'abord la place que macOS libérera seul, puis le reste, inconnu.
    public static func split(hidden: Int64, reclaimable: Int64) -> (reclaimable: Int64, unknown: Int64) {
        let hidden = max(0, hidden), known = min(hidden, max(0, reclaimable))
        return (known, hidden - known)
    }

    /// Lit la sortie de `diskutil apfs list -plist`. `device` est celui du volume Data, par exemple « disk3s5 ».
    public static func parse(_ plist: Data, device: String) -> VolumeUsage? {
        guard let root = try? PropertyListSerialization.propertyList(from: plist, format: nil) as? [String: Any],
              let containers = root["Containers"] as? [[String: Any]] else { return nil }
        for container in containers {
            let volumes = container["Volumes"] as? [[String: Any]] ?? []
            guard let own = volumes.first(where: { $0["DeviceIdentifier"] as? String == device }) else { continue }
            func size(_ volume: [String: Any]) -> Int64 { (volume["CapacityInUse"] as? NSNumber)?.int64Value ?? 0 }
            var sizes: [String: Int64] = [:]
            for volume in volumes where volume["DeviceIdentifier"] as? String != device {
                let role = (volume["Roles"] as? [String])?.first ?? ""
                let name: String
                switch role {
                case "System": name = "macOS"
                case "VM": name = "Mémoire d'échange"
                case "Preboot", "Recovery", "Update": name = "Démarrage et restauration"
                default: name = "Volume « \(volume["Name"] as? String ?? "sans nom") »"
                }
                sizes[name, default: 0] += size(volume)
            }
            return VolumeUsage(data: size(own), others: sizes.filter { $0.value > 0 }
                .map { Volume(name: $0.key, size: $0.value) }.sorted { ($0.size, $1.name) > ($1.size, $0.name) })
        }
        return nil
    }
}
