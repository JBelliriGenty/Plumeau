import AppKit
import PlumeauCore
import PlumeauSystem
import SwiftUI

enum Section: String, CaseIterable, Identifiable {
    case overview, junk, large, duplicates, privacy, apps, updates, map, activity, network, startup, security, history
    var id: String { rawValue }

    var title: String {
        switch self {
        case .overview: return "Aperçu"
        case .junk: return "Nettoyage"
        case .apps: return "Applis"
        case .large: return "Gros fichiers"
        case .duplicates: return "Doublons"
        case .privacy: return "Traces de navigation"
        case .updates: return "Mises à jour"
        case .map: return "Carte du disque"
        case .activity: return "Activité"
        case .network: return "Réseau"
        case .startup: return "Optimisation"
        case .security: return "Sécurité"
        case .history: return "Historique"
        }
    }

    var icon: String {
        switch self {
        case .overview: return "gauge.with.needle"
        case .junk: return "wind"
        case .apps: return "square.grid.2x2"
        case .large: return "doc.viewfinder"
        case .duplicates: return "doc.on.doc"
        case .privacy: return "hand.raised"
        case .updates: return "arrow.down.circle"
        case .map: return "chart.bar.xaxis"
        case .activity: return "waveform.path.ecg"
        case .network: return "network"
        case .startup: return "bolt"
        case .security: return "lock.shield"
        case .history: return "clock.arrow.circlepath"
        }
    }
}

extension Section {
    static let groups: [(String?, [Section])] = [
        (nil, [.overview]),
        ("Faire de la place", [.junk, .large, .duplicates, .privacy]),
        ("Applis", [.apps, .updates]),
        ("Ce Mac", [.map, .activity, .network, .startup, .security]),
        (nil, [.history]),
    ]
}

/// Jauges à part : leur rafraîchissement ne doit pas redessiner toute l'appli.
@MainActor
final class Gauges: ObservableObject {
    @Published private(set) var cpu = 0.0
    @Published private(set) var memory = MemoryState()
    @Published private(set) var disk = DiskState()
    @Published private(set) var network = NetworkRate()
    /// Cinq minutes, une valeur toutes les cinq secondes.
    private(set) var networkHistory: [NetworkRate] = []
    static let historyLength = 60
    private var lastCounters: (value: NetworkCounters, date: ContinuousClock.Instant)?
    private var lastTicks: CPUTicks?
    private var count = 0
    private var timer: Timer?

    init() {
        refresh()
        let timer = Timer(timeInterval: 5, repeats: true) { [weak self] _ in Task { @MainActor in self?.refresh() } }
        timer.tolerance = 1
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    func refresh() {
        if let ticks = SystemProbe.cpuTicks() {
            if let last = lastTicks, ticks.total > last.total, ticks.busy >= last.busy {
                cpu = Double(ticks.busy - last.busy) / Double(ticks.total - last.total)
            }
            lastTicks = ticks
        }
        memory = SystemProbe.memory()
        refreshNetwork()
        // L'espace libre est long à calculer et change peu : une fois par minute.
        if count % 12 == 0 { disk = SystemProbe.disk() }
        count += 1
    }

    private func refreshNetwork() {
        let now = ContinuousClock.now, counters = NetworkProbe.counters()
        defer { lastCounters = (counters, now) }
        guard let last = lastCounters else { return }
        let rate = counters.rate(since: last.value, seconds: NetworkProbe.seconds(from: last.date, to: now)) ?? NetworkRate()
        networkHistory = (networkHistory + [rate]).suffix(Self.historyLength)
        network = rate
    }

    func refreshDisk() { disk = SystemProbe.disk() }
}

/// Processus de l'écran Activité, relus tant qu'il est affiché.
@MainActor
final class Activity: ObservableObject {
    @Published private(set) var rows: [ProcessRow] = []
    @Published var chosen: ProcessRow?
    @Published private(set) var stopping: Set<Int32> = []

    /// Rend un message seulement si le processus tourne encore.
    func stop(_ row: ProcessRow, force: Bool) async -> String? {
        guard stopping.insert(row.id).inserted else { return nil }
        defer { stopping.remove(row.id) }
        let outcome = await ProcessStopper.stop(row, force: force)
        rows = await Task.detached { SystemProbe.processes() }.value
        switch outcome {
        case .stopped: return nil
        case .stillRunning: return "« \(row.name) » tourne encore. Il attend peut-être une réponse de votre part, par exemple pour enregistrer un document."
        case .refused(let reason): return "« \(row.name) » n'a pas été arrêté. \(reason)"
        }
    }

    func watch() async {
        while !Task.isCancelled {
            if rows.isEmpty || NSApp.occlusionState.contains(.visible) {
                rows = await Task.detached { SystemProbe.processes() }.value
            }
            try? await Task.sleep(for: .seconds(3))
        }
    }
}

@MainActor
final class AppModel: ObservableObject {
    let home: String
    let pathGuard: PathGuard
    private let journal: Journal
    private let cleaner: Cleaner

    @Published var section: Section? = .overview
    @Published var message: String?

    let gauges = Gauges()
    @Published var processes: [ProcessRow] = []
    @Published private(set) var activityOrder = ProcessOrder.memory
    @Published private(set) var activityReversed = false
    /// Jauge affichée au-dessus de la liste. Un tri par nom la laisse en place.
    @Published private(set) var activityShowsCPU = false

    @Published var junk: [CleanItem] = []
    @Published var junkScanned = false
    @Published var sophosPresent = false
    @Published var sophosSize: Int64?
    @Published var sophosBusy = false
    @Published var large: [CleanItem] = []
    @Published var largeScanned = false
    @Published var duplicates: [DuplicateGroup] = []
    @Published var duplicatesScanned = false
    @Published var privacy: [CleanItem] = []
    @Published var privacyScanned = false
    @Published var safariHidden = false
    @Published var updates: [UpdateRow] = []
    @Published var updatesChecked = false
    @Published var updatesUnknown = 0
    @Published var snapshots: [String] = []
    @Published var apps: [InstalledApp] = []
    @Published var plan: UninstallPlan?
    /// Applis disparues pendant que Plumeau était ouvert, et dont il reste des fichiers.
    @Published var removedApps: [InstalledApp] = []
    @Published var selection: Set<String> = []
    @Published var busy: Set<Section> = []

    @Published var mapPath: String
    @Published var map = DiskMap()
    /// Dossiers déjà mesurés, pour remonter sans tout recalculer.
    private var mapCache: [String: DiskMap] = [:]
    /// Place libre au moment du calcul : si elle a changé, la carte est périmée.
    private var mapAvailable: Int64?
    private var mapTask: Task<Void, Never>?

    @Published var release: PlumeauRelease?
    @Published var installing = false
    @Published var checksDaily = UserDefaults.standard.object(forKey: "checksDaily") as? Bool ?? true {
        didSet { UserDefaults.standard.set(checksDaily, forKey: "checksDaily") }
    }

    @Published var agents: [AgentRow] = []
    @Published var checks: [SecurityCheck] = []
    @Published var history: [JournalEntry] = []

    init() {
        let engine = Engine()
        home = engine.home
        // Un faux dossier personnel sert aux essais : la carte ne doit pas en sortir.
        mapPath = engine.home == NSHomeDirectory() ? "/" : engine.home
        pathGuard = engine.pathGuard
        journal = engine.journal
        cleaner = engine.cleaner
    }

    func open(_ section: Section) async {
        switch section {
        case .overview, .startup:
            let home = home
            async let processes = Task.detached { SystemProbe.processes() }.value
            async let agents = Task.detached { SystemProbe.launchAgents(home: home) }.value
            self.processes = await processes
            self.agents = await agents
            if section == .startup { snapshots = await Task.detached { Maintenance.localSnapshots() }.value }
        case .apps: await loadApps()
        case .map:
            guard !busy.contains(.map) else { return }
            let available = await Task.detached { SystemProbe.disk().available }.value
            let stale = mapAvailable.map { abs($0 - available) > 1_000_000_000 } ?? true
            if !busy.contains(.map), map.rows.isEmpty || stale { loadMap(mapPath, again: stale) }
        case .security: checks = await Task.detached { SystemProbe.securityChecks() }.value
        case .history: history = journal.entries()
        case .junk: sophosPresent = SophosCleaner.isPresent
        case .large, .duplicates, .privacy, .updates, .activity, .network: break
        }
    }

    func showActivity(_ order: ProcessOrder) {
        sortActivity(by: order)
        section = .activity
    }

    func sortActivity(by order: ProcessOrder, reversed: Bool = false) {
        activityOrder = order
        activityReversed = reversed
        if order != .name { activityShowsCPU = order == .cpu }
    }

    // MARK: Mise à jour de Plumeau

    /// Au lancement puis toutes les heures ; GitHub n'est interrogé qu'une fois par jour.
    func watchForUpdates() async {
        while !Task.isCancelled {
            let last = UserDefaults.standard.object(forKey: "lastUpdateCheck") as? Date ?? .distantPast
            if checksDaily, abs(last.timeIntervalSinceNow) > 86_400 { await checkForUpdate(silent: true) }
            try? await Task.sleep(for: .seconds(3600))
        }
    }

    func checkForUpdate(silent: Bool) async {
        do {
            release = try await Updater.check()
            UserDefaults.standard.set(Date(), forKey: "lastUpdateCheck")
            if !silent, release == nil { message = "Plumeau est à jour." }
        } catch {
            if !silent { message = error.localizedDescription }
        }
    }

    func installUpdate() async {
        guard let release, !installing else { return }
        guard busy.isEmpty else { message = "Une analyse est en cours. Réessayez quand elle sera finie."; return }
        installing = true
        defer { installing = false }
        do {
            try await Updater.install(release)
            Updater.relaunch()
        } catch { message = error.localizedDescription }
    }

    // MARK: Analyses

    func scanJunk() async {
        busy.insert(.junk); defer { busy.remove(.junk) }
        let scanner = JunkScanner(pathGuard: pathGuard, running: SystemProbe.runningApps())
        let items = await Task.detached { scanner.scan() }.value
        replaceSelection(old: junk, new: items)
        junk = items
        junkScanned = true
    }

    func measureSophos() async {
        guard !sophosBusy else { return }
        sophosBusy = true; defer { sophosBusy = false }
        do { sophosSize = try await Task.detached { try SophosCleaner.measure() }.value.size }
        catch SophosCache.Problem.cancelled {}
        catch { message = error.localizedDescription }
    }

    func emptySophos() async {
        guard !sophosBusy, let before = sophosSize else { return }
        sophosBusy = true; defer { sophosBusy = false }
        let journal = journal
        do {
            let result = try await Task.detached { try SophosCleaner.empty(measured: before, journal: journal) }.value
            sophosSize = result.size
            mapCache = [:]
            map = DiskMap()
            message = (result.complete ? "Le cache de Sophos est vidé." : "Le cache est vidé en partie, il reste \(format(result.size)).")
                + "\nSi la place ne revient pas tout de suite, des instantanés Time Machine la retiennent. macOS les supprime en général sous 24 heures."
        } catch SophosCache.Problem.cancelled {
        } catch { message = error.localizedDescription }
    }

    func scanLarge() async {
        busy.insert(.large); defer { busy.remove(.large) }
        let scanner = LargeFileScanner(pathGuard: pathGuard, isCloudItem: Engine.isCloudItem)
        let items = await Task.detached { scanner.scan() }.value
        replaceSelection(old: large, new: items)
        large = items
        largeScanned = true
    }

    func scanDuplicates() async {
        busy.insert(.duplicates); defer { busy.remove(.duplicates) }
        let scanner = DuplicateScanner(pathGuard: pathGuard, isCloudItem: Engine.isCloudItem)
        let groups = await Task.detached { scanner.scan() }.value
        replaceSelection(old: duplicates.flatMap(\.items), new: groups.flatMap(\.items))
        duplicates = groups
        duplicatesScanned = true
    }

    /// Garde le plus ancien exemplaire de chaque groupe.
    func selectCopies() {
        for group in duplicates {
            selection.remove(group.items[0].path)
            selection.formUnion(group.items.dropFirst().map(\.path))
        }
    }

    func scanPrivacy() async {
        busy.insert(.privacy); defer { busy.remove(.privacy) }
        let pathGuard = pathGuard
        let (items, hidden) = await Task.detached {
            let scanner = PrivacyScanner(pathGuard: pathGuard, running: SystemProbe.runningApps())
            return (scanner.scan(), scanner.isSafariHidden)
        }.value
        safariHidden = hidden
        replaceSelection(old: privacy, new: items)
        privacy = items
        privacyScanned = true
    }

    func checkUpdates() async {
        busy.insert(.updates); defer { busy.remove(.updates) }
        if apps.isEmpty { await loadApps() }
        let result = await UpdateChecker.check(apps)
        updates = result.updates
        updatesUnknown = result.unknown
        updatesChecked = true
    }

    func perform(_ task: Maintenance) async {
        let error = await Task.detached { task.run() }.value
        message = error ?? task.done
    }

    func loadApps() async {
        busy.insert(.apps); defer { busy.remove(.apps) }
        let scanner = AppScanner(pathGuard: pathGuard)
        let known = apps + removedApps
        let (installed, removed) = await Task.detached { () -> ([InstalledApp], [InstalledApp]) in
            let installed = scanner.installedApps()
            let removed = known.filter { app in
                FileIdentity.read(app.path) == nil && !scanner.plan(for: app, installed: installed).leftovers.isEmpty
            }
            return (installed, removed)
        }.value
        apps = installed
        removedApps = removed
        if let plan, !(installed + removed).contains(where: { $0.path == plan.app.path }) { self.plan = nil }
    }

    func choose(_ app: InstalledApp) async {
        busy.insert(.apps); defer { busy.remove(.apps) }
        let scanner = AppScanner(pathGuard: pathGuard)
        let plan = await Task.detached { scanner.plan(for: app, installed: scanner.installedApps()) }.value
        replaceSelection(old: self.plan.map { [$0.bundle] + $0.leftovers } ?? [], new: [plan.bundle] + plan.leftovers)
        self.plan = plan
    }

    private func replaceSelection(old: [CleanItem], new: [CleanItem]) {
        selection.subtract(old.map(\.path))
        selection.formUnion(new.filter(\.preselected).map(\.path))
    }

    func loadMap(_ path: String, again: Bool = false) {
        mapTask?.cancel()
        mapPath = path
        if again { mapCache = [:] }
        if let known = mapCache[path] {
            map = known
            busy.remove(.map)
            return
        }
        map = DiskMap()
        busy.insert(.map)
        mapTask = Task {
            let (partial, feed) = AsyncStream.makeStream(of: DiskMap.self, bufferingPolicy: .bufferingNewest(1))
            if mapCache.isEmpty { mapAvailable = await Task.detached { SystemProbe.disk().available }.value }
            let work = Task.detached { () -> DiskMap in
                defer { feed.finish() }
                return DiskMap.scan(path) { feed.yield($0) }
            }
            await withTaskCancellationHandler {
                for await step in partial where !Task.isCancelled { map = step }
                let result = await work.value
                guard !Task.isCancelled else { return }
                map = result
                mapCache[path] = result
                busy.remove(.map)
            } onCancel: { work.cancel() }
        }
    }

    // MARK: Actions

    func clean(_ items: [CleanItem], in section: Section) async {
        let cleaner = cleaner
        let chosen = items.filter { selection.contains($0.path) }
        guard !chosen.isEmpty else { return }
        busy.insert(section)
        let groups = duplicates, selected = selection
        let report = await Task.detached { () -> CleanReport in
            switch section {
            case .duplicates: return cleaner.cleanDuplicates(groups, selected: selected)
            case .apps: return cleaner.uninstall(chosen)
            default: return cleaner.clean(chosen)
            }
        }.value
        busy.remove(section)

        var lines = ["\(counted(report.trashed.count, "élément mis", "éléments mis")) à la corbeille, \(format(report.bytes))."]
        if !report.trashed.isEmpty { lines.append("La place sera libérée quand vous viderez la corbeille.") }
        if !report.failures.isEmpty {
            lines.append("\(counted(report.failures.count, "élément laissé", "éléments laissés")) en place :")
            lines += report.failures.prefix(5).map { "• \(($0.path as NSString).lastPathComponent) : \($0.reason)" }
        }
        if report.permissionDenied {
            lines.append("macOS a bloqué Plumeau. Autorisez-le dans Réglages Système, Confidentialité et sécurité, sous « Gestion des apps » et « Accès complet au disque », puis rouvrez-le. Si une appli reste bloquée, mettez-la à la corbeille depuis le Finder, avec votre mot de passe.")
        }
        message = lines.joined(separator: "\n")

        switch section {
        case .junk: await scanJunk()
        case .large: await scanLarge()
        case .duplicates: await scanDuplicates()
        case .privacy: await scanPrivacy()
        case .apps:
            if let plan, FileIdentity.read(plan.app.path) != nil { await choose(plan.app) } else { plan = nil }
            await loadApps()
        default: break
        }
    }

    func restore(_ entry: JournalEntry) {
        do {
            try cleaner.restore(entry)
            message = "« \(entry.title) » est revenu à sa place."
        } catch { message = error.localizedDescription }
        history = journal.entries()
    }

    func toggle(_ agent: AgentRow, enabled: Bool) async {
        let error = await Task.detached { SystemProbe.setAgent(agent, enabled: enabled) }.value
        if let error { message = error }
        await open(.startup)
    }

    func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: path)])
    }

    /// Le Finder garde la main sur la seule étape définitive, avec sa propre confirmation.
    func openTrash() {
        NSWorkspace.shared.open(URL(fileURLWithPath: home + "/.Trash"))
    }

    func openFullDiskAccess() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles") {
            NSWorkspace.shared.open(url)
        }
    }
}
