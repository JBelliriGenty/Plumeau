import AppKit
import CoreLocation
import PlumeauCore
import PlumeauSystem
import SwiftUI

/// Détail de l'écran Réseau, relu tant qu'il est affiché.
@MainActor
final class NetworkMonitor: ObservableObject {
    enum Column { case name, received, sent }
    enum PortColumn { case port, proto, name, access }

    /// `nil` avant le premier relevé, ou si macOS n'a rien répondu.
    @Published private(set) var ports: [OpenPort]?
    @Published private(set) var portColumn = PortColumn.port
    @Published private(set) var portsReversed = false
    @Published var showsAllPorts = false
    @Published private(set) var apps: [AppTraffic] = []
    @Published private(set) var loaded = false
    @Published private(set) var connection = ConnectionInfo()
    @Published private(set) var wifi: WiFiInfo?
    @Published private(set) var routerLatency: Latency?
    @Published private(set) var internetLatency: Latency?
    @Published private(set) var column = Column.received
    @Published private(set) var reversed = false

    func watch() async {
        async let first: Void = watchApps()
        async let second: Void = watchConnection()
        _ = await (first, second)
    }

    private func watchApps() async {
        var last = await Task.detached { NetworkProbe.traffic() }.value
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(loaded ? 4 : 2))
            guard !loaded || NSApp.occlusionState.contains(.visible) else { continue }
            let old = last
            let (sample, rows, open) = await Task.detached {
                let new = NetworkProbe.traffic(), uses = NetworkProbe.ports(), names = NetworkProbe.processNames()
                return (new, NetworkProbe.apps(from: old, to: new, ports: uses ?? [], names: names),
                        uses.map { NetworkProbe.openPorts($0, names: names) })
            }.value
            guard !Task.isCancelled else { return }
            last = sample
            apps = rows
            ports = open
            loaded = true
        }
    }

    private func watchConnection() async {
        while !Task.isCancelled {
            if connection.interface == nil || NSApp.occlusionState.contains(.visible) {
                await refreshConnection()
                let router = connection.router ?? ""
                async let near = Task.detached { NetworkProbe.latency(to: router) }.value
                async let far = Task.detached { NetworkProbe.latency(to: NetworkProbe.internetTarget) }.value
                let answers = await (near, far)
                guard !Task.isCancelled else { return }
                (routerLatency, internetLatency) = answers
            }
            try? await Task.sleep(for: .seconds(8))
        }
    }

    func refreshConnection() async {
        connection = await Task.detached { NetworkProbe.connection() }.value
        wifi = await Task.detached { NetworkProbe.wifi() }.value
    }

    func sort(by new: Column) {
        reversed = column == new && !reversed
        column = new
    }

    func sortPorts(by new: PortColumn) {
        portsReversed = portColumn == new && !portsReversed
        portColumn = new
    }

    /// Le relevé arrive déjà dans l'ordre des numéros, qui départage les égalités.
    var sortedPorts: [OpenPort] {
        let all = Array((ports ?? []).enumerated())
        func ordered(_ before: (OpenPort, OpenPort) -> Bool) -> [OpenPort] {
            all.sorted { before($0.element, $1.element) || (!before($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
        }
        let rows: [OpenPort]
        switch portColumn {
        case .port: rows = all.map(\.element)
        case .proto: rows = ordered { !$0.udp && $1.udp }
        case .name: rows = ordered { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .access: rows = ordered { !$0.localOnly && $1.localOnly }
        }
        return portsReversed ? rows.reversed() : rows
    }

    var sorted: [AppTraffic] {
        let rows: [AppTraffic]
        switch column {
        case .name: rows = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .received: rows = apps.sorted { ($0.rate.received, $0.rate.sent, $1.id) > ($1.rate.received, $1.rate.sent, $0.id) }
        case .sent: rows = apps.sorted { ($0.rate.sent, $0.rate.received, $1.id) > ($1.rate.sent, $1.rate.received, $0.id) }
        }
        return reversed ? rows.reversed() : rows
    }
}

/// macOS réserve le nom du Wi-Fi aux applis qui ont accès à la localisation. Plumeau ne lit jamais la position.
@MainActor
final class WiFiNameAccess: NSObject, ObservableObject, CLLocationManagerDelegate {
    @Published private(set) var status: CLAuthorizationStatus
    private let manager = CLLocationManager()

    override init() {
        status = manager.authorizationStatus
        super.init()
        manager.delegate = self
    }

    func ask() {
        if status == .notDetermined {
            manager.requestWhenInUseAuthorization()
        } else if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices") {
            NSWorkspace.shared.open(url)
        }
    }

    nonisolated func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        let new = manager.authorizationStatus
        Task { @MainActor in self.status = new }
    }
}

struct NetworkView: View {
    @ObservedObject var gauges: Gauges
    @StateObject private var monitor = NetworkMonitor()
    @StateObject private var access = WiFiNameAccess()

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                HStack(spacing: 14) {
                    rateCard("Réception", "arrow.down", gauges.network.received, gauges.networkHistory.map(\.received), .sauge)
                    rateCard("Envoi", "arrow.up", gauges.network.sent, gauges.networkHistory.map(\.sent), .plume)
                }
                HStack(alignment: .top, spacing: 14) {
                    connection
                    if let wifi = monitor.wifi { wireless(wifi) }
                }
                openPorts
                apps
            }
            .padding(24)
        }
        .task { await monitor.watch() }
        .onChange(of: access.status) { Task { await monitor.refreshConnection() } }
    }

    // MARK: Débits

    private func rateCard(_ title: String, _ icon: String, _ value: Double, _ history: [Double], _ color: Color) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(title, systemImage: icon).font(.headline)
            Text(formatRate(value)).font(.system(size: 28, weight: .semibold, design: .rounded)).monospacedDigit()
            Sparkline(values: history, color: color).frame(height: 44)
            Text("5 dernières minutes, maximum \(formatRate(history.max() ?? 0))").font(.caption).foregroundStyle(.secondary)
        }
        .card()
    }

    // MARK: Connexion

    private var connection: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Connexion").font(.headline)
            line("Réseau", monitor.connection.name + (monitor.connection.interface.map { " (\($0))" } ?? ""))
            line("Adresse de ce Mac", monitor.connection.address)
            line("Routeur", monitor.connection.router)
            line("Serveurs DNS", monitor.connection.dns.isEmpty ? nil : monitor.connection.dns.prefix(3).joined(separator: "\n"))
            line("Latence du routeur", text(monitor.routerLatency), color(monitor.routerLatency, good: 10, fair: 40))
            line("Latence d'Internet", text(monitor.internetLatency), color(monitor.internetLatency, good: 50, fair: 120))
                .help("Mesurée par un ping vers \(NetworkProbe.internetTarget), un serveur public de Cloudflare, tant que cet écran est ouvert.")
            if let latency = monitor.routerLatency, latency.milliseconds == nil {
                Text("Si macOS a demandé l'accès au réseau local, acceptez-le : Réglages Système, Confidentialité et sécurité, Réseau local. Certains routeurs ne répondent jamais à cette mesure.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .card()
    }

    private func wireless(_ wifi: WiFiInfo) -> some View {
        let signal = WiFiDescription.signal(wifi.signal), security = WiFiDescription.security(wifi.security)
        return VStack(alignment: .leading, spacing: 8) {
            Text("Wi-Fi").font(.headline)
            if let name = wifi.name {
                line("Nom (SSID)", name)
            } else {
                HStack {
                    Text("Nom (SSID)").foregroundStyle(.secondary)
                    Spacer()
                    Button(access.status == .notDetermined ? "Afficher" : "Autoriser…") { access.ask() }.controlSize(.small)
                }
                .help("macOS ne donne le nom du Wi-Fi qu'aux applis qui ont accès à la localisation. Plumeau ne lit pas votre position.")
            }
            line("Signal", "\(signal.text) (\(wifi.signal) dBm)", color(signal.level))
            line("Sécurité", security.text, color(security.level))
            line("Canal", wifi.channel)
            line("Génération", wifi.generation)
            line("Vitesse du lien", wifi.linkSpeed > 0 ? "\(Int(wifi.linkSpeed)) Mbit/s" : nil)
        }
        .card()
    }

    private func line(_ title: String, _ value: String?, _ dot: Color? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            if let dot { Circle().fill(dot).frame(width: 8, height: 8).accessibilityHidden(true) }
            Text(value ?? "Inconnu").multilineTextAlignment(.trailing).textSelection(.enabled).monospacedDigit()
        }
    }

    private func text(_ latency: Latency?) -> String {
        guard let latency else { return "Pas encore mesurée" }
        guard let time = latency.milliseconds else { return "Pas de réponse" }
        let average = "\(time.formatted(.number.precision(.fractionLength(time < 10 ? 1 : 0)))) ms"
        return latency.loss > 0 ? average + ", \(Int((latency.loss * 100).rounded())) % perdus" : average
    }

    private func color(_ latency: Latency?, good: Double, fair: Double) -> Color? {
        guard let time = latency?.milliseconds else { return nil }
        return time <= good ? .sauge : time <= fair ? .ocre : .plume
    }

    private func color(_ level: WiFiDescription.Level) -> Color? {
        switch level {
        case .good: return .sauge
        case .fair: return .ocre
        case .poor: return .plume
        case .unknown: return nil
        }
    }

    // MARK: Ports

    private var openPorts: some View {
        let rows = monitor.sortedPorts
        return VStack(alignment: .leading, spacing: 8) {
            Text("Ports ouverts (TCP et UDP)").font(.title3.weight(.semibold))
            HStack {
                portHeading("Port", .port).frame(width: 60, alignment: .leading)
                portHeading("Protocole", .proto).frame(width: 80, alignment: .leading)
                portHeading("Appli", .name)
                Spacer()
                portHeading("Accessible depuis", .access).frame(width: 150, alignment: .trailing)
            }
            .font(.caption).foregroundStyle(.secondary)
            Divider()
            if !monitor.loaded {
                ProgressView("Lecture des ports…").frame(maxWidth: .infinity).padding(20)
            } else if monitor.ports == nil {
                Text("macOS n'a pas donné la liste des ports.").foregroundStyle(.secondary)
            } else if rows.isEmpty {
                Text("Aucun port ouvert.").foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 6) {
                ForEach(monitor.showsAllPorts ? rows : Array(rows.prefix(8))) { port in
                    portRow(port)
                    Divider()
                }
            }
            if rows.count > 8 {
                Button(monitor.showsAllPorts ? "Réduire la liste" : "Afficher les \(rows.count) ports") { monitor.showsAllPorts.toggle() }
            }
            Text("Un port ouvert au réseau peut recevoir des connexions d'autres appareils, sauf si le pare-feu les bloque.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func portHeading(_ title: String, _ column: NetworkMonitor.PortColumn) -> some View {
        ColumnHeading(title: title, active: monitor.portColumn == column, up: !monitor.portsReversed) { monitor.sortPorts(by: column) }
    }

    private func portRow(_ port: OpenPort) -> some View {
        HStack {
            Text(String(port.port)).frame(width: 60, alignment: .leading).textSelection(.enabled)
            Text(port.proto).frame(width: 80, alignment: .leading)
            ProcessIcon(pid: port.pid)
            Text(port.name).lineLimit(1)
            if let service = PortUse.usualService(port.port, udp: port.udp) { Text(service).font(.caption).foregroundStyle(.secondary) }
            Spacer()
            Circle().fill(port.localOnly ? Color.sauge : Color.ocre).frame(width: 8, height: 8).accessibilityHidden(true)
            Text(port.localOnly ? "Ce Mac seulement" : "Le réseau")
        }
        .monospacedDigit()
        .help("Processus \(port.pid)")
    }

    // MARK: Applis

    private var apps: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Applis qui utilisent le réseau").font(.title3.weight(.semibold))
            HStack {
                heading("Processus", .name)
                Spacer()
                heading("Réception", .received).frame(width: 90, alignment: .trailing)
                heading("Envoi", .sent).frame(width: 90, alignment: .trailing)
            }
            .font(.caption).foregroundStyle(.secondary)
            Divider()
            if !monitor.loaded {
                ProgressView("Lecture des connexions…").frame(maxWidth: .infinity).padding(20)
            } else if monitor.apps.isEmpty {
                Text("Aucune appli n'utilise le réseau en ce moment.").foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 8) {
                ForEach(monitor.sorted) { app in
                    row(app)
                    Divider()
                }
            }
            Text("« Écoute » : l'appli attend des connexions sur ce port.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func heading(_ title: String, _ column: NetworkMonitor.Column) -> some View {
        ColumnHeading(title: title, active: monitor.column == column, up: (column == .name) != monitor.reversed) { monitor.sort(by: column) }
    }

    private func row(_ app: AppTraffic) -> some View {
        HStack {
            ProcessIcon(pid: app.id)
            VStack(alignment: .leading, spacing: 2) {
                Text(app.name).lineLimit(1)
                if let ports = app.ports { Text(ports.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2) }
            }
            Spacer()
            Text(formatRate(app.rate.received)).frame(width: 90, alignment: .trailing)
            Text(formatRate(app.rate.sent)).frame(width: 90, alignment: .trailing)
        }
        .monospacedDigit()
        .help("Processus \(app.id)")
    }
}

struct Sparkline: View {
    let values: [Double], color: Color

    var body: some View {
        GeometryReader { proxy in
            // Au moins 10 ko/s d'échelle : un réseau au repos ne doit pas paraître agité.
            let top = max(10_000, values.max() ?? 0)
            let step = proxy.size.width / CGFloat(Gauges.historyLength - 1)
            let points = values.enumerated().map { index, value in
                CGPoint(x: proxy.size.width - CGFloat(values.count - 1 - index) * step, y: proxy.size.height * (1 - value / top))
            }
            if let first = points.first, let last = points.last {
                Path { path in
                    path.move(to: CGPoint(x: first.x, y: proxy.size.height))
                    points.forEach { path.addLine(to: $0) }
                    path.addLine(to: CGPoint(x: last.x, y: proxy.size.height))
                }
                .fill(color.opacity(0.18))
                Path { $0.addLines(points) }.stroke(color, style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
        }
        .accessibilityHidden(true)
    }
}

extension View {
    func card() -> some View {
        padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 14))
    }
}
