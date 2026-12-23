import AppKit
import PlumeauCore
import PlumeauSystem
import SwiftUI

@main
struct PlumeauApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var menuBar = MenuBarSettings()

    var body: some Scene {
        Window("Plumeau", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 900, minHeight: 580)
                .task { await model.watchForUpdates() }
                #if DEBUG
                .task { await Snapshots.runIfAsked(model) }
                #endif
        }
        .defaultSize(width: 1080, height: 700)

        MenuBarExtra {
            MenuContent(gauges: model.gauges, settings: menuBar)
        } label: { MenuBarLabel(gauges: model.gauges, settings: menuBar) }

        Settings { SettingsView(settings: menuBar) }
    }
}

struct OpenWindowButton: View {
    @Environment(\.openWindow) private var openWindow
    var body: some View {
        Button("Ouvrir Plumeau") {
            openWindow(id: "main")
            NSApp.activate(ignoringOtherApps: true)
        }
    }
}

#if DEBUG
/// Essais seulement : parcourt les écrans et enregistre une image de chacun.
@MainActor
enum Snapshots {
    static func runIfAsked(_ model: AppModel) async {
        let environment = ProcessInfo.processInfo.environment
        guard let folder = environment["PLUMEAU_SNAPSHOTS"], environment["PLUMEAU_HOME"] != nil else { return }
        try? await Task.sleep(for: .seconds(3))
        for section in Section.allCases {
            model.section = section
            switch section {
            case .junk: await model.scanJunk()
            case .large: await model.scanLarge()
            case .duplicates:
                await model.scanDuplicates()
                model.selectCopies()
            case .privacy: await model.scanPrivacy()
            case .apps:
                await model.loadApps()
                if let app = model.apps.first { await model.choose(app) }
            default: break
            }
            try? await Task.sleep(for: .seconds(2.5))
            if section == .network { try? await Task.sleep(for: .seconds(8)) }
            save(section.rawValue, folder)
            // À la taille par défaut, puis plus haut pour voir la liste des applis.
            if section == .overview || section == .network {
                let window = NSApp.windows.first { !$0.title.isEmpty && $0.isVisible }, before = window?.contentView?.frame.size
                window?.setContentSize(NSSize(width: 1080, height: section == .network ? 1100 : 700))
                try? await Task.sleep(for: .seconds(2))
                save(section.rawValue + "-grand", folder)
                if let before { window?.setContentSize(before) }
            }
            if section == .map {
                let label = ReclaimableSpace.label(snapshots: ["com.apple.TimeMachine.essai.local"])
                model.map.rows.append(MapRow(path: nil, name: label.name, size: 639_000_000_000, kind: .reclaimable, note: label.note))
                try? await Task.sleep(for: .seconds(2))
                save("map-time-machine", folder)
            }
            if section == .activity {
                model.sortActivity(by: .name)
                try? await Task.sleep(for: .seconds(2))
                save("activity-nom", folder)
                model.sortActivity(by: .cpu)
                try? await Task.sleep(for: .seconds(2))
                save("activity-processeur", folder)
            }
            // Les encadrés dépendent du Mac : les afficher de force pour voir s'ils cassent l'écran.
            if section == .junk || section == .privacy {
                model.sophosPresent = true
                model.sophosSize = 606_000_000_000
                model.safariHidden = true
                try? await Task.sleep(for: .seconds(2))
                save(section.rawValue + "-encadre", folder)
                model.safariHidden = false
            }
        }
        if let strip = MenuBarLabel.image(model.gauges, Set(MenuItemKind.allCases))?.tiffRepresentation {
            try? NSBitmapImageRep(data: strip)?.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/barre-des-menus.png"))
        }
        // Un cycle complet sur le faux dossier personnel : nettoyer, puis tout remettre en place.
        await model.clean(model.junk, in: .junk)
        print("NETTOYAGE", model.message ?? "")
        await model.clean(model.duplicates.flatMap(\.items), in: .duplicates)
        print("DOUBLONS", model.message ?? "")
        model.selection.formUnion(model.privacy.map(\.path))
        await model.clean(model.privacy, in: .privacy)
        print("TRACES", model.message ?? "")
        model.selection.formUnion(model.large.map(\.path))
        await model.clean(model.large, in: .large)
        print("GROS FICHIERS", model.message ?? "")
        if let plan = model.plan {
            await model.clean([plan.bundle] + plan.leftovers, in: .apps)
            print("DÉSINSTALLATION", model.message ?? "")
        }
        model.message = nil
        await model.open(.history)
        try? await Task.sleep(for: .seconds(2))
        save("history-apres", folder)
        for entry in model.history where entry.state == .trashed {
            model.restore(entry)
            print("RESTAURATION", model.message ?? "")
        }
        model.message = nil
        // Consommation au repos, fenêtre ouverte sur l'aperçu.
        model.section = .overview
        try? await Task.sleep(for: .seconds(5))
        let before = cpuTime()
        try? await Task.sleep(for: .seconds(20))
        print("REPOS \(((cpuTime() - before) / 20 * 100).formatted(.number.precision(.fractionLength(1)))) % d'un cœur")
        NSApp.terminate(nil)
    }

    private static func cpuTime() -> Double {
        var usage = rusage()
        getrusage(RUSAGE_SELF, &usage)
        return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
    }

    /// Le contenu d'une liste peut dépasser, pas les vues qui la portent.
    private static func tallestSubview(_ view: NSView) -> CGFloat {
        if view is NSClipView { return view.frame.height }
        return max(view.frame.height, view.subviews.map(tallestSubview).max() ?? 0)
    }

    private static func save(_ name: String, _ folder: String) {
        guard let view = NSApp.windows.first(where: { $0.title.isEmpty == false && $0.contentView != nil && $0.isVisible })?.contentView,
              let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { print("CAPTURE ABSENTE", name); return }
        view.cacheDisplay(in: view.bounds, to: bitmap)
        let screen = view.window?.screen?.visibleFrame.height ?? 0
        let tallest = tallestSubview(view)
        print("FENÊTRE", name, Int(view.bounds.width), Int(view.bounds.height), "vue la plus haute", Int(tallest), "écran", Int(screen))
        if tallest > view.bounds.height + 60 { print("ERREUR AFFICHAGE", name) }
        try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: "\(folder)/\(name).png"))
    }
}
#endif
