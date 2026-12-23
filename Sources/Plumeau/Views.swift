import PlumeauCore
import PlumeauSystem
import SwiftUI

extension Color {
    static let plume = Color(red: 0.80, green: 0.36, blue: 0.24)
    static let sauge = Color(red: 0.33, green: 0.55, blue: 0.46)
    static let ocre = Color(red: 0.82, green: 0.60, blue: 0.22)
}

struct RootView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        NavigationSplitView {
            List(selection: $model.section) {
                ForEach(Array(Section.groups.enumerated()), id: \.offset) { _, group in
                    if let title = group.0 {
                        SwiftUI.Section(title) { rows(group.1) }
                    } else {
                        rows(group.1)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 200)
        } detail: {
            VStack(spacing: 0) {
                if let release = model.release { UpdateBanner(release: release) }
                detail
            }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .navigationTitle((model.section ?? .overview).title)
                .task(id: model.section) { await model.open(model.section ?? .overview) }
        }
        .tint(.plume)
        .alert("Plumeau", isPresented: Binding(get: { model.message != nil }, set: { if !$0 { model.message = nil } })) {
            Button("OK") { model.message = nil }
        } message: { Text(model.message ?? "") }
    }

    private func rows(_ sections: [Section]) -> some View {
        ForEach(sections) { Label($0.title, systemImage: $0.icon).tag($0) }
    }

    @ViewBuilder var detail: some View {
        switch model.section ?? .overview {
        case .overview: OverviewView(gauges: model.gauges)
        case .junk:
            VStack(spacing: 0) {
            if model.sophosPresent { SophosBanner() }
            CleanListView(section: .junk, items: model.junk, scanned: model.junkScanned,
                          intro: "Caches, journaux de plus d'une semaine et fichiers de développement. Les applis les recréent seules.",
                          scan: { await model.scanJunk() })
            }
        case .large:
            CleanListView(section: .large, items: model.large, scanned: model.largeScanned,
                          intro: "Fichiers de plus de 100 Mo dans vos dossiers. Les photothèques et les fichiers iCloud sont laissés de côté.",
                          scan: { await model.scanLarge() })
        case .duplicates: DuplicatesView()
        case .privacy:
            VStack(spacing: 0) {
            if model.safariHidden { SafariAccessBanner() }
            CleanListView(section: .privacy, items: model.privacy, scanned: model.privacyScanned,
                          intro: "Historique et cookies de Safari, Chrome, Edge, Brave, Vivaldi, Arc et Firefox. Ces traces restent lisibles dans la corbeille tant qu'elle n'est pas vidée.",
                          scan: { await model.scanPrivacy() })
            }
        case .updates: UpdatesView()
        case .apps: AppsView()
        case .map: MapView()
        case .activity: ActivityView(gauges: model.gauges)
        case .network: NetworkView(gauges: model.gauges)
        case .startup: StartupView()
        case .security: SecurityView()
        case .history: HistoryView()
        }
    }
}

struct UpdateBanner: View {
    @EnvironmentObject var model: AppModel
    let release: PlumeauRelease

    var body: some View {
        HStack {
            Image(systemName: "arrow.down.circle.fill").foregroundStyle(Color.sauge)
            Text("Plumeau \(release.version) est disponible.")
            Link("Voir les changements", destination: release.page)
            Spacer()
            if model.installing { ProgressView().controlSize(.small) }
            Button("Installer et relancer") { Task { await model.installUpdate() } }.disabled(model.installing)
        }
        .padding(12)
        .background(Color.sauge.opacity(0.14))
    }
}

// MARK: Aperçu

struct GaugeCard: View {
    let title: String, value: Double, caption: String, color: Color
    let hint: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { card }.buttonStyle(.plain).help(hint).accessibilityHint(hint)
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
            }
            Text(value.formatted(.percent.precision(.fractionLength(0))))
                .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
            Bar(fraction: value, color: color).frame(height: 8)
            Text(caption).font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).frame(height: 16)
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
        .contentShape(RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct NetworkCard: View {
    @ObservedObject var gauges: Gauges
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("Réseau").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.secondary).accessibilityHidden(true)
                }
                Text(formatRate(gauges.network.received)).lineLimit(1).minimumScaleFactor(0.6)
                    .font(.system(size: 34, weight: .semibold, design: .rounded)).monospacedDigit()
                Sparkline(values: gauges.networkHistory.map(\.received), color: .sauge).frame(height: 8)
                Text("reçus, \(formatRate(gauges.network.sent)) envoyés").font(.callout).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.7).frame(height: 16)
            }
            .card()
            .contentShape(RoundedRectangle(cornerRadius: 14))
            .accessibilityElement(children: .combine)
        }
        .buttonStyle(.plain).help("Voir le détail du réseau")
    }
}

struct Bar: View {
    let fraction: Double, color: Color
    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .leading) {
                Capsule().fill(.quaternary)
                Capsule().fill(color).frame(width: max(4, proxy.size.width * min(1, max(0, fraction))))
            }
        }
    }
}

struct OverviewView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var gauges: Gauges

    private func tile(_ card: some View) -> some View { card.frame(minWidth: 185, idealWidth: 185, maxWidth: .infinity) }

    private var diskCard: some View {
        GaugeCard(title: "Disque", value: gauges.disk.fraction,
                  caption: "\(format(gauges.disk.available)) libres sur \(format(gauges.disk.total))", color: .plume,
                  hint: "Ouvrir la carte du disque") { model.section = .map }
    }

    private var memoryCard: some View {
        GaugeCard(title: "Mémoire", value: gauges.memory.fraction,
                  caption: "\(formatMemory(Int64(gauges.memory.used))) sur \(formatMemory(Int64(gauges.memory.total)))", color: .sauge,
                  hint: "Voir les processus qui prennent le plus de mémoire") { model.showActivity(.memory) }
    }

    private var cpuCard: some View {
        GaugeCard(title: "Processeur", value: gauges.cpu,
                  caption: "\(ProcessInfo.processInfo.activeProcessorCount) cœurs", color: .ocre,
                  hint: "Voir les processus qui prennent le plus de processeur") { model.showActivity(.cpu) }
    }

    private var networkCard: some View { NetworkCard(gauges: gauges) { model.section = .network } }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                // Quatre tuiles de front, ou deux par deux dans une fenêtre étroite.
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 14) { tile(diskCard); tile(memoryCard); tile(cpuCard); tile(networkCard) }
                    VStack(spacing: 14) {
                        HStack(spacing: 14) { diskCard; memoryCard }
                        HStack(spacing: 14) { cpuCard; networkCard }
                    }
                }
                HStack {
                    Button("Chercher ce qui peut partir") {
                        model.section = .junk
                        Task { await model.scanJunk() }
                    }
                    .buttonStyle(.borderedProminent).controlSize(.large)
                    Button("Ouvrir la corbeille") { model.openTrash() }.controlSize(.large)
                }
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ce qui occupe la mémoire").font(.title3.weight(.semibold))
                    ProcessList(rows: Array(model.processes.prefix(8)))
                    Text("La mémoire réservée à la puce graphique, par exemple par un modèle d'IA, compte dans le total mais pas toujours dans cette liste.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            .padding(24)
        }
    }
}

struct ProcessList: View {
    let rows: [ProcessRow]
    var divided = true
    var body: some View {
        ForEach(rows) { row in
            HStack {
                Text(row.name).lineLimit(1)
                Spacer()
                Text("\(row.cpu.formatted(.number.precision(.fractionLength(1)))) %")
                    .foregroundStyle(.secondary).frame(width: 80, alignment: .trailing)
                Text(formatMemory(row.memory)).frame(width: 90, alignment: .trailing)
            }
            .monospacedDigit()
            if divided { Divider() }
        }
    }
}

/// Titre de colonne cliquable.
struct ColumnHeading: View {
    let title: String, active: Bool, up: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 3) {
                Text(title).fontWeight(active ? .semibold : .regular)
                if active { Image(systemName: up ? "chevron.up" : "chevron.down").imageScale(.small) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Trier par cette colonne")
        .accessibilityLabel("Trier par \(title)")
        .accessibilityValue(active ? (up ? "ordre croissant" : "ordre décroissant") : "")
    }
}

struct ProcessIcon: View {
    let pid: Int32
    var body: some View {
        Group {
            if let icon = NSRunningApplication(processIdentifier: pid)?.icon {
                Image(nsImage: icon).resizable()
            } else {
                Image(systemName: "gearshape").foregroundStyle(.secondary)
            }
        }
        .frame(width: 20, height: 20)
    }
}

// MARK: Activité

struct ActivityView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var gauges: Gauges
    @StateObject private var activity = Activity()

    private var cores: Int { ProcessInfo.processInfo.activeProcessorCount }

    var body: some View {
        VStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    Text("Mémoire").foregroundStyle(model.activityShowsCPU ? .secondary : .primary)
                    Toggle("Afficher le processeur", isOn: Binding(
                        get: { model.activityShowsCPU }, set: { model.sortActivity(by: $0 ? .cpu : .memory) }))
                        .toggleStyle(.switch).labelsHidden()
                    Text("Processeur").foregroundStyle(model.activityShowsCPU ? .primary : .secondary)
                }
                if model.activityShowsCPU { processor } else { memory }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            Divider()
            HStack {
                heading("Processus", .name)
                Spacer()
                heading("Processeur", .cpu).frame(width: 90, alignment: .trailing)
                heading("Mémoire", .memory).frame(width: 90, alignment: .trailing)
                Color.clear.frame(width: 28, height: 1)
            }
            .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.vertical, 6)
            if activity.rows.isEmpty {
                ProgressView("Lecture des processus…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(model.activityOrder.sort(activity.rows, reversed: model.activityReversed)) { row($0) }
            }
        }
        .task { await activity.watch() }
        .confirmationDialog("Arrêter « \(activity.chosen?.name ?? "") » ?",
                            isPresented: Binding(get: { activity.chosen != nil }, set: { if !$0 { activity.chosen = nil } }),
                            presenting: activity.chosen) { process in
            Button("Quitter") { stop(process, force: false) }
            Button("Forcer à quitter", role: .destructive) { stop(process, force: true) }
            Button("Annuler", role: .cancel) {}
        } message: { _ in
            Text("Quitter laisse l'appli proposer d'enregistrer. Forcer l'arrête aussitôt : ce qui n'est pas enregistré est perdu. macOS relance certains services de lui-même.")
        }
    }

    /// Un premier clic trie par cette colonne, un second inverse l'ordre.
    private func heading(_ title: String, _ order: ProcessOrder) -> some View {
        let active = model.activityOrder == order
        return ColumnHeading(title: title, active: active, up: (order == .name) != model.activityReversed) {
            model.sortActivity(by: order, reversed: active && !model.activityReversed)
        }
    }

    private var memory: some View {
        let state = gauges.memory
        return VStack(alignment: .leading, spacing: 8) {
            Text("\(formatMemory(Int64(state.used))) utilisés sur \(formatMemory(Int64(state.total)))").font(.title3.weight(.semibold))
            Bar(fraction: state.fraction, color: .sauge).frame(height: 8)
            Text("Applis \(formatMemory(Int64(state.app))), système \(formatMemory(Int64(state.wired))), compressée \(formatMemory(Int64(state.compressed)))")
            Text("La mémoire réservée à la puce graphique n'apparaît pas toujours dans la liste.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private var processor: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("\(gauges.cpu.formatted(.percent.precision(.fractionLength(0)))) du processeur utilisé").font(.title3.weight(.semibold))
            Bar(fraction: gauges.cpu, color: .ocre).frame(height: 8)
            Text("Dans la liste, 100 % représente un cœur entier. Ce Mac en a \(cores).")
                .font(.callout).foregroundStyle(.secondary)
        }
        .monospacedDigit()
    }

    private func row(_ process: ProcessRow) -> some View {
        HStack {
            ProcessIcon(pid: process.id)
            Text(process.name).lineLimit(1)
            Spacer()
            Text("\(process.cpu.formatted(.number.precision(.fractionLength(1)))) %").frame(width: 90, alignment: .trailing)
            Text(formatMemory(process.memory)).frame(width: 90, alignment: .trailing)
            stopButton(process).frame(width: 28)
        }
        .monospacedDigit()
        .help("Processus \(process.id)")
    }

    @ViewBuilder private func stopButton(_ process: ProcessRow) -> some View {
        if activity.stopping.contains(process.id) {
            ProgressView().controlSize(.small)
        } else if let reason = ProcessStopper.refusal(process) {
            Image(systemName: "lock").foregroundStyle(.tertiary).help(reason).accessibilityLabel(reason)
        } else {
            Button { activity.chosen = process } label: { Image(systemName: "xmark.circle") }
                .buttonStyle(.borderless).help("Arrêter ce processus").accessibilityLabel("Arrêter \(process.name)")
        }
    }

    private func stop(_ process: ProcessRow, force: Bool) {
        Task { if let text = await activity.stop(process, force: force) { model.message = text } }
    }
}

// MARK: Listes à cocher

struct ItemRow: View {
    @EnvironmentObject var model: AppModel
    let item: CleanItem
    var title: String?

    var body: some View {
        Toggle(isOn: Binding(
            get: { model.selection.contains(item.path) },
            set: { if $0 { model.selection.insert(item.path) } else { model.selection.remove(item.path) } })) {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(title ?? item.name).lineLimit(1).truncationMode(.middle)
                    Text(item.note ?? (item.path as NSString).abbreviatingWithTildeInPath)
                        .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
                Spacer()
                Text(format(item.size)).monospacedDigit().foregroundStyle(.secondary)
            }
        }
        .help(item.path)
        .contextMenu { Button("Afficher dans le Finder") { model.reveal(item.path) } }
    }
}

struct TrashBar: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var confirm = Flag()
    let items: [CleanItem]
    let section: Section

    private var chosen: [CleanItem] { items.filter { model.selection.contains($0.path) } }

    var body: some View {
        HStack {
            Text("\(counted(chosen.count, "sélectionné", "sélectionnés")), \(format(chosen.reduce(0) { $0 + $1.size }))").monospacedDigit()
            Spacer()
            Button("Mettre à la corbeille…") { confirm.on = true }
                .buttonStyle(.borderedProminent)
                .disabled(chosen.isEmpty || model.busy.contains(section))
        }
        .padding(16)
        .background(.bar)
        .confirmationDialog("Mettre \(counted(chosen.count, "élément", "éléments")) à la corbeille ?", isPresented: $confirm.on) {
            Button("Mettre à la corbeille", role: .destructive) { Task { await model.clean(items, in: section) } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Rien n'est effacé pour de bon. Vous pourrez les remettre en place depuis l'Historique tant que la corbeille n'est pas vidée.")
        }
    }
}

final class Flag: ObservableObject { @Published var on = false }
final class Query: ObservableObject { @Published var text = "" }

struct CleanListView: View {
    @EnvironmentObject var model: AppModel
    let section: Section
    let items: [CleanItem]
    let scanned: Bool
    let intro: String
    let scan: () async -> Void

    private var groups: [(String, [CleanItem])] {
        if section == .privacy { return [("Navigateurs", items)] }
        guard section == .junk else { return [("Du plus gros au plus petit", items)] }
        return [("Caches", Purpose.cache), ("Journaux", .log), ("Développement", .developer)]
            .map { title, purpose in (title, items.filter { $0.purpose == purpose }) }
            .filter { !$0.1.isEmpty }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text(intro).foregroundStyle(.secondary)
                Spacer()
                Button(scanned ? "Relancer l'analyse" : "Analyser") { Task { await scan() } }
                    .disabled(model.busy.contains(section))
            }
            .padding(16)
            if model.busy.contains(section) {
                ProgressView("Analyse en cours…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if items.isEmpty {
                ContentUnavailableView(scanned ? "Rien à retirer" : "Pas encore analysé", systemImage: section.icon,
                                       description: Text(scanned ? "Aucun élément ne correspond." : "Lancez l'analyse. Elle ne modifie rien."))
                    .frame(maxHeight: .infinity)
            } else {
                List {
                    ForEach(groups, id: \.0) { title, rows in
                        SwiftUI.Section("\(title) (\(format(rows.reduce(0) { $0 + $1.size })))") {
                            ForEach(rows) { ItemRow(item: $0) }
                        }
                    }
                }
                TrashBar(items: items, section: section)
            }
        }
    }
}

// MARK: Cache de Sophos

struct SophosBanner: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var confirm = Flag()

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "shield.lefthalf.filled").foregroundStyle(Color.ocre)
            VStack(alignment: .leading, spacing: 4) {
                Text(model.sophosSize.map { "Cache de Sophos : \(format($0))" } ?? "Sophos garde un cache sur ce Mac").font(.headline)
                Text("Ces copies de secours contre les rançongiciels peuvent gonfler à cause de fausses alertes. Il faut un mot de passe administrateur pour les mesurer.")
                    .foregroundStyle(.secondary).lineLimit(4)
                Link("Lire la fiche de Sophos", destination: SophosCache.help)
            }
            Spacer()
            if model.sophosBusy {
                ProgressView().controlSize(.small)
            } else {
                Button("Mesurer") { Task { await model.measureSophos() } }
                if let size = model.sophosSize, size > 1_000_000 { Button("Vider…") { confirm.on = true } }
            }
        }
        .padding(16)
        .background(Color.ocre.opacity(0.12))
        .confirmationDialog("Effacer définitivement le cache de Sophos ?", isPresented: $confirm.on) {
            Button("Effacer \(format(model.sophosSize ?? 0))", role: .destructive) { Task { await model.emptySophos() } }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Ce contenu ne va pas à la corbeille et ne pourra pas être remis en place. N'effacez rien si Sophos signale un rançongiciel ou si des fichiers sont devenus illisibles. Si Sophos est géré par une entreprise, demandez d'abord à son administrateur.")
        }
    }
}

// MARK: Traces de navigation

struct SafariAccessBanner: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "lock.fill").foregroundStyle(Color.ocre)
            VStack(alignment: .leading, spacing: 4) {
                Text("macOS cache les données de Safari").font(.headline)
                Text("Ajoutez Plumeau dans Réglages Système, Confidentialité et sécurité, Accès complet au disque. Quittez puis rouvrez Plumeau, et relancez l'analyse.")
                    .foregroundStyle(.secondary).lineLimit(4)
            }
            Spacer()
            Button("Ouvrir les réglages") { model.openFullDiskAccess() }
        }
        .padding(16)
        .background(Color.ocre.opacity(0.12))
    }
}

// MARK: Doublons

struct DuplicatesView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("Fichiers de plus de 1 Mo au contenu identique. Les projets Git et les fichiers iCloud sont laissés de côté.")
                    .foregroundStyle(.secondary)
                Spacer()
                if !model.duplicates.isEmpty { Button("Cocher les copies") { model.selectCopies() } }
                Button(model.duplicatesScanned ? "Relancer l'analyse" : "Analyser") { Task { await model.scanDuplicates() } }
            }
            .disabled(model.busy.contains(.duplicates))
            .padding(16)
            if model.busy.contains(.duplicates) {
                ProgressView("Comparaison des fichiers…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.duplicates.isEmpty {
                ContentUnavailableView(model.duplicatesScanned ? "Aucun doublon" : "Pas encore analysé", systemImage: "doc.on.doc",
                                       description: Text(model.duplicatesScanned ? "Chaque fichier est unique." : "Lancez l'analyse. Elle ne modifie rien."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.duplicates) { group in
                        SwiftUI.Section("\(group.items.count) exemplaires, \(format(group.reclaimable)) en trop") {
                            ForEach(group.items) { ItemRow(item: $0) }
                        }
                    }
                }
                Text("Un exemplaire reste toujours en place. Si macOS partage déjà le contenu entre deux copies, la place gagnée sera plus faible.")
                    .font(.caption).foregroundStyle(.secondary).padding(8)
                TrashBar(items: model.duplicates.flatMap(\.items), section: .duplicates)
            }
        }
    }
}

// MARK: Mises à jour

struct UpdatesView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline) {
                Text("La vérification interroge l'App Store et le site de chaque éditeur. Plumeau n'installe pas les mises à jour des autres applis.")
                    .foregroundStyle(.secondary)
                Spacer()
                Button("Vérifier") { Task { await model.checkUpdates() } }.disabled(model.busy.contains(.updates))
            }
            .padding(16)
            HStack {
                Text("Plumeau \(Updater.currentVersion ?? "en développement")").font(.headline)
                Toggle("Vérifier chaque jour", isOn: $model.checksDaily)
                Spacer()
                Button("Vérifier Plumeau") { Task { await model.checkForUpdate(silent: false) } }
            }
            .padding(.horizontal, 16).padding(.bottom, 12)
            Divider()
            if model.busy.contains(.updates) {
                ProgressView("Vérification…").frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if model.updates.isEmpty {
                ContentUnavailableView(model.updatesChecked ? "Aucune mise à jour trouvée" : "Pas encore vérifié", systemImage: "arrow.down.circle",
                                       description: Text(model.updatesChecked ? unknown : "La liste de vos applis n'est envoyée qu'à votre demande."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List {
                    ForEach(model.updates) { row in
                        HStack {
                            Image(nsImage: NSWorkspace.shared.icon(forFile: row.path)).resizable().frame(width: 26, height: 26)
                            VStack(alignment: .leading) {
                                Text(row.name)
                                Text("\(row.current) vers \(row.latest)").font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button(row.store == nil ? "Ouvrir l'appli" : "Voir dans l'App Store") {
                                NSWorkspace.shared.open(row.store ?? URL(fileURLWithPath: row.path))
                            }
                        }
                    }
                    if model.updatesUnknown > 0 { Text(unknown).font(.callout).foregroundStyle(.secondary) }
                }
            }
        }
    }

    private var unknown: String {
        model.updatesUnknown == 0 ? "Toutes les applis ont pu être vérifiées."
            : "\(counted(model.updatesUnknown, "appli n'a pas pu être vérifiée", "applis n'ont pas pu être vérifiées"))."
    }
}

// MARK: Applis

struct AppsView: View {
    @EnvironmentObject var model: AppModel
    @StateObject private var query = Query()

    private var shown: [InstalledApp] {
        query.text.isEmpty ? model.apps : model.apps.filter { $0.name.localizedCaseInsensitiveContains(query.text) }
    }

    var body: some View {
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                TextField("Chercher une appli", text: $query.text).textFieldStyle(.roundedBorder).padding(12)
                List {
                    ForEach(shown) { row($0) }
                    if !model.removedApps.isEmpty {
                        SwiftUI.Section("Supprimées, avec des restes") { ForEach(model.removedApps) { row($0) } }
                    }
                }
            }
            .frame(width: 270)
            Divider()
            if let plan = model.plan {
                planView(plan)
            } else {
                ContentUnavailableView("Choisissez une appli", systemImage: "square.grid.2x2",
                                       description: Text("Plumeau cherchera aussi les fichiers qu'elle a laissés."))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            // Une appli a pu être retirée depuis le Finder.
            Task { await model.loadApps() }
        }
    }

    private func row(_ app: InstalledApp) -> some View {
        Button { Task { await model.choose(app) } } label: {
            HStack {
                Image(nsImage: NSWorkspace.shared.icon(forFile: app.path)).resizable().frame(width: 26, height: 26)
                VStack(alignment: .leading) {
                    Text(app.name)
                    Text(app.version ?? "Version inconnue").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(model.plan?.app.id == app.id ? Color.plume.opacity(0.18) : Color.clear)
    }

    private func planView(_ plan: UninstallPlan) -> some View {
        VStack(spacing: 0) {
            List {
                if FileIdentity.read(plan.app.path) != nil {
                    SwiftUI.Section("Appli") { ItemRow(item: plan.bundle) }
                }
                if plan.app.hasSystemComponents {
                    Label("Cette appli installe des composants système. Utilisez d'abord le désinstalleur de l'éditeur s'il existe.",
                          systemImage: "exclamationmark.triangle").foregroundStyle(Color.ocre)
                }
                if !plan.leftovers.isEmpty {
                    SwiftUI.Section("Ses fichiers") { ForEach(plan.leftovers) { ItemRow(item: $0) } }
                }
                if !plan.systemLeftovers.isEmpty {
                    SwiftUI.Section("Demandent les droits administrateur, laissés en place") {
                        ForEach(plan.systemLeftovers, id: \.self) { Text($0).font(.callout).textSelection(.enabled) }
                    }
                }
            }
            TrashBar(items: (FileIdentity.read(plan.app.path) != nil ? [plan.bundle] : []) + plan.leftovers, section: .apps)
        }
    }
}

// MARK: Carte du disque

struct MapView: View {
    @EnvironmentObject var model: AppModel

    private var title: String {
        model.mapPath == "/" ? "Tout le disque" : (model.mapPath as NSString).abbreviatingWithTildeInPath
    }

    var body: some View {
        let largest = Double(max(1, model.map.rows.first { $0.kind != .reclaimable }?.size ?? 1))
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Button { model.loadMap((model.mapPath as NSString).deletingLastPathComponent) } label: {
                    Label("Dossier parent", systemImage: "chevron.up")
                }
                .disabled(model.mapPath == "/")
                Text(title).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                Spacer()
                if model.busy.contains(.map) {
                    ProgressView().controlSize(.small)
                    Text("Calcul en cours").foregroundStyle(.secondary)
                } else {
                    Button("Actualiser") { model.loadMap(model.mapPath, again: true) }
                }
                Text("\(format(model.map.used)) occupés").monospacedDigit()
            }
            .padding(16)
            if !model.map.unreadable.isEmpty { unreadable }
            List(model.map.rows) { row in
                if let path = row.path {
                    Button { if row.kind == .folder { model.loadMap(path) } else { model.reveal(path) } } label: { line(row, largest) }
                        .buttonStyle(.plain)
                        .contextMenu { Button("Afficher dans le Finder") { model.reveal(path) } }
                } else {
                    line(row, largest)
                }
            }
        }
    }

    private func line(_ row: MapRow, _ largest: Double) -> some View {
        HStack {
            Image(systemName: row.kind == .folder ? "folder" : row.kind == .file ? "doc" : "internaldrive")
                .foregroundStyle(.secondary).frame(width: 20)
            VStack(alignment: .leading, spacing: 2) {
                Text(row.name).lineLimit(1)
                if let note = row.note, row.kind != .reclaimable { Text(note).font(.caption).foregroundStyle(.secondary) }
            }
            .frame(width: 220, alignment: .leading)
            if row.kind == .reclaimable {
                Text(row.note ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(3)
                Spacer()
            } else {
                Bar(fraction: Double(row.size) / largest, color: row.kind == .other ? .ocre : .plume).frame(height: 10)
            }
            Text(format(row.size)).monospacedDigit().frame(width: 90, alignment: .trailing)
        }
        .contentShape(Rectangle())
    }

    private var unreadable: some View {
        HStack {
            Image(systemName: "lock.fill").foregroundStyle(Color.ocre)
            Text("\(counted(model.map.unreadable.count, "dossier illisible n'est pas compté", "dossiers illisibles ne sont pas comptés")). L'accès complet au disque en ouvre une partie.")
                .help(model.map.unreadable.prefix(20).joined(separator: "\n"))
            Spacer()
            Button("Ouvrir les réglages") { model.openFullDiskAccess() }
        }
        .padding(12)
        .background(Color.ocre.opacity(0.12))
    }
}

// MARK: Optimisation

struct StartupView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            SwiftUI.Section("Lancés automatiquement") {
                if model.agents.isEmpty { Text("Aucun élément trouvé.").foregroundStyle(.secondary) }
                ForEach(model.agents) { agent in
                    if let reason = agent.locked {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(agent.label)
                                Text(reason).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Label("Verrouillé", systemImage: "lock").foregroundStyle(.secondary)
                        }
                        .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                    } else {
                    Toggle(isOn: Binding(get: { !agent.disabled }, set: { on in Task { await model.toggle(agent, enabled: on) } })) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(agent.label)
                            Text(agent.program).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .toggleStyle(.switch)
                    }
                }
            }
            SwiftUI.Section("Entretien") {
                ForEach(Maintenance.allCases) { task in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(task.title)
                            Text(task.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Lancer") { Task { await model.perform(task) } }
                    }
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
                }
                if !model.snapshots.isEmpty {
                    Text("Time Machine garde \(counted(model.snapshots.count, "instantané local", "instantanés locaux")) sur ce disque. macOS les retire seul quand la place manque.")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
            SwiftUI.Section("Les plus gourmands en processeur") {
                ProcessList(rows: Array(model.processes.sorted { $0.cpu > $1.cpu }.prefix(10)), divided: false)
            }
        }
    }
}

// MARK: Sécurité

struct SecurityView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List {
            SwiftUI.Section("État de ce Mac") {
                ForEach(model.checks) { check in
                    HStack(spacing: 12) {
                        Image(systemName: check.state == .good ? "checkmark.circle.fill"
                              : check.state == .warning ? "exclamationmark.triangle.fill" : "questionmark.circle")
                            .foregroundStyle(check.state == .good ? Color.sauge : check.state == .warning ? Color.ocre : Color.secondary)
                        VStack(alignment: .leading) {
                            Text(check.title)
                            Text(check.detail).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            SwiftUI.Section("Accès") {
                HStack {
                    Text("Certains dossiers ne sont visibles qu'avec l'accès complet au disque.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Ouvrir les réglages") { model.openFullDiskAccess() }
                }
            }
            SwiftUI.Section("Terminal") {
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Commande plumeau")
                        Text(Engine.linkCommand).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Button("Copier") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(Engine.linkCommand, forType: .string)
                    }
                }
            }
            Text("Plumeau n'est pas un antivirus. La détection reste le rôle de Wazuh.").font(.callout).foregroundStyle(.secondary)
        }
    }
}

// MARK: Historique

struct HistoryView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        if model.history.isEmpty {
            ContentUnavailableView("Aucune opération", systemImage: "clock.arrow.circlepath",
                                   description: Text("Tout ce que Plumeau déplace apparaîtra ici."))
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            List(model.history) { entry in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(entry.title)
                        Text("\(label(entry)), \(entry.date.formatted(date: .abbreviated, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Text(format(entry.size)).monospacedDigit().foregroundStyle(.secondary)
                    if entry.state == .trashed { Button("Remettre en place") { model.restore(entry) } }
                }
                .help(entry.originalPath)
            }
        }
    }

    private func label(_ entry: JournalEntry) -> String {
        entry.message.map { "\(entry.state.label) : \($0)" } ?? entry.state.label
    }
}
