import AppKit
import Darwin
import PlumeauCore

/// Un numéro de processus peut resservir : l'heure de démarrage distingue l'ancien du nouveau.
public struct ProcessIdentity: Equatable, Sendable {
    public let owner: UInt32
    public let startSeconds: Int
    public let startMicroseconds: Int

    public static func read(_ pid: Int32) -> ProcessIdentity? {
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        var info = kinfo_proc()
        var size = MemoryLayout<kinfo_proc>.stride
        // Un processus terminé que son parent n'a pas encore relevé compte comme disparu.
        guard sysctl(&mib, UInt32(mib.count), &info, &size, nil, 0) == 0, size > 0,
              info.kp_proc.p_pid == pid, Int32(info.kp_proc.p_stat) != SZOMB else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return ProcessIdentity(owner: info.kp_eproc.e_ucred.cr_uid,
                               startSeconds: Int(start.tv_sec), startMicroseconds: Int(start.tv_usec))
    }
}

public enum ProcessStopper {
    public enum Outcome: Equatable, Sendable { case stopped, stillRunning, refused(String) }

    public static func refusal(_ row: ProcessRow) -> String? {
        ProcessGuard.refusal(pid: row.id, owner: row.identity?.owner, path: row.path, user: getuid(), own: getpid())
    }

    /// Quitter laisse l'appli proposer d'enregistrer. Forcer l'arrête aussitôt. Attend cinq secondes au plus.
    public static func stop(_ row: ProcessRow, force: Bool) async -> Outcome {
        if let reason = refusal(row) { return .refused(reason) }
        guard ProcessIdentity.read(row.id) == row.identity else { return .stopped }
        if let app = NSRunningApplication(processIdentifier: row.id) {
            _ = force ? app.forceTerminate() : app.terminate()
        } else if kill(row.id, force ? SIGKILL : SIGTERM) != 0, errno != ESRCH {
            return .refused(String(cString: strerror(errno)))
        }
        for _ in 0..<25 {
            try? await Task.sleep(for: .milliseconds(200))
            if ProcessIdentity.read(row.id) != row.identity { return .stopped }
        }
        return .stillRunning
    }
}
