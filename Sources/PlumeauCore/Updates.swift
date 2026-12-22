import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public enum Version {
    /// Compare des versions morceau par morceau. Une préversion (« 2.0b3 ») précède la version finale.
    public static func isNewer(_ candidate: String, than current: String) -> Bool {
        let left = pieces(candidate), right = pieces(current)
        for index in 0..<max(left.count, right.count) {
            let a = index < left.count ? left[index] : nil, b = index < right.count ? right[index] : nil
            switch (a, b) {
            case let (.number(x)?, .number(y)?): if x != y { return x > y }
            case let (.text(x)?, .text(y)?): if x != y { return x > y }
            case (.number?, .text?): return true
            case (.text?, .number?): return false
            case let (.number(x)?, nil): if x != 0 { return true }
            case let (nil, .number(y)?): if y != 0 { return false }
            case (.text?, nil): return false
            case (nil, .text?): return true
            case (nil, nil): return false
            }
        }
        return false
    }

    private enum Piece { case number(UInt64), text(String) }

    private static func pieces(_ version: String) -> [Piece] {
        var result: [Piece] = []
        var current = ""
        var isDigit = false
        func flush() {
            if !current.isEmpty { result.append(isDigit ? .number(UInt64(current) ?? .max) : .text(current.lowercased())) }
            current = ""
        }
        for character in version {
            guard character.isASCII, character.isLetter || character.isNumber else { flush(); continue }
            if character.isNumber != isDigit { flush(); isDigit = character.isNumber }
            current.append(character)
        }
        flush()
        return result
    }
}

public struct AppRelease: Equatable, Sendable {
    public let build: String?
    public let version: String?

    public init(build: String?, version: String?) { self.build = build; self.version = version }

    /// Le numéro de build fait foi quand les deux côtés le donnent.
    public func isNewer(than app: InstalledApp) -> Bool {
        if let build, let current = app.build { return Version.isNewer(build, than: current) }
        if let version, let current = app.version { return Version.isNewer(version, than: current) }
        return false
    }
}

/// Lecture d'un flux Sparkle. Les canaux bêta et les versions trop récentes pour ce macOS sont ignorés.
public enum Appcast {
    public static func latest(in data: Data, system: String) -> AppRelease? {
        let reader = Reader()
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.delegate = reader
        parser.parse()
        return reader.items
            .filter { $0["sparkle:channel"] == nil }
            .filter { item in
                guard let minimum = item["sparkle:minimumSystemVersion"] else { return true }
                return !Version.isNewer(minimum, than: system)
            }
            .map { AppRelease(build: $0["sparkle:version"], version: $0["sparkle:shortVersionString"]) }
            .filter { $0.build != nil || $0.version != nil }
            .reduce(nil) { best, next in
                guard let best else { return next }
                return Version.isNewer(next.build ?? next.version ?? "", than: best.build ?? best.version ?? "") ? next : best
            }
    }

    private final class Reader: NSObject, XMLParserDelegate {
        var items: [[String: String]] = []
        private var item: [String: String]?
        private var text = ""

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?,
                    qualifiedName: String?, attributes: [String: String]) {
            text = ""
            if name == "item" { item = [:] }
            if name == "enclosure" {
                for (key, value) in attributes where key.hasPrefix("sparkle:") && item?[key] == nil { item?[key] = value }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            if name == "item" {
                if let item { items.append(item) }
                item = nil
            } else if name.hasPrefix("sparkle:") {
                let value = text.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty { item?[name] = value }
            }
            text = ""
        }
    }
}
