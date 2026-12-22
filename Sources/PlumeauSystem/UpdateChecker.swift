import Foundation
import PlumeauCore

public struct UpdateRow: Identifiable, Sendable, Encodable {
    public var id: String { path }
    public let path: String
    public let name: String
    public let current: String
    public let latest: String
    /// Page de l'App Store ; sinon l'appli se met à jour elle-même.
    public let store: URL?
}

/// Cherche les mises à jour, sans rien télécharger ni installer. Appelé seulement à la demande.
public enum UpdateChecker {
    public struct Result: Sendable {
        public let updates: [UpdateRow]
        /// Applis sans source connue, ou dont la source n'a pas répondu.
        public let unknown: Int
    }

    private enum Answer: Sendable { case update(UpdateRow), current, unknown }

    public static func check(_ apps: [InstalledApp]) async -> Result {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 15
        configuration.timeoutIntervalForResource = 30
        configuration.httpAdditionalHeaders = ["User-Agent": "Plumeau"]
        let session = URLSession(configuration: configuration)
        defer { session.finishTasksAndInvalidate() }

        var answers: [Answer] = []
        await withTaskGroup(of: Answer.self) { group in
            var waiting = apps.makeIterator()
            for _ in 0..<6 { if let app = waiting.next() { group.addTask { await answer(app, session) } } }
            while let answer = await group.next() {
                answers.append(answer)
                if let app = waiting.next() { group.addTask { await Self.answer(app, session) } }
            }
        }
        var updates: [UpdateRow] = []
        var unknown = 0
        for answer in answers {
            switch answer {
            case .update(let row): updates.append(row)
            case .unknown: unknown += 1
            case .current: break
            }
        }
        return Result(updates: updates.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }, unknown: unknown)
    }

    private static func answer(_ app: InstalledApp, _ session: URLSession) async -> Answer {
        if app.isFromAppStore { return await storeAnswer(app, session) }
        guard let feed = app.feed, let data = await fetch(feed, session) else { return .unknown }
        let os = ProcessInfo.processInfo.operatingSystemVersion
        guard let release = Appcast.latest(in: data, system: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)") else { return .unknown }
        guard release.isNewer(than: app) else { return .current }
        return .update(UpdateRow(path: app.path, name: app.name, current: app.version ?? app.build ?? "?",
                                 latest: release.version ?? release.build ?? "?", store: nil))
    }

    private struct Lookup: Decodable {
        struct Entry: Decodable { let version: String?; let trackViewUrl: String? }
        let results: [Entry]
    }

    private static func storeAnswer(_ app: InstalledApp, _ session: URLSession) async -> Answer {
        var components = URLComponents(string: "https://itunes.apple.com/lookup")!
        components.queryItems = [
            URLQueryItem(name: "bundleId", value: app.bundleID),
            URLQueryItem(name: "country", value: Locale.current.region?.identifier ?? "FR"),
            URLQueryItem(name: "entity", value: "macSoftware"),
        ]
        guard let url = components.url, let data = await fetch(url, session),
              let entry = try? JSONDecoder().decode(Lookup.self, from: data).results.first,
              let latest = entry.version, let current = app.version else { return .unknown }
        guard Version.isNewer(latest, than: current) else { return .current }
        let page = entry.trackViewUrl.flatMap(URL.init(string:)).flatMap { $0.scheme == "https" && $0.host == "apps.apple.com" ? $0 : nil }
        return .update(UpdateRow(path: app.path, name: app.name, current: current, latest: latest,
                                 store: page ?? URL(string: "https://apps.apple.com")))
    }

    private static func fetch(_ url: URL, _ session: URLSession) async -> Data? {
        guard let (data, response) = try? await session.data(from: url),
              (response as? HTTPURLResponse)?.statusCode == 200, data.count < 10_000_000 else { return nil }
        return data
    }
}
