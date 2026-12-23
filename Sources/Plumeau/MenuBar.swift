import AppKit
import PlumeauCore
import PlumeauSystem
import SwiftUI

/// Mesures que l'utilisateur peut garder sous les yeux dans la barre des menus.
enum MenuItemKind: String, CaseIterable, Identifiable {
    case cpu, memory, disk, network
    var id: String { rawValue }

    var title: String {
        switch self {
        case .cpu: return "Processeur"
        case .memory: return "Mémoire"
        case .disk: return "Disque"
        case .network: return "Réseau"
        }
    }
}

@MainActor
final class MenuBarSettings: ObservableObject {
    private static let key = "menuBarItems"
    @Published private(set) var shown: Set<MenuItemKind>

    init() { shown = Set((UserDefaults.standard.stringArray(forKey: Self.key) ?? []).compactMap(MenuItemKind.init)) }

    func binding(_ kind: MenuItemKind) -> Binding<Bool> {
        Binding(get: { self.shown.contains(kind) }, set: { on in
            if on { self.shown.insert(kind) } else { self.shown.remove(kind) }
            UserDefaults.standard.set(self.shown.map(\.rawValue).sorted(), forKey: Self.key)
        })
    }
}

/// Une image, car la barre des menus ne garde qu'un texte d'une ligne. Les largeurs fixes évitent que la barre bouge.
struct MenuBarLabel: View {
    @ObservedObject var gauges: Gauges
    @ObservedObject var settings: MenuBarSettings

    var body: some View {
        if settings.shown.isEmpty {
            Image(systemName: "wind").accessibilityLabel("Plumeau")
        } else if let image = Self.image(gauges, settings.shown) {
            Image(nsImage: image).accessibilityLabel(Self.spoken(gauges, settings.shown))
        }
    }

    static func image(_ gauges: Gauges, _ shown: Set<MenuItemKind>) -> NSImage? {
        let renderer = ImageRenderer(content: MenuStrip(gauges: gauges, shown: shown))
        renderer.scale = NSScreen.screens.map(\.backingScaleFactor).max() ?? 2
        // Un modèle prend la couleur de la barre, claire ou sombre.
        let image = renderer.nsImage
        image?.isTemplate = true
        return image
    }

    private static func spoken(_ gauges: Gauges, _ shown: Set<MenuItemKind>) -> String {
        "Plumeau. " + MenuItemKind.allCases.filter(shown.contains).map { "\($0.title) \(MenuStrip.value($0, gauges))" }.joined(separator: ", ")
    }
}

struct MenuStrip: View {
    let gauges: Gauges
    let shown: Set<MenuItemKind>

    var body: some View {
        HStack(spacing: 7) {
            ForEach(MenuItemKind.allCases.filter(shown.contains)) { kind in
                switch kind {
                case .cpu: gauge("CPU", kind, 32)
                case .memory: gauge("MÉM", kind, 32)
                case .disk: gauge("LIBRE", kind, 40)
                case .network:
                    VStack(alignment: .trailing, spacing: 0) {
                        Text("↑ " + formatRate(gauges.network.sent))
                        Text("↓ " + formatRate(gauges.network.received))
                    }
                    .font(.system(size: 9, weight: .medium)).frame(width: 56, alignment: .trailing)
                }
            }
        }
        .monospacedDigit().lineLimit(1).foregroundStyle(.black).frame(height: 22)
    }

    private func gauge(_ label: String, _ kind: MenuItemKind, _ width: CGFloat) -> some View {
        VStack(spacing: 0) {
            Text(label).font(.system(size: 7.5, weight: .semibold))
            Text(Self.value(kind, gauges)).font(.system(size: 11, weight: .medium)).minimumScaleFactor(0.8)
        }
        .frame(width: width)
    }

    static func value(_ kind: MenuItemKind, _ gauges: Gauges) -> String {
        func percent(_ value: Double) -> String { "\(Int((value * 100).rounded())) %" }
        switch kind {
        case .cpu: return percent(gauges.cpu)
        case .memory: return percent(gauges.memory.fraction)
        case .disk:
            let gigabytes = Double(gauges.disk.available) / 1e9
            return gigabytes < 999.5 ? "\(Int(gigabytes.rounded())) Go" : "\((gigabytes / 1000).formatted(.number.precision(.fractionLength(1)))) To"
        case .network: return "\(formatRate(gauges.network.received)) reçus, \(formatRate(gauges.network.sent)) envoyés"
        }
    }
}

struct MenuContent: View {
    @ObservedObject var gauges: Gauges
    @ObservedObject var settings: MenuBarSettings

    var body: some View {
        Text("Processeur : \(MenuStrip.value(.cpu, gauges))")
        Text("Mémoire : \(MenuStrip.value(.memory, gauges))")
        Text("Disque : \(format(gauges.disk.available)) libres")
        Text("Réseau : ↓ \(formatRate(gauges.network.received))  ↑ \(formatRate(gauges.network.sent))")
        Divider()
        Menu("Afficher dans la barre des menus") { MenuBarToggles(settings: settings) }
        Divider()
        OpenWindowButton()
        SettingsLink { Text("Réglages…") }
        Button("Quitter Plumeau") { NSApp.terminate(nil) }
    }
}

struct MenuBarToggles: View {
    @ObservedObject var settings: MenuBarSettings
    var body: some View {
        ForEach(MenuItemKind.allCases) { Toggle($0.title, isOn: settings.binding($0)) }
    }
}

struct SettingsView: View {
    @ObservedObject var settings: MenuBarSettings
    var body: some View {
        Form {
            SwiftUI.Section("Afficher dans la barre des menus") { MenuBarToggles(settings: settings) }
            Text("Plumeau doit rester ouvert. Vous pouvez fermer sa fenêtre.").font(.callout).foregroundStyle(.secondary)
        }
        .formStyle(.grouped).frame(width: 420).fixedSize(horizontal: false, vertical: true)
    }
}
