import AppKit
import Darwin
import PlumeauCore

public struct CPUTicks: Sendable { public var busy: UInt64; public var total: UInt64 }

public struct MemoryState: Sendable {
    public init() {}
    public var total: UInt64 = ProcessInfo.processInfo.physicalMemory
    public var app: UInt64 = 0
    public var wired: UInt64 = 0
    public var compressed: UInt64 = 0
    public var used: UInt64 { app + wired + compressed }
    public var fraction: Double { total > 0 ? min(1, Double(used) / Double(total)) : 0 }
}

public struct DiskState: Sendable {
    public init() {}
    public var total: Int64 = 0
    /// Comme dans le Finder : comprend ce que macOS effacera seul si la place manque.
    public var available: Int64 = 0
    public var reclaimable: Int64 = 0
    public var fraction: Double { total > 0 ? Double(total - available) / Double(total) : 0 }
}

public struct ProcessRow: Identifiable, Sendable, Encodable {
    public let id: Int32
    public let name: String
    public let path: String
    public let cpu: Double
    public let memory: Int64
    let identity: ProcessIdentity?

    enum CodingKeys: CodingKey { case id, name, cpu, memory }
}

public enum ProcessOrder: String, CaseIterable, Sendable {
    case memory = "memoire", cpu = "processeur", name = "nom"

    /// Les plus gros d'abord, ou l'ordre alphabétique. `reversed` inverse la liste.
    public func sort(_ rows: [ProcessRow], reversed: Bool = false) -> [ProcessRow] {
        let sorted = sort(rows)
        return reversed ? sorted.reversed() : sorted
    }

    private func sort(_ rows: [ProcessRow]) -> [ProcessRow] {
        switch self {
        case .name:
            return rows.sorted {
                let order = $0.name.localizedStandardCompare($1.name)
                return order == .orderedSame ? $0.id < $1.id : order == .orderedAscending
            }
        case .memory: return rows.sorted { ($0.memory, $0.cpu, $1.id) > ($1.memory, $1.cpu, $0.id) }
        case .cpu: return rows.sorted { ($0.cpu, $0.memory, $1.id) > ($1.cpu, $1.memory, $0.id) }
        }
    }
}

public struct AgentRow: Identifiable, Sendable, Encodable {
    public var id: String { path }
    public let path: String
    public let label: String
    public let program: String
    public let disabled: Bool
    /// Raison pour laquelle Plumeau refuse d'y toucher.
    public let locked: String?
}

public struct SecurityCheck: Identifiable, Sendable, Encodable {
    public enum State: String, Sendable, Encodable { case good, warning, unknown }
    public var id: String { title }
    public let title: String
    public let detail: String
    public let state: State
}

/// Lecture de l'état du Mac. Aucune fonction ici ne modifie de fichier.
public enum SystemProbe {
    public static func cpuTicks() -> CPUTicks? {
        var info = host_cpu_load_info()
        var count = mach_msg_type_number_t(MemoryLayout<host_cpu_load_info>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics(mach_host_self(), HOST_CPU_LOAD_INFO, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return nil }
        let user = UInt64(info.cpu_ticks.0), system = UInt64(info.cpu_ticks.1)
        let idle = UInt64(info.cpu_ticks.2), nice = UInt64(info.cpu_ticks.3)
        return CPUTicks(busy: user + system + nice, total: user + system + nice + idle)
    }

    public static func memory() -> MemoryState {
        var state = MemoryState()
        var info = vm_statistics64()
        var count = mach_msg_type_number_t(MemoryLayout<vm_statistics64>.stride / MemoryLayout<integer_t>.stride)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                host_statistics64(mach_host_self(), HOST_VM_INFO64, $0, &count)
            }
        }
        guard result == KERN_SUCCESS else { return state }
        let page = UInt64(getpagesize())
        let anonymous = UInt64(info.internal_page_count), purgeable = UInt64(info.purgeable_count)
        state.app = (anonymous > purgeable ? anonymous - purgeable : 0) * page
        state.wired = UInt64(info.wire_count) * page
        state.compressed = UInt64(info.compressor_page_count) * page
        return state
    }

    public static func disk() -> DiskState {
        let keys: Set<URLResourceKey> = [.volumeTotalCapacityKey, .volumeAvailableCapacityKey, .volumeAvailableCapacityForImportantUsageKey]
        guard let values = try? URL(fileURLWithPath: NSHomeDirectory()).resourceValues(forKeys: keys) else { return DiskState() }
        var state = DiskState()
        state.total = Int64(values.volumeTotalCapacity ?? 0)
        state.available = values.volumeAvailableCapacityForImportantUsage ?? 0
        if let free = values.volumeAvailableCapacity { state.reclaimable = max(0, state.available - Int64(free)) }
        return state
    }

    /// Applis ouvertes. La liste des processus complète celle de macOS, qui peut être vide
    /// quand la commande tourne hors de la session graphique, par exemple en SSH.
    public static func runningApps() -> RunningApps {
        let apps = NSWorkspace.shared.runningApplications
        var bundleIDs = Set(apps.compactMap(\.bundleIdentifier))
        var names = Set(apps.filter { $0.activationPolicy != .prohibited }.compactMap(\.localizedName))
        for line in run("/bin/ps", ["-axo", "comm="]).text.split(separator: "\n") {
            guard let end = line.range(of: ".app/Contents/MacOS/") else { continue }
            let bundle = String(line[..<end.lowerBound]) + ".app"
            names.insert(((bundle as NSString).lastPathComponent as NSString).deletingPathExtension)
            if let data = FileManager.default.contents(atPath: bundle + "/Contents/Info.plist"),
               let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let id = plist["CFBundleIdentifier"] as? String { bundleIDs.insert(id) }
        }
        return RunningApps(bundleIDs: bundleIDs, names: names)
    }

    public struct Output: Sendable { public let status: Int32; public let text: String }

    /// Lance un outil système par son chemin complet, sans passer par un shell.
    public static func run(_ tool: String, _ arguments: [String]) -> Output {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        process.standardInput = FileHandle.nullDevice
        do { try process.run() } catch { return Output(status: -1, text: error.localizedDescription) }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return Output(status: process.terminationStatus,
                      text: String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public static func processes() -> [ProcessRow] {
        run("/bin/ps", ["-axo", "pid=,pcpu=,rss=,comm="]).text.split(separator: "\n").compactMap { line in
            let fields = line.split(separator: " ", maxSplits: 3, omittingEmptySubsequences: true)
            guard fields.count == 4, let pid = Int32(fields[0]),
                  let cpu = Double(fields[1].replacingOccurrences(of: ",", with: ".")),
                  let rss = Int64(fields[2]) else { return nil }
            let path = String(fields[3])
            // Processus terminé, que son parent n'a pas encore relevé.
            if path == "<defunct>" { return nil }
            return ProcessRow(id: pid, name: (path as NSString).lastPathComponent, path: path, cpu: cpu, memory: rss * 1024,
                              identity: ProcessIdentity.read(pid))
        }
        .sorted { $0.memory > $1.memory }
    }

    /// Dans le doute, le fichier est considéré comme ouvert. Sans résultat, lsof se tait et rend 1.
    public static func isOpen(_ paths: [String]) -> Bool {
        let output = run("/usr/sbin/lsof", ["-w", "-t", "--"] + paths)
        return !(output.text.isEmpty && (output.status == 0 || output.status == 1))
    }

    // MARK: Lancement automatique

    public static func launchAgents(home: String) -> [AgentRow] {
        let disabled = run("/bin/launchctl", ["print-disabled", "gui/\(getuid())"]).text
        func rows(_ folder: String, system: Bool) -> [AgentRow] {
            let names = (try? FileManager.default.contentsOfDirectory(atPath: folder)) ?? []
            return names.filter { $0.hasSuffix(".plist") }.sorted().compactMap { name in
                let path = folder + "/" + name
                guard let data = FileManager.default.contents(atPath: path),
                      let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                      let label = plist["Label"] as? String else { return nil }
                let program = plist["Program"] as? String ?? (plist["ProgramArguments"] as? [String])?.first ?? "Inconnu"
                let folded = label.lowercased()
                var locked: String?
                if system { locked = "Installé pour tout le Mac, droits administrateur requis." }
                else if folded.contains("wazuh") { locked = "Agent de sécurité." }
                else if PathGuard.isAppleOwned(label) { locked = "Composant d'Apple." }
                else if !isSafeLabel(label) { locked = "Identifiant inhabituel." }
                return AgentRow(path: path, label: label, program: program,
                                disabled: disabled.contains("\"\(label)\" => disabled") || disabled.contains("\"\(label)\" => true"),
                                locked: locked)
            }
        }
        return rows(home + "/Library/LaunchAgents", system: false)
            + rows("/Library/LaunchAgents", system: true) + rows("/Library/LaunchDaemons", system: true)
    }

    public static func isSafeLabel(_ label: String) -> Bool {
        !label.isEmpty && label.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || ".-_".contains($0)) }
    }

    /// Réversible : le fichier reste en place, seul son état dans launchd change.
    public static func setAgent(_ agent: AgentRow, enabled: Bool) -> String? {
        guard agent.locked == nil else { return agent.locked }
        let domain = "gui/\(getuid())"
        let change = run("/bin/launchctl", [enabled ? "enable" : "disable", "\(domain)/\(agent.label)"])
        guard change.status == 0 else { return change.text }
        // Peut échouer si l'agent est déjà dans l'état voulu : l'état ci-dessus suffit au prochain démarrage.
        _ = enabled ? run("/bin/launchctl", ["bootstrap", domain, agent.path])
                    : run("/bin/launchctl", ["bootout", "\(domain)/\(agent.label)"])
        return nil
    }

    // MARK: Sécurité

    public static func securityChecks() -> [SecurityCheck] {
        var checks: [SecurityCheck] = []
        let installed = FileManager.default.fileExists(atPath: "/Library/Ossec")
        let running = run("/usr/bin/pgrep", ["-x", "wazuh-agentd"]).status == 0
        checks.append(SecurityCheck(
            title: "Agent Wazuh",
            detail: running ? "Actif sur ce Mac. Les alertes se lisent dans Wazuh."
                : installed ? "Installé, mais arrêté." : "Absent de ce Mac.",
            state: running ? .good : .warning))

        func check(_ title: String, _ tool: String, _ arguments: [String], on: String, off: String,
                   good: String, bad: String) {
            let text = run(tool, arguments).text.lowercased()
            let state: SecurityCheck.State = text.contains(on) ? .good : text.contains(off) ? .warning : .unknown
            checks.append(SecurityCheck(title: title,
                                        detail: state == .good ? good : state == .warning ? bad : "État illisible.",
                                        state: state))
        }
        check("Chiffrement FileVault", "/usr/bin/fdesetup", ["status"], on: "filevault is on", off: "filevault is off",
              good: "Le disque est chiffré.", bad: "Le disque n'est pas chiffré.")
        check("Protection du système (SIP)", "/usr/bin/csrutil", ["status"], on: "status: enabled", off: "status: disabled",
              good: "Activée.", bad: "Désactivée.")
        check("Gatekeeper", "/usr/sbin/spctl", ["--status"], on: "assessments enabled", off: "assessments disabled",
              good: "Les applis inconnues sont contrôlées.", bad: "Les applis inconnues ne sont pas contrôlées.")
        check("Pare-feu de macOS", "/usr/libexec/ApplicationFirewall/socketfilterfw", ["--getglobalstate"],
              on: "enabled", off: "disabled", good: "Activé.", bad: "Désactivé.")
        return checks
    }
}

public struct SystemTrash: Trashing {
    public init() {}
    public func trash(_ path: String) throws -> String {
        var result: NSURL?
        try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: &result)
        guard let destination = result?.path else { throw CocoaError(.fileWriteUnknown) }
        return destination
    }
}
