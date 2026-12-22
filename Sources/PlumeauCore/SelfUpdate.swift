import Foundation

/// Nouvelle version de Plumeau, décrite par GitHub.
public struct PlumeauRelease: Equatable, Sendable {
    public let version: String
    public let archive: URL
    public let sha256: String
    public let size: Int64
    public let page: URL
}

public enum SelfUpdate {
    public static let repository = "JBelliriGenty/Plumeau"
    public static let bundleID = "digital.melior.plumeau"
    public static var latestURL: URL { URL(string: "https://api.github.com/repos/\(repository)/releases/latest")! }
    static let maximumSize: Int64 = 100_000_000

    public enum Problem: Error, Equatable, LocalizedError {
        case unreadable, untrusted

        public var errorDescription: String? {
            switch self {
            case .unreadable: return "La réponse de GitHub est illisible."
            case .untrusted: return "La nouvelle version n'a pas d'archive vérifiable. Rien n'a été installé."
            }
        }
    }

    private struct Release: Decodable {
        struct Asset: Decodable { let name: String; let size: Int64; let digest: String?; let browser_download_url: String }
        let tag_name: String
        let draft: Bool
        let prerelease: Bool
        let assets: [Asset]
    }

    /// `nil` si la version en place est à jour. L'archive doit venir de ce dépôt et porter une empreinte.
    public static func newer(in data: Data, than current: String) throws -> PlumeauRelease? {
        guard let release = try? JSONDecoder().decode(Release.self, from: data) else { throw Problem.unreadable }
        guard !release.draft, !release.prerelease, release.tag_name.hasPrefix("v") else { return nil }
        let version = String(release.tag_name.dropFirst())
        guard !version.isEmpty, version.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }) else { throw Problem.unreadable }
        guard Version.isNewer(version, than: current) else { return nil }

        let name = "Plumeau-\(version).zip"
        let expected = "https://github.com/\(repository)/releases/download/v\(version)/\(name)"
        guard let asset = release.assets.first(where: { $0.name == name }),
              asset.browser_download_url.lowercased() == expected.lowercased(), let archive = URL(string: expected),
              asset.size > 0, asset.size <= maximumSize,
              let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71,
              digest.dropFirst(7).allSatisfy({ $0.isASCII && $0.isHexDigit })
        else { throw Problem.untrusted }
        return PlumeauRelease(version: version, archive: archive, sha256: digest.dropFirst(7).lowercased(), size: asset.size,
                              page: URL(string: "https://github.com/\(repository)/releases/tag/v\(version)")!)
    }
}
