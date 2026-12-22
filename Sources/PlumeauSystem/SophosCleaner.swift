import Foundation
import PlumeauCore

public enum SophosCleaner {
    public static var isPresent: Bool { FileIdentity.read(SophosCache.path)?.kind == .directory }

    public static func measure() throws -> SophosCache.Result { try run(.measure) }

    /// Définitif. À n'appeler qu'après l'accord de l'utilisateur. Noté dans l'historique avant et après.
    public static func empty(measured: Int64, journal: Journal) throws -> SophosCache.Result {
        try SophosCache.empty(measured: measured, journal: journal) { try run(.empty) }
    }

    private static func run(_ action: SophosCache.Action) throws -> SophosCache.Result {
        let output = SystemProbe.run("/usr/bin/osascript", ["-e", SophosCache.appleScript(action)])
        return try SophosCache.parse(status: output.status, text: output.text)
    }
}
