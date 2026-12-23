import Foundation
import PlumeauCore
import PlumeauSystem

let help = """
plumeau : nettoyage du Mac depuis le terminal

  etat                       disque, mémoire et processus les plus lourds
  processus [memoire|processeur|nom]  processus les plus gourmands, ou tous par nom
  arreter NUMERO [--forcer]  quitter un processus, avec --appliquer
  reseau                     débits, Wi-Fi, latence, et ports de chaque appli
  ports [tcp|udp]            ports ouverts, et par quelle appli
  nettoyer                   caches, journaux, fichiers de développement
  gros [--min Mo]            gros fichiers (100 Mo par défaut)
  doublons [--min Mo]        fichiers identiques (1 Mo par défaut)
  traces                     historique et cookies des navigateurs
  applis                     applis installées
  desinstaller NOM           une appli et ses restes
  maj                        mises à jour disponibles (interroge Internet)
  carte [DOSSIER]            place occupée par dossier (« / » pour tout le disque)
  sophos [mesurer|vider]     cache de Sophos ; « vider --appliquer » efface pour de bon
  demarrage [activer|desactiver IDENTIFIANT]
  entretien [\(Maintenance.allCases.map(\.rawValue).joined(separator: "|"))]
  securite                   Wazuh, FileVault, SIP, Gatekeeper, pare-feu
  historique                 opérations passées
  restaurer NUMERO           remettre un élément en place
  version [installer]        version de Plumeau, et installation de la nouvelle

Sans --appliquer, nettoyer, gros, doublons, traces et desinstaller montrent seulement
ce qui partirait. Avec --appliquer, tout va à la corbeille ; rien n'est effacé, sauf par « sophos vider ».

  --appliquer                mettre à la corbeille
  --seulement CHEMIN         ne prendre que ce fichier (option répétable)
  --tout                     prendre aussi ce qui n'est pas coché d'office
  --forcer                   arrêter sans laisser enregistrer (seulement pour « arreter »)
  --json                     sortie pour un script
"""

struct ItemOutput: Encodable {
    let path: String, size: Int64, chosen: Bool, note: String?
}

struct RemovalOutput: Encodable {
    struct Failure: Encodable { let path: String, reason: String }
    let applied: Bool
    let items: [ItemOutput]
    let trashed: [String]
    let failures: [Failure]
}

func fail(_ text: String, code: Int32) -> Never {
    FileHandle.standardError.write(Data((text + "\n").utf8))
    exit(code)
}

func printJSON<T: Encodable>(_ value: T) throws {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    encoder.dateEncodingStrategy = .iso8601
    print(String(decoding: try encoder.encode(value), as: UTF8.self))
}

/// Un nom de fichier peut contenir des caractères de contrôle : ils ne doivent pas piloter le terminal.
func safe(_ text: String) -> String {
    String(String.UnicodeScalarView(text.unicodeScalars.map { $0.properties.generalCategory == .control ? "?" : $0 }))
}

func column(_ text: String) -> String { String(repeating: " ", count: max(0, 10 - text.count)) + text }

func remove(_ items: [CleanItem], _ options: CommandOptions, _ engine: Engine, groups: [DuplicateGroup]? = nil) throws -> Int32 {
    var chosen = try options.choose(from: items)
    if let groups, options.all { chosen = groups.flatMap { $0.items.dropFirst() } }
    let paths = Set(chosen.map(\.path))
    if !options.json {
        for item in items {
            print("\(paths.contains(item.path) ? "[x]" : "[ ]") \(column(format(item.size)))  \(safe(item.path))\(item.note.map { "  (\($0))" } ?? "")")
        }
        print("\(counted(chosen.count, "élément retenu", "éléments retenus")), \(format(chosen.reduce(0) { $0 + $1.size })).")
    }
    var report: CleanReport?
    if options.apply {
        report = groups.map { engine.cleaner.cleanDuplicates($0, selected: paths) } 
            ?? (options.command == .desinstaller ? engine.cleaner.uninstall(chosen) : engine.cleaner.clean(chosen))
    }
    if options.json {
        try printJSON(RemovalOutput(
            applied: options.apply,
            items: items.map { ItemOutput(path: $0.path, size: $0.size, chosen: paths.contains($0.path), note: $0.note) },
            trashed: (report?.trashed ?? []).map(\.originalPath),
            failures: (report?.failures ?? []).map { .init(path: $0.path, reason: $0.reason) }))
    } else if let report {
        print("\(counted(report.trashed.count, "élément mis", "éléments mis")) à la corbeille, \(format(report.bytes)).")
        for failure in report.failures { print("Laissé en place : \(safe(failure.path)) : \(failure.reason)") }
        if report.permissionDenied {
            print("macOS a refusé l'accès : autorisez votre terminal sous « Gestion des apps » et « Accès complet au disque », ou passez par le Finder.")
        }
    } else if !chosen.isEmpty {
        print("Rien n'a été déplacé. Ajoutez --appliquer pour mettre à la corbeille.")
    }
    return (report?.failures ?? []).isEmpty ? 0 : 1
}

func run(_ options: CommandOptions) async throws -> Int32 {
    let engine = Engine()
    let pathGuard = engine.pathGuard
    switch options.command {
    case .aide:
        print(help)

    case .version:
        if let argument = options.arguments.first, argument != "installer" { throw UsageError("Action inconnue : \(argument)") }
        print("Plumeau \(Updater.currentVersion ?? "en développement")")
        if let release = try await Updater.check() {
            if options.arguments.isEmpty {
                print("Version \(release.version) disponible : lancez « plumeau version installer », ou voyez \(release.page.absoluteString)")
            } else {
                try await Updater.install(release)
                print("Version \(release.version) installée. Si Plumeau est ouvert, quittez-le puis rouvrez-le.")
            }
        } else { print("À jour.") }

    case .etat:
        let disk = SystemProbe.disk(), memory = SystemProbe.memory(), processes = SystemProbe.processes()
        if options.json {
            struct Output: Encodable { let diskTotal, diskAvailable: Int64; let memoryTotal, memoryUsed: UInt64; let processes: [ProcessRow] }
            try printJSON(Output(diskTotal: disk.total, diskAvailable: disk.available, memoryTotal: memory.total,
                                 memoryUsed: memory.used, processes: Array(processes.prefix(10))))
        } else {
            print("Disque   \(format(disk.available)) libres sur \(format(disk.total))")
            print("Mémoire  \(formatMemory(Int64(memory.used))) sur \(formatMemory(Int64(memory.total)))")
            for row in processes.prefix(10) { print("\(column(formatMemory(row.memory)))  \(safe(row.name))") }
        }

    case .processus:
        let name = options.arguments.first ?? ProcessOrder.memory.rawValue
        guard let order = ProcessOrder(rawValue: name) else { throw UsageError("Tri inconnu : \(name). Choisissez memoire, processeur ou nom.") }
        let rows = Array(order.sort(SystemProbe.processes()).prefix(order == .name ? .max : 25))
        if options.json { try printJSON(rows) } else {
            for row in rows {
                let cpu = String(format: "%.1f", locale: Locale(identifier: "fr_FR"), row.cpu)
                print("\(column(formatMemory(row.memory)))  \(column(cpu + " %"))  \(safe(row.name)) (\(row.id))")
            }
        }

    case .reseau:
        let start = NetworkProbe.counters(), clock = ContinuousClock.now, sample = NetworkProbe.traffic()
        let connection = NetworkProbe.connection(), wifi = NetworkProbe.wifi()
        async let near = Task.detached { NetworkProbe.latency(to: connection.router ?? "") }.value
        async let far = Task.detached { NetworkProbe.latency(to: NetworkProbe.internetTarget) }.value
        try await Task.sleep(for: .seconds(2))
        let rate = NetworkProbe.counters().rate(since: start, seconds: NetworkProbe.seconds(from: clock, to: .now)) ?? NetworkRate()
        let apps = NetworkProbe.apps(from: sample, to: NetworkProbe.traffic(), ports: NetworkProbe.ports() ?? [], names: NetworkProbe.processNames()), (router, internet) = await (near, far)
        if options.json {
            struct Output: Encodable {
                let rate: NetworkRate, connection: ConnectionInfo, wifi: WiFiInfo?
                let routerLatency: Latency?, internetLatency: Latency?, apps: [AppTraffic]
            }
            try printJSON(Output(rate: rate, connection: connection, wifi: wifi, routerLatency: router, internetLatency: internet, apps: apps))
            break
        }
        func milliseconds(_ latency: Latency?) -> String {
            latency?.milliseconds.map { String(format: "%.1f ms", locale: Locale(identifier: "fr_FR"), $0) } ?? "pas de réponse"
        }
        print("Débit      \(formatRate(rate.received)) reçus, \(formatRate(rate.sent)) envoyés")
        print("Connexion  \(safe(connection.name))\(connection.address.map { ", adresse \($0)" } ?? "")")
        print("Latence    routeur \(milliseconds(router)), Internet \(milliseconds(internet))")
        if let wifi {
            let security = WiFiDescription.security(wifi.security).text, signal = WiFiDescription.signal(wifi.signal).text
            print("Wi-Fi      \(wifi.name.map(safe) ?? "nom caché par macOS"), signal \(signal) (\(wifi.signal) dBm), sécurité \(security)\(wifi.channel.map { ", canal \($0)" } ?? "")")
        }
        print("\n reception       envoi  processus")
        for app in apps {
            print("\(column(formatRate(app.rate.received)))  \(column(formatRate(app.rate.sent)))  \(safe(app.name)) (\(app.id))\(app.ports.map { "  " + $0.summary } ?? "")")
        }

    case .ports:
        if let argument = options.arguments.first, !["tcp", "udp"].contains(argument) { throw UsageError("Protocole inconnu : \(argument). Choisissez tcp ou udp.") }
        guard let uses = NetworkProbe.ports() else { fail("macOS n'a pas donné la liste des ports.", code: 1) }
        let rows = NetworkProbe.openPorts(uses, names: NetworkProbe.processNames())
            .filter { options.arguments.isEmpty || ($0.udp ? "udp" : "tcp") == options.arguments[0] }
        if options.json { try printJSON(rows) } else {
            for row in rows {
                print("\(column(String(row.port)))  \(row.proto)  \(row.localOnly ? "ce Mac  " : "réseau  ")  \(safe(row.name)) (\(row.pid))")
            }
        }

    case .arreter:
        guard let pid = Int32(options.arguments[0]), let row = SystemProbe.processes().first(where: { $0.id == pid }) else {
            throw UsageError("Aucun processus ne porte ce numéro : \(options.arguments[0])")
        }
        let title = "\(safe(row.name)) (\(row.id))"
        if let reason = ProcessStopper.refusal(row) { throw UsageError("\(title) : \(reason)") }
        guard options.apply else {
            print("\(title) serait \(options.force ? "arrêté de force" : "quitté"). Ajoutez --appliquer pour le faire.")
            break
        }
        switch await ProcessStopper.stop(row, force: options.force) {
        case .stopped: print("\(title) est arrêté.")
        case .stillRunning:
            print("\(title) tourne encore. Il attend peut-être une réponse, sinon ajoutez --forcer.")
            return 1
        case .refused(let reason): throw UsageError("\(title) : \(reason)")
        }

    case .nettoyer:
        return try remove(JunkScanner(pathGuard: pathGuard, running: SystemProbe.runningApps()).scan(), options, engine)
    case .gros:
        return try remove(LargeFileScanner(pathGuard: pathGuard, minimumSize: (options.minimumMB ?? 100) * 1_000_000,
                                           isCloudItem: Engine.isCloudItem).scan(), options, engine)
    case .doublons:
        let groups = DuplicateScanner(pathGuard: pathGuard, minimumSize: (options.minimumMB ?? 1) * 1_000_000,
                                      isCloudItem: Engine.isCloudItem).scan()
        return try remove(groups.flatMap(\.items), options, engine, groups: groups)
    case .traces:
        let scanner = PrivacyScanner(pathGuard: pathGuard, running: SystemProbe.runningApps())
        if scanner.isSafariHidden {
            FileHandle.standardError.write(Data("Safari est caché par macOS : donnez l'accès complet au disque à votre terminal.\n".utf8))
        }
        return try remove(scanner.scan(), options, engine)

    case .applis:
        let apps = AppScanner(pathGuard: pathGuard).installedApps()
        if options.json {
            struct Output: Encodable { let name, bundleID, path: String; let version: String? }
            try printJSON(apps.map { Output(name: $0.name, bundleID: $0.bundleID, path: $0.path, version: $0.version) })
        } else {
            for app in apps { print("\(safe(app.name))  \(app.version ?? "?")  \(app.bundleID)") }
        }

    case .desinstaller:
        let scanner = AppScanner(pathGuard: pathGuard)
        let apps = scanner.installedApps(), wanted = options.arguments[0].lowercased()
        let matches = apps.filter { $0.name.lowercased() == wanted || $0.bundleID.lowercased() == wanted || $0.path.lowercased() == wanted }
        guard let app = matches.first else { throw UsageError("Appli introuvable : \(options.arguments[0])") }
        guard matches.count == 1 else {
            throw UsageError("Plusieurs applis correspondent, donnez le chemin :\n" + matches.map(\.path).joined(separator: "\n"))
        }
        let plan = scanner.plan(for: app, installed: apps)
        if !options.json {
            if app.hasSystemComponents { print("Cette appli installe des composants système : préférez le désinstalleur de l'éditeur s'il existe.") }
            for path in plan.systemLeftovers { print("Laissé en place, droits administrateur requis : \(safe(path))") }
        }
        return try remove([plan.bundle] + plan.leftovers, options, engine)

    case .maj:
        let result = await UpdateChecker.check(AppScanner(pathGuard: pathGuard).installedApps())
        if options.json { try printJSON(result.updates) } else {
            for row in result.updates { print("\(safe(row.name))  \(row.current) vers \(row.latest)") }
            print("\(counted(result.updates.count, "mise à jour", "mises à jour")), \(counted(result.unknown, "appli non vérifiable", "applis non vérifiables")).")
        }

    case .carte:
        var folder = options.arguments.first ?? engine.home
        if !folder.hasPrefix("/") { folder = FileManager.default.currentDirectoryPath + "/" + folder }
        while folder.count > 1, folder.hasSuffix("/") { folder.removeLast() }
        guard FileIdentity.read(folder)?.kind == .directory else { throw UsageError("Dossier introuvable : \(folder)") }
        let map = DiskMap.scan(folder)
        if options.json { try printJSON(map.rows) } else {
            for row in map.rows {
                print("\(column(format(row.size)))  \(safe(row.path ?? row.name))\(row.note.map { "  (\($0))" } ?? "")")
            }
        }
        if !map.unreadable.isEmpty {
            let text = counted(map.unreadable.count, "dossier illisible non compté", "dossiers illisibles non comptés")
            FileHandle.standardError.write(Data("\(text).\n".utf8))
        }

    case .sophos:
        guard SophosCleaner.isPresent else { print("Pas de cache de Sophos sur ce Mac."); break }
        guard let action = options.arguments.first else {
            print("Cache de Sophos présent : \(SophosCache.path)\nSa taille demande un mot de passe administrateur : plumeau sophos mesurer")
            break
        }
        let before = try SophosCleaner.measure()
        print("\(format(before.size))  \(SophosCache.path)")
        guard action == "vider" else { break }
        guard options.apply else {
            print("Rien n'a été effacé. Ce sont des copies de secours contre les rançongiciels : ne les videz pas après une alerte.")
            print("Pour effacer pour de bon : plumeau sophos vider --appliquer")
            break
        }
        let after = try SophosCleaner.empty(measured: before.size, journal: engine.journal)
        print(after.complete ? "Cache vidé." : "Cache vidé en partie, il reste \(format(after.size)).")

    case .demarrage:
        let agents = SystemProbe.launchAgents(home: engine.home)
        guard let action = options.arguments.first else {
            if options.json { try printJSON(agents) } else {
                for agent in agents { print("\(agent.disabled ? "arrêté" : "actif ")  \(safe(agent.label))\(agent.locked.map { "  (\($0))" } ?? "")") }
            }
            return 0
        }
        guard ["activer", "desactiver"].contains(action), options.arguments.count == 2 else {
            throw UsageError("Utilisation : plumeau demarrage activer|desactiver IDENTIFIANT")
        }
        let matches = agents.filter { $0.label == options.arguments[1] }
        guard matches.count == 1 else { throw UsageError("Identifiant introuvable ou ambigu : \(options.arguments[1])") }
        if let error = SystemProbe.setAgent(matches[0], enabled: action == "activer") { fail(error, code: 1) }
        print(action == "activer" ? "Activé." : "Désactivé.")

    case .entretien:
        guard let name = options.arguments.first else {
            for task in Maintenance.allCases { print("\(task.rawValue) : \(task.title). \(task.detail)") }
            return 0
        }
        guard let task = Maintenance(rawValue: name) else { throw UsageError("Tâche inconnue : \(name)") }
        if let error = task.run() { fail(error, code: 1) }
        print(task.done)

    case .securite:
        let checks = SystemProbe.securityChecks()
        if options.json { try printJSON(checks) } else {
            for check in checks { print("\(check.state == .good ? "ok " : check.state == .warning ? "!! " : "?  ") \(check.title) : \(check.detail)") }
        }
        return checks.contains { $0.state == .warning } ? 1 : 0

    case .historique:
        let entries = engine.journal.entries()
        if options.json { try printJSON(entries) } else {
            for entry in entries {
                print("\(entry.id.uuidString.prefix(8))  \(entry.date.formatted(date: .numeric, time: .shortened))  \(entry.state.label)  \(safe(entry.originalPath))")
            }
        }

    case .restaurer:
        let prefix = options.arguments[0].uppercased()
        let matches = engine.journal.entries().filter { $0.id.uuidString.hasPrefix(prefix) }
        guard prefix.count >= 8, matches.count == 1, let entry = matches.first else {
            throw UsageError("Numéro introuvable. Voir : plumeau historique")
        }
        try engine.cleaner.restore(entry)
        print("Remis en place : \(safe(entry.originalPath))")
    }
    return 0
}

do {
    let options = try CommandOptions.parse(Array(CommandLine.arguments.dropFirst()),
                                           currentDirectory: FileManager.default.currentDirectoryPath)
    exit(try await run(options))
} catch let error as UsageError {
    fail(error.text, code: 2)
} catch {
    fail(error.localizedDescription, code: 1)
}
