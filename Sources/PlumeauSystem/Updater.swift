import AppKit
import CryptoKit
import Foundation
import PlumeauCore

/// Met Plumeau à jour depuis ses versions publiées sur GitHub.
public enum Updater {
    public struct Failure: Error, LocalizedError {
        let text: String
        public var errorDescription: String? { text }
    }

    /// Dossier Plumeau.app qui contient ce programme, que ce soit l'interface ou la commande.
    public static var bundleURL: URL? {
        guard var url = Bundle.main.executableURL?.resolvingSymlinksInPath() else { return nil }
        for _ in 0..<3 { url.deleteLastPathComponent() }
        return url.pathExtension == "app" ? url : nil
    }

    public static var currentVersion: String? { bundleURL.flatMap(info)?["CFBundleShortVersionString"] as? String }

    private static func info(_ app: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: app.appendingPathComponent("Contents/Info.plist")) else { return nil }
        return try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    public static func check() async throws -> PlumeauRelease? {
        guard let current = currentVersion else { return nil }
        var request = URLRequest(url: SelfUpdate.latestURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Plumeau", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return try SelfUpdate.newer(in: data, than: current)
        case 404: return nil // Aucune version publiée.
        default: throw Failure(text: "GitHub n'a pas répondu. Réessayez plus tard.")
        }
    }

    /// Télécharge, contrôle, puis remplace l'appli. Au moindre écart, la version en place n'est pas touchée.
    public static func install(_ release: PlumeauRelease) async throws {
        guard let target = bundleURL, info(target)?["CFBundleIdentifier"] as? String == SelfUpdate.bundleID else {
            throw Failure(text: "Plumeau ne tourne pas depuis une appli installée.")
        }
        guard !target.path.contains("/AppTranslocation/") else {
            throw Failure(text: "Déplacez d'abord Plumeau dans un dossier Applications avec le Finder.")
        }
        let files = FileManager.default
        guard files.isWritableFile(atPath: target.deletingLastPathComponent().path) else {
            throw Failure(text: "Le dossier de Plumeau n'est pas modifiable. Téléchargez la nouvelle version depuis GitHub.")
        }

        let (archive, response) = try await URLSession.shared.download(from: release.archive)
        defer { try? files.removeItem(at: archive) }
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw Failure(text: "Le téléchargement a échoué.") }
        let data = try Data(contentsOf: archive, options: .mappedIfSafe)
        let digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        guard Int64(data.count) == release.size, digest == release.sha256 else {
            throw Failure(text: "Le fichier reçu ne correspond pas à celui publié. Rien n'a été installé.")
        }

        let folder = try files.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
        defer { try? files.removeItem(at: folder) }
        guard SystemProbe.run("/usr/bin/ditto", ["-x", "-k", archive.path, folder.path]).status == 0 else {
            throw Failure(text: "L'archive est illisible. Rien n'a été installé.")
        }
        let fresh = folder.appendingPathComponent("Plumeau.app")
        guard FileIdentity.read(fresh.path)?.kind == .directory, let details = info(fresh),
              details["CFBundleIdentifier"] as? String == SelfUpdate.bundleID,
              details["CFBundleShortVersionString"] as? String == release.version,
              SystemProbe.run("/usr/bin/codesign", ["--verify", "--deep", "--strict", fresh.path]).status == 0
        else { throw Failure(text: "La nouvelle version est incomplète ou modifiée. Rien n'a été installé.") }

        _ = try files.replaceItemAt(target, withItemAt: fresh)
    }

    /// Attend la fin de ce processus, puis rouvre l'appli.
    @MainActor
    public static func relaunch() {
        guard let target = bundleURL else { return }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while /bin/kill -0 \"$1\" 2>/dev/null; do /bin/sleep 0.2; done; /usr/bin/open \"$2\"", "sh",
                             String(ProcessInfo.processInfo.processIdentifier), target.path]
        guard (try? process.run()) != nil else { return }
        NSApp.terminate(nil)
    }
}
