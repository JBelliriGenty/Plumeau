import XCTest
@testable import PlumeauCore

struct FolderTrash: Trashing {
    let folder: String
    func trash(_ path: String) throws -> String {
        let target = folder + "/" + UUID().uuidString + "-" + (path as NSString).lastPathComponent
        try FileManager.default.moveItem(atPath: path, toPath: target)
        return target
    }
}

final class CoreTests: XCTestCase {
    var base = "", home = "", apps = "", system = ""
    var pathGuard: PathGuard { PathGuard(home: home, applicationRoots: [apps]) }

    override func setUpWithError() throws {
        base = realPath(FileManager.default.temporaryDirectory.path)! + "/plumeau-" + UUID().uuidString
        home = base + "/home"; apps = base + "/Applications"; system = base + "/Library"
        for folder in [home + "/Library/Caches", home + "/Library/Logs", home + "/Documents", home + "/.Trash", apps, system] {
            try FileManager.default.createDirectory(atPath: folder, withIntermediateDirectories: true)
        }
    }

    override func tearDownWithError() throws { try FileManager.default.removeItem(atPath: base) }

    @discardableResult
    func file(_ path: String, bytes: Int = 5000, age: TimeInterval = 0) throws -> String {
        try FileManager.default.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true)
        try Data(repeating: 1, count: bytes).write(to: URL(fileURLWithPath: path))
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: path)
        return path
    }

    func folder(_ path: String, age: TimeInterval = 0) throws {
        try file(path + "/data")
        try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: -age)], ofItemAtPath: path)
    }

    func app(_ name: String, _ id: String) throws {
        let contents = apps + "/\(name).app/Contents"
        try FileManager.default.createDirectory(atPath: contents, withIntermediateDirectories: true)
        try PropertyListSerialization.data(fromPropertyList: ["CFBundleIdentifier": id], format: .xml, options: 0)
            .write(to: URL(fileURLWithPath: contents + "/Info.plist"))
    }

    func assertRefused(_ path: String, _ purpose: Purpose, _ error: GuardError? = nil, line: UInt = #line) {
        XCTAssertThrowsError(try pathGuard.check(path, purpose: purpose), path, line: line) {
            if let error { XCTAssertEqual($0 as? GuardError, error, path, line: line) }
        }
    }

    func cleaner(_ running: RunningApps = RunningApps()) throws -> (Cleaner, Journal) {
        let journal = Journal(url: URL(fileURLWithPath: base + "/journal.jsonl"))
        return (Cleaner(pathGuard: pathGuard, journal: journal, trasher: FolderTrash(folder: home + "/.Trash"),
                        running: { running }), journal)
    }

    // MARK: Garde

    func testRefusesRootsAndMalformedPaths() throws {
        for path in ["", "/", "relatif", home, home + "/Library", home + "/Library/Caches",
                     home + "/Library/Caches/", home + "/Library/Caches/..", home + "/Library/Caches/../Mail",
                     home + "/Library/Caches//x", "/etc/passwd", "/System/Library"] {
            for purpose in [Purpose.cache, .log, .developer, .appBundle, .leftover, .userFile] {
                assertRefused(path, purpose)
            }
        }
    }

    func testRefusesProtectedAndAppleItems() throws {
        try file(home + "/.ssh/id_ed25519"); try file(home + "/Library/Keychains/login.db")
        try folder(home + "/Library/Caches/com.apple.Safari")
        try folder(home + "/Library/Application Support/AddressBook")
        assertRefused(home + "/.ssh/id_ed25519", .userFile)
        assertRefused(home + "/Library/Keychains/login.db", .userFile)
        assertRefused(home + "/Library/Caches/com.apple.Safari", .cache, .protectedPath)
        assertRefused(home + "/Library/Application Support/AddressBook", .leftover, .protectedPath)
        assertRefused(home + "/Library/Application Support/addressbook", .leftover, .protectedPath)
    }

    func testRefusesSymlinks() throws {
        try file(home + "/Documents/vrai/precieux")
        try FileManager.default.createSymbolicLink(atPath: home + "/Library/Caches/lien", withDestinationPath: home + "/Documents/vrai")
        assertRefused(home + "/Library/Caches/lien", .cache, .symbolicLink)
        try FileManager.default.createSymbolicLink(atPath: home + "/Library/Logs/lien", withDestinationPath: home + "/Documents/vrai")
        assertRefused(home + "/Library/Logs/lien/precieux", .log, .symbolicLink)
        // Le dossier Caches lui-même remplacé par un lien.
        try FileManager.default.removeItem(atPath: home + "/Library/Caches")
        try FileManager.default.createSymbolicLink(atPath: home + "/Library/Caches", withDestinationPath: home + "/Documents")
        assertRefused(home + "/Library/Caches/vrai", .cache, .symbolicLink)
    }

    func testUserFilesInsidePackagesAreRefused() throws {
        assertRefused(try file(home + "/Pictures/Photos.photoslibrary/originals/a.heic"), .userFile, .protectedPath)
        XCTAssertNoThrow(try pathGuard.check(try file(home + "/Documents/film.mov"), purpose: .userFile))
    }

    // MARK: Analyse

    func testJunkPreselection() throws {
        try folder(home + "/Library/Caches/com.vieux.app", age: 5 * 86_400)
        try folder(home + "/Library/Caches/com.recent.app")
        try folder(home + "/Library/Caches/com.ouvert.app", age: 5 * 86_400)
        try file(home + "/Library/Logs/vieux.log", age: 30 * 86_400)
        try file(home + "/Library/Logs/recent.log")
        try folder(home + "/Library/Developer/Xcode/DerivedData/Projet", age: 90 * 86_400)
        let items = JunkScanner(pathGuard: pathGuard, running: RunningApps(bundleIDs: ["com.ouvert.app"])).scan()
        XCTAssertEqual(Set(items.filter(\.preselected).map(\.name)), ["com.vieux.app", "vieux.log"])
        XCTAssertFalse(items.contains { $0.name == "recent.log" })
        XCTAssertTrue(items.contains { $0.name == "Projet" })
    }

    func testLargeFilesNeverPreselectedAndSkipLibrary() throws {
        try file(home + "/Documents/gros.bin", bytes: 200_000)
        try file(home + "/Documents/petit.bin", bytes: 10)
        try file(home + "/Library/Application Support/x/gros.bin", bytes: 200_000)
        try file(home + "/Pictures/P.photoslibrary/gros.bin", bytes: 200_000)
        try file(home + "/Documents/nuage.bin", bytes: 200_000)
        let items = LargeFileScanner(pathGuard: pathGuard, minimumSize: 100_000, isCloudItem: { $0.hasSuffix("nuage.bin") }).scan()
        XCTAssertEqual(items.map(\.name), ["gros.bin"])
        XCTAssertFalse(items[0].preselected)
    }

    func testUninstallPlanKeepsOtherAppsData() throws {
        try app("Foo", "com.acme.foo"); try app("Foo Pro", "com.acme.foo.pro"); try app("Mail", "com.apple.mail")
        for name in ["com.acme.foo", "com.acme.foo.helper", "com.acme.foo.pro", "com.acme.foobar", "Foo", "Acme"] {
            try folder(home + "/Library/Application Support/" + name)
        }
        try folder(home + "/Library/Group Containers/TEAM.com.acme.foo")
        try file(home + "/Library/Preferences/com.acme.foo.plist")
        try file(system + "/LaunchDaemons/com.acme.foo.plist")
        let scanner = AppScanner(pathGuard: pathGuard, systemLibrary: system)
        let installed = scanner.installedApps()
        XCTAssertEqual(installed.map(\.name), ["Foo", "Foo Pro"])
        let plan = scanner.plan(for: installed[0], installed: installed)
        XCTAssertEqual(Set(plan.leftovers.filter(\.preselected).map(\.name)),
                       ["Application Support/com.acme.foo", "Preferences/com.acme.foo.plist"])
        XCTAssertEqual(Set(plan.leftovers.filter { !$0.preselected }.map(\.name)),
                       ["Application Support/com.acme.foo.helper", "Application Support/Foo", "Group Containers/TEAM.com.acme.foo"])
        XCTAssertEqual(plan.systemLeftovers, [system + "/LaunchDaemons/com.acme.foo.plist"])
    }

    func testSecondCopyKeepsSharedData() throws {
        try app("Foo", "com.acme.foo"); try app("Foo 2", "com.acme.foo")
        try folder(home + "/Library/Application Support/com.acme.foo")
        let scanner = AppScanner(pathGuard: pathGuard, systemLibrary: system)
        let installed = scanner.installedApps()
        XCTAssertTrue(scanner.plan(for: installed[0], installed: installed).leftovers.isEmpty)
    }

    func testDangerousBundleIDsAreIgnored() throws {
        try app("Mauvais", "com"); try app("Pire", "com..x"); try app("Slash", "com.a/../b")
        XCTAssertTrue(AppScanner(pathGuard: pathGuard).installedApps().isEmpty)
    }

    // MARK: Suppression et restauration

    func testCleanThenRestore() throws {
        let path = home + "/Library/Caches/com.vieux.app"
        try folder(path, age: 5 * 86_400)
        let (cleaner, journal) = try cleaner()
        let report = cleaner.clean(JunkScanner(pathGuard: pathGuard, running: RunningApps()).scan())
        XCTAssertEqual(report.trashed.count, 1); XCTAssertTrue(report.failures.isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: path))
        try cleaner.restore(journal.entries()[0])
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/data"))
        XCTAssertEqual(journal.entries().map(\.state), [.restored])
        XCTAssertThrowsError(try cleaner.restore(journal.entries()[0]))
    }

    func testRestoreNeverOverwrites() throws {
        let path = home + "/Library/Caches/com.vieux.app"
        try folder(path, age: 5 * 86_400)
        let (cleaner, journal) = try cleaner()
        _ = cleaner.clean(JunkScanner(pathGuard: pathGuard, running: RunningApps()).scan())
        try file(path + "/nouveau")
        XCTAssertThrowsError(try cleaner.restore(journal.entries()[0])) { XCTAssertEqual($0 as? RestoreError, .originalExists) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: path + "/nouveau"))
    }

    func testRefusesReplacedOrRunningItems() throws {
        let path = try file(home + "/Documents/film.mov", bytes: 200_000)
        let items = LargeFileScanner(pathGuard: pathGuard, minimumSize: 1000).scan()
        try file(path, bytes: 300_000)
        XCTAssertEqual(try cleaner().0.clean(items).trashed.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))

        try folder(home + "/Library/Caches/com.jeu.app", age: 5 * 86_400)
        let junk = JunkScanner(pathGuard: pathGuard, running: RunningApps()).scan()
        let report = try cleaner(RunningApps(bundleIDs: ["com.jeu.app"])).0.clean(junk)
        XCTAssertEqual(report.trashed.count, 0); XCTAssertEqual(report.failures.count, 1)
    }

    func testNoJournalNoDeletion() throws {
        let path = home + "/Library/Caches/com.vieux.app"
        try folder(path, age: 5 * 86_400)
        let (cleaner, _) = try cleaner()
        // Un dossier à la place du journal : impossible d'y écrire.
        try FileManager.default.createDirectory(atPath: base + "/journal.jsonl", withIntermediateDirectories: true)
        XCTAssertEqual(cleaner.clean(JunkScanner(pathGuard: pathGuard, running: RunningApps()).scan()).trashed.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
    }

    func testWalkerDoesNotFollowLinks() throws {
        try file(home + "/gros", bytes: 1_000_000)
        try folder(home + "/d")
        try FileManager.default.createSymbolicLink(atPath: home + "/d/lien", withDestinationPath: home + "/gros")
        XCTAssertLessThan(DiskWalker().allocatedSize(of: home + "/d"), 100_000)
    }

    // MARK: Doublons

    func duplicates() -> [DuplicateGroup] { DuplicateScanner(pathGuard: pathGuard, minimumSize: 1000).scan() }

    func testDuplicatesCompareFullContent() throws {
        try file(home + "/Documents/a.bin", bytes: 300_000)
        try file(home + "/Movies/b.bin", bytes: 300_000)
        // Même taille et même début, mais un octet différent à la fin.
        var other = Data(repeating: 1, count: 300_000); other[299_999] = 2
        try other.write(to: URL(fileURLWithPath: home + "/Movies/c.bin"))
        // Lien physique : le même fichier, pas une copie.
        try FileManager.default.linkItem(atPath: home + "/Documents/a.bin", toPath: home + "/Documents/lien.bin")
        let groups = duplicates()
        XCTAssertEqual(groups.count, 1)
        XCTAssertEqual(groups[0].items.count, 2)
        XCTAssertTrue(groups[0].items.contains { $0.name == "b.bin" })
        XCTAssertFalse(groups[0].items.contains { $0.preselected })
    }

    func testDuplicatesSkipProjects() throws {
        try file(home + "/Code/projet/.git/HEAD"); try file(home + "/Code/projet/a.bin", bytes: 9000)
        try file(home + "/Code/autre/node_modules/x/a.bin", bytes: 9000)
        XCTAssertTrue(duplicates().isEmpty)
    }

    func testNeverRemovesLastCopy() throws {
        let a = try file(home + "/Documents/a.bin", bytes: 9000), b = try file(home + "/Movies/b.bin", bytes: 9000)
        let groups = duplicates()
        XCTAssertEqual(try cleaner().0.cleanDuplicates(groups, selected: [a, b]).trashed.count, 0)
        // La copie conservée a changé depuis l'analyse.
        try Data(repeating: 7, count: 9000).write(to: URL(fileURLWithPath: a))
        XCTAssertEqual(try cleaner().0.cleanDuplicates(groups, selected: [b]).trashed.count, 0)
        XCTAssertEqual(try cleaner().0.cleanDuplicates(duplicates(), selected: [b]).trashed.count, 0)
        try file(a, bytes: 9000)
        XCTAssertEqual(try cleaner().0.cleanDuplicates(duplicates(), selected: [b]).trashed.count, 1)
        XCTAssertTrue(FileManager.default.fileExists(atPath: a))
    }

    // MARK: Traces de navigation

    func testPrivacyOnlyListsKnownTraces() throws {
        let chrome = home + "/Library/Application Support/Google/Chrome", firefox = home + "/Library/Application Support/Firefox/Profiles/x.default"
        for name in ["History", "Bookmarks", "Login Data", "Network/Cookies"] { try file(chrome + "/Default/" + name) }
        try file(chrome + "/Local State"); try file(chrome + "/Autre/History")
        for name in ["places.sqlite", "logins.json", "cookies.sqlite"] { try file(firefox + "/" + name) }
        let scanner = PrivacyScanner(pathGuard: pathGuard, running: RunningApps())
        XCTAssertEqual(Set(scanner.scan().map { ($0.path as NSString).lastPathComponent }), ["History", "Cookies", "cookies.sqlite"])
        XCTAssertFalse(scanner.scan().contains { $0.preselected })
        for name in ["Bookmarks", "Login Data"] { assertRefused(chrome + "/Default/" + name, .privacy, .protectedPath) }
        assertRefused(firefox + "/places.sqlite", .privacy, .protectedPath)
    }

    func testPrivacyRefusedWhileBrowserRuns() throws {
        try file(home + "/Library/Application Support/Google/Chrome/Default/History")
        let items = PrivacyScanner(pathGuard: pathGuard, running: RunningApps()).scan()
        XCTAssertEqual(try cleaner(RunningApps(bundleIDs: ["com.google.Chrome"])).0.clean(items).trashed.count, 0)
    }

    // MARK: Mises à jour

    func testVersionComparison() {
        XCTAssertTrue(Version.isNewer("1.10", than: "1.9"))
        XCTAssertTrue(Version.isNewer("2.0.1", than: "2.0"))
        XCTAssertFalse(Version.isNewer("2.0", than: "2.0.0"))
        XCTAssertFalse(Version.isNewer("1.9", than: "1.10"))
        XCTAssertTrue(Version.isNewer("2.0", than: "2.0b3"))
        XCTAssertFalse(Version.isNewer("2.0b3", than: "2.0"))
    }

    func testAppcastIgnoresBetasAndUnsupportedSystems() {
        let xml = """
        <?xml version="1.0"?><rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle"><channel>
        <item><sparkle:version>120</sparkle:version><sparkle:shortVersionString>1.2</sparkle:shortVersionString><enclosure url="x"/></item>
        <item><enclosure url="x" sparkle:version="110" sparkle:shortVersionString="1.1"/></item>
        <item><sparkle:channel>beta</sparkle:channel><sparkle:version>200</sparkle:version></item>
        <item><sparkle:version>300</sparkle:version><sparkle:minimumSystemVersion>99.0</sparkle:minimumSystemVersion></item>
        </channel></rss>
        """
        let release = Appcast.latest(in: Data(xml.utf8), system: "15.0")
        XCTAssertEqual(release, AppRelease(build: "120", version: "1.2"))
        XCTAssertNil(Appcast.latest(in: Data("<html>".utf8), system: "15.0"))
    }

    // MARK: Commande

    func testCommandNeverAppliesByDefault() throws {
        let options = try CommandOptions.parse(["nettoyer"], currentDirectory: "/tmp")
        XCTAssertFalse(options.apply); XCTAssertFalse(options.all)
        XCTAssertEqual(try CommandOptions.parse([], currentDirectory: "/").command, .aide)
        XCTAssertEqual(try CommandOptions.parse(["nettoyer", "--appliquer", "--help"], currentDirectory: "/").command, .aide)
    }

    func testCommandRejectsAmbiguousInput() {
        for raw in [["effacer"], ["nettoyer", "--aplliquer"], ["nettoyer", "x"], ["gros", "--tout"], ["traces", "--tout"],
                    ["gros", "--min", "0"], ["gros", "--min"], ["etat", "--appliquer"], ["desinstaller"],
                    ["nettoyer", "--tout", "--seulement", "/a"], ["gros", "--seulement", "--appliquer"]] {
            XCTAssertThrowsError(try CommandOptions.parse(raw, currentDirectory: "/"), raw.joined(separator: " "))
        }
    }

    func testCommandSelection() throws {
        try file(home + "/Documents/a.mov", bytes: 9000); try file(home + "/Documents/b.mov", bytes: 9000)
        let items = LargeFileScanner(pathGuard: pathGuard, minimumSize: 1000).scan()
        XCTAssertTrue(try CommandOptions.parse(["gros", "--appliquer"], currentDirectory: "/").choose(from: items).isEmpty)
        let one = try CommandOptions.parse(["gros", "--seulement", "a.mov"], currentDirectory: home + "/Documents")
        XCTAssertEqual(try one.choose(from: items).map(\.name), ["a.mov"])
        let bad = try CommandOptions.parse(["gros", "--seulement", "a.mov", "--seulement", "non"], currentDirectory: home + "/Documents")
        XCTAssertThrowsError(try bad.choose(from: items))
    }

    func testUnrecognizedCachesAreNeverPreselected() throws {
        for name in ["GeoServices", "PassKit", "geoservices", "Inconnu", "com.vieux.app", "Homebrew"] {
            try folder(home + "/Library/Caches/" + name, age: 30 * 86_400)
        }
        let items = JunkScanner(pathGuard: pathGuard, running: RunningApps()).scan()
        XCTAssertEqual(Set(items.map(\.name)), ["Inconnu", "com.vieux.app", "Homebrew"])
        XCTAssertEqual(Set(items.filter(\.preselected).map(\.name)), ["com.vieux.app", "Homebrew"])
    }

    func testJournalIsCreatedOnFirstUse() throws {
        let (cleaner, journal) = try cleaner()
        XCTAssertTrue(journal.entries().isEmpty)
        XCTAssertFalse(FileManager.default.fileExists(atPath: base + "/journal.jsonl"))
        try file(home + "/Library/Application Support/Google/Chrome/Default/History")
        _ = cleaner.clean(PrivacyScanner(pathGuard: pathGuard, running: RunningApps()).scan())
        XCTAssertEqual(journal.entries().map(\.title), ["Chrome : Historique"])
    }

    // MARK: Safari

    var safari: String { home + "/Library/Safari" }

    func testSafariListsTracesOnly() throws {
        let id = "6F9619FF-8B86-D011-B42D-00C04FC964FF"
        for name in ["History.db", "Bookmarks.plist", "Downloads.plist", "Profiles/\(id)/History.db", "Profiles/\(id)/Bookmarks.plist", "Profiles/autre/History.db"] {
            try file(safari + "/" + name)
        }
        let data = home + "/Library/Containers/com.apple.Safari/Data/Library"
        try file(data + "/Cookies/Cookies.binarycookies"); try file(data + "/Preferences/com.apple.Safari.plist")
        let items = PrivacyScanner(pathGuard: pathGuard, running: RunningApps()).scan()
        XCTAssertEqual(items.map(\.name), ["Safari : Historique", "Safari : Liste des téléchargements",
                                           "Safari, profil 6F9619FF : Historique", "Safari : Cookies"])
        XCTAssertFalse(items.contains { $0.preselected })
        for path in [safari, safari + "/Bookmarks.plist", safari + "/Bookmarks.plist-wal", safari + "/history.db/x", safari + "/Profiles",
                     data + "/Preferences/com.apple.Safari.plist"] { assertRefused(path, .privacy) }
        for purpose in [Purpose.cache, .leftover, .userFile] { assertRefused(safari + "/History.db", purpose) }
    }

    func testDatabaseMovesWithItsCompanions() throws {
        let all = ["History.db", "History.db-wal", "History.db-shm"].map { safari + "/" + $0 }
        for path in all { try file(path) }
        try file(safari + "/Bookmarks.plist")
        let (cleaner, journal) = try cleaner()
        let report = cleaner.clean(PrivacyScanner(pathGuard: pathGuard, running: RunningApps()).scan())
        XCTAssertEqual(report.trashed.count, 1)
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: safari), ["Bookmarks.plist"])
        // Safari a recréé un fichier annexe : rien ne doit revenir à moitié.
        try file(all[2])
        XCTAssertThrowsError(try cleaner.restore(journal.entries()[0]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: all[0])); XCTAssertFalse(FileManager.default.fileExists(atPath: all[1]))
        try FileManager.default.removeItem(atPath: all[2])
        try cleaner.restore(journal.entries()[0])
        for path in all { XCTAssertTrue(FileManager.default.fileExists(atPath: path)) }
    }

    func testDatabaseStaysWholeWhenTrashFails() throws {
        struct FailsOnMain: Trashing {
            let inner: FolderTrash
            func trash(_ path: String) throws -> String {
                if path.hasSuffix("History.db") { throw CocoaError(.fileWriteNoPermission) }
                return try inner.trash(path)
            }
        }
        try file(safari + "/History.db"); try file(safari + "/History.db-wal")
        let journal = Journal(url: URL(fileURLWithPath: base + "/journal.jsonl"))
        let cleaner = Cleaner(pathGuard: pathGuard, journal: journal, trasher: FailsOnMain(inner: FolderTrash(folder: home + "/.Trash")), running: { RunningApps() })
        XCTAssertEqual(cleaner.clean(PrivacyScanner(pathGuard: pathGuard, running: RunningApps()).scan()).trashed.count, 0)
        XCTAssertEqual(Set(try FileManager.default.contentsOfDirectory(atPath: safari)), ["History.db", "History.db-wal"])
    }

    func testOpenDatabaseIsRefused() throws {
        try file(safari + "/History.db")
        let journal = Journal(url: URL(fileURLWithPath: base + "/journal.jsonl"))
        let cleaner = Cleaner(pathGuard: pathGuard, journal: journal, trasher: FolderTrash(folder: home + "/.Trash"),
                              running: { RunningApps() }, isOpen: { $0.contains { $0.hasSuffix("History.db") } })
        XCTAssertEqual(cleaner.clean(PrivacyScanner(pathGuard: pathGuard, running: RunningApps()).scan()).trashed.count, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: safari + "/History.db"))
    }

    func testUninstallKeepsDataWhenAppIsRefused() throws {
        struct RefusesApps: Trashing {
            let inner: FolderTrash
            func trash(_ path: String) throws -> String {
                if path.hasSuffix(".app") { throw CocoaError(.fileWriteNoPermission) }
                return try inner.trash(path)
            }
        }
        try app("Foo", "com.acme.foo"); try folder(home + "/Library/Application Support/com.acme.foo")
        let scanner = AppScanner(pathGuard: pathGuard, systemLibrary: system)
        let installed = scanner.installedApps(), plan = scanner.plan(for: installed[0], installed: installed)
        let journal = Journal(url: URL(fileURLWithPath: base + "/journal.jsonl")), trash = FolderTrash(folder: home + "/.Trash")
        let refused = Cleaner(pathGuard: pathGuard, journal: journal, trasher: RefusesApps(inner: trash), running: { RunningApps() })
            .uninstall([plan.bundle] + plan.leftovers)
        XCTAssertTrue(refused.permissionDenied); XCTAssertTrue(refused.trashed.isEmpty); XCTAssertEqual(refused.failures.count, 2)
        XCTAssertTrue(FileManager.default.fileExists(atPath: home + "/Library/Application Support/com.acme.foo/data"))
        XCTAssertEqual(try cleaner().0.uninstall([plan.bundle] + plan.leftovers).trashed.count, 2)
    }

    func testLeftoversOfAnAppAlreadyRemoved() throws {
        try app("Foo", "com.acme.foo"); try folder(home + "/Library/Application Support/com.acme.foo")
        let scanner = AppScanner(pathGuard: pathGuard, systemLibrary: system)
        let foo = scanner.installedApps()[0]
        try FileManager.default.removeItem(atPath: foo.path)
        let plan = scanner.plan(for: foo, installed: scanner.installedApps())
        let report = try cleaner().0.uninstall([plan.bundle] + plan.leftovers)
        XCTAssertEqual(report.trashed.count, 1); XCTAssertTrue(report.failures.isEmpty)
    }

    // MARK: Mise à jour de Plumeau

    func testSelfUpdateAcceptsOnlyVerifiableReleases() throws {
        let hash = String(repeating: "a", count: 64)
        func json(tag: String = "v0.4.0", url: String = "https://github.com/JBelliriGenty/Plumeau/releases/download/v0.4.0/Plumeau-0.4.0.zip",
                  digest: String? = nil, size: Int = 1000, pre: Bool = false) -> Data {
            let digest = digest.map { "\"\($0)\"" } ?? "\"sha256:\(hash)\""
            return Data("""
            {"tag_name":"\(tag)","draft":false,"prerelease":\(pre),"assets":[{"name":"Plumeau-0.4.0.zip","size":\(size),"digest":\(digest),"browser_download_url":"\(url)"}]}
            """.utf8)
        }
        XCTAssertEqual(try SelfUpdate.newer(in: json(), than: "0.3.0")?.sha256, hash)
        XCTAssertNil(try SelfUpdate.newer(in: json(), than: "0.4.0"))
        XCTAssertNil(try SelfUpdate.newer(in: json(), than: "0.10.0"))
        XCTAssertNil(try SelfUpdate.newer(in: json(pre: true), than: "0.3.0"))
        for bad in [json(url: "https://example.com/Plumeau-0.4.0.zip"), json(digest: "md5:abc"), json(digest: "sha256:zz"),
                    json(size: 0), json(size: 900_000_000), json(tag: "v0.4.0/../x"), json(tag: "v0.5.0"), Data("{}".utf8)] {
            XCTAssertThrowsError(try SelfUpdate.newer(in: bad, than: "0.3.0"))
        }
    }

    func testProcessCommandTakesAnOrderAndNeverRemoves() throws {
        XCTAssertEqual(try CommandOptions.parse(["processus", "processeur"], currentDirectory: "/").arguments, ["processeur"])
        XCTAssertThrowsError(try CommandOptions.parse(["processus", "memoire", "x"], currentDirectory: "/"))
        XCTAssertThrowsError(try CommandOptions.parse(["processus", "--appliquer"], currentDirectory: "/"))
        XCTAssertFalse(try CommandOptions.parse(["arreter", "42", "--forcer"], currentDirectory: "/").apply)
        XCTAssertEqual(try CommandOptions.parse(["ports", "udp"], currentDirectory: "/").arguments, ["udp"])
        XCTAssertTrue(try CommandOptions.parse(["arreter", "42", "--appliquer"], currentDirectory: "/").apply)
        for bad in [["arreter"], ["arreter", "42", "--tout"], ["processus", "--forcer"], ["nettoyer", "--forcer"]] {
            XCTAssertThrowsError(try CommandOptions.parse(bad, currentDirectory: "/"))
        }
    }

    // MARK: Carte du disque

    func testVolumeUsageKeepsOnlyTheUsersContainer() throws {
        func volume(_ id: String, _ role: String?, _ size: Int, _ name: String = "x") -> [String: Any] {
            ["DeviceIdentifier": id, "Roles": role.map { [$0] } ?? [], "CapacityInUse": size, "Name": name]
        }
        let plist: [String: Any] = ["Containers": [
            ["Volumes": [volume("disk1s1", "Preboot", 999)]],
            ["Volumes": [volume("disk3s1", "System", 10), volume("disk3s2", "Preboot", 3), volume("disk3s3", "Recovery", 4),
                         volume("disk3s5", "Data", 500), volume("disk3s6", "VM", 20), volume("disk3s7", nil, 90, "Jeux")]],
        ]]
        let data = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
        let usage = try XCTUnwrap(VolumeUsage.parse(data, device: "disk3s5"))
        XCTAssertEqual(usage.data, 500)
        XCTAssertEqual(usage.others.map(\.name), ["Volume « Jeux »", "Mémoire d'échange", "macOS", "Démarrage et restauration"])
        XCTAssertEqual(usage.others.map(\.size), [90, 20, 10, 7])
        XCTAssertNil(VolumeUsage.parse(data, device: "disk9s9"))
        XCTAssertNil(VolumeUsage.parse(Data("x".utf8), device: "disk3s5"))
    }

    func testReclaimableSpaceIsNotCalledUnknown() {
        XCTAssertTrue(VolumeUsage.split(hidden: 645, reclaimable: 639) == (639, 6))
        XCTAssertTrue(VolumeUsage.split(hidden: 5, reclaimable: 639) == (5, 0))
        XCTAssertTrue(VolumeUsage.split(hidden: 645, reclaimable: -1) == (0, 645))
        XCTAssertTrue(VolumeUsage.split(hidden: -3, reclaimable: 4) == (0, 0))
    }

    func testTimeMachineIsNamedOnlyWhenItKeepsSnapshots() {
        let full = "com.apple.TimeMachine.2026-12-22-154122.local"
        let emptied = "com.apple.TimeMachine.2026-12-21-224935.local (dataless)"
        XCTAssertEqual(ReclaimableSpace.label(snapshots: [emptied, full]).name, "Time Machine local")
        XCTAssertEqual(ReclaimableSpace.label(snapshots: [emptied]).name, "Libérable par macOS")
        XCTAssertEqual(ReclaimableSpace.label(snapshots: []).name, "Libérable par macOS")
    }

    func testUnreadableHintNamesOnlyKnownFolders() {
        XCTAssertTrue(UnreadableHint.note(for: ["/private/x", "/Library/Caches/com.sophos.cg"], size: 600_000_000_000).contains("Sophos"))
        XCTAssertFalse(UnreadableHint.note(for: ["/Library/Caches/com.sophos.cg"], size: 6_000_000_000).contains("Sophos"))
        XCTAssertFalse(UnreadableHint.note(for: ["/Library/Caches/com.sophos.cgx"], size: 600_000_000_000).contains("Sophos"))
        XCTAssertFalse(UnreadableHint.note(for: [], size: 600_000_000_000).contains("Sophos"))
    }

    // MARK: Cache de Sophos

    // MARK: Réseau

    func testNetworkUsageByProcess() {
        let old = NetworkUsage.parse(",bytes_in,bytes_out,\nSafari.42,1000,500,\nferme.8,900,900,\n")
        let new = NetworkUsage.parse(",bytes_in,bytes_out,\nSafari.42,3000,900,\nEx, App v1.2.7,0,10,\nferme.8,100,950,\nsans numero,5,5,\n")
        XCTAssertEqual(new[7], .init(name: "Ex, App v1.2", received: 0, sent: 10))
        XCTAssertEqual(new.count, 3)
        let rates = NetworkUsage.rates(from: old, to: new, seconds: 2)
        XCTAssertEqual(rates[42], .init(received: 1000, sent: 200))
        XCTAssertEqual(rates[7], .init(received: 0, sent: 5))
        XCTAssertEqual(rates[8], .init(received: 0, sent: 25))
        XCTAssertTrue(NetworkUsage.rates(from: old, to: new, seconds: 0).isEmpty)
        XCTAssertTrue(NetworkUsage.parse("nettop: refusé").isEmpty)
        XCTAssertTrue(NetworkUsage.isPhysical("en0"))
        XCTAssertFalse(NetworkUsage.isPhysical("utun4"))
        XCTAssertFalse(NetworkUsage.isPhysical("lo0"))
    }

    func testPortsAreGroupedByProcess() throws {
        let text = """
        time,,interface,state,bytes_in,bytes_out,rx_dupe,
        18:22:13.1,python3.12.42,,,0,0,0,
        18:22:13.1,tcp4 127.0.0.1:8081<->*:*,,Listen,,,,
        18:22:13.1,tcp4 *:3000<->*:*,,Listen,,,,
        18:22:13.1,tcp6 ::1.3000<->*.*,,Listen,,,,
        18:22:13.1,tcp4 192.0.2.2:50000<->1.2.3.4:443,en0,Established,1,2,0,
        18:22:13.1,tcp6 fe80::1%en0.50001<->2001:db8::1.443,en0,Established,1,2,0,
        18:22:13.1,tcp4 192.0.2.2:50002<->1.2.3.4:80,en0,CloseWait,1,2,0,
        18:22:13.1,sshd-session.9,,,0,0,0,
        18:22:13.1,tcp4 192.0.2.2:22<->192.0.2.3:47880,en0,Established,1,2,0,
        18:22:13.1,Ex, App.44,,,0,0,0,
        time,,interface,type,bytes_in,bytes_out,
        18:22:13.2,mDNSResponder.43,,,0,0,
        18:22:13.2,udp4 *:5353<->*:*,en0,Wired,1,2,
        18:22:13.2,udp4 *:*<->*:*,,,,,
        18:22:13.2,python3.12.42,,,0,0,
        18:22:13.2,quic4 192.0.2.2:51000<->1.2.3.4:443,en0,Wired,1,2,
        """
        let ports = try XCTUnwrap(PortUse.parse(text))
        XCTAssertEqual(ports.map(\.pid), [9, 42, 43])
        XCTAssertEqual(ports[0].summary, "Connexions reçues : TCP 22")
        XCTAssertEqual(ports[1].name, "python3.12")
        XCTAssertEqual(ports[1].summary, "Écoute : TCP 3000, TCP 8081 (ce Mac seulement) · Connexions : TCP 443 (2), UDP 443")
        XCTAssertEqual(ports[2].summary, "Écoute : UDP 5353")
        XCTAssertNil(PortUse.parse(""))
        XCTAssertEqual(PortUse.parse("time,,interface,state,\n"), [])
        XCTAssertEqual(PortUse.usualService(22, udp: false), "SSH")
        XCTAssertNil(PortUse.usualService(22, udp: true))
    }

    func testLatency() {
        let answer = "3 packets transmitted, 2 packets received, 33.3% packet loss\nround-trip min/avg/max/stddev = 1.100/2.250/3.000/0.400 ms"
        XCTAssertEqual(Latency.parse(answer)?.milliseconds, 2.25)
        XCTAssertEqual(Latency.parse(answer)?.loss ?? 0, 0.333, accuracy: 0.0001)
        let silence = Latency.parse("3 packets transmitted, 0 packets received, 100.0% packet loss")
        XCTAssertEqual(silence?.loss, 1)
        XCTAssertNil(silence?.milliseconds)
        XCTAssertNil(Latency.parse("ping: cannot resolve"))
    }

    func testWiFiWords() {
        XCTAssertEqual(WiFiDescription.signal(-45).text, "Excellent")
        XCTAssertEqual(WiFiDescription.signal(-80).level, .poor)
        XCTAssertEqual(WiFiDescription.signal(0).level, .unknown)
        XCTAssertEqual(WiFiDescription.security(0).level, .poor)
        XCTAssertEqual(WiFiDescription.security(11).text, "WPA3")
        XCTAssertEqual(WiFiDescription.security(99).level, .unknown)
    }

    func testProcessesThatMustNotBeStopped() {
        func refused(_ path: String, pid: Int32 = 42, owner: UInt32? = 501) -> Bool {
            ProcessGuard.refusal(pid: pid, owner: owner, path: path, user: 501, own: 7) != nil
        }
        XCTAssertFalse(refused("/Applications/Safari.app/Contents/MacOS/Safari"))
        XCTAssertFalse(refused("/usr/local/bin/node"))
        XCTAssertTrue(refused("/usr/local/bin/node", owner: 0))
        XCTAssertTrue(refused("/usr/local/bin/node", owner: nil))
        XCTAssertTrue(refused("/usr/local/bin/node", pid: 7))
        XCTAssertTrue(refused("/usr/local/bin/node", pid: 1))
        XCTAssertTrue(refused("/usr/local/bin/node", pid: -1))
        XCTAssertTrue(refused("/System/Library/CoreServices/loginwindow.app/Contents/MacOS/loginwindow"))
        XCTAssertTrue(refused("/Library/Ossec/bin/wazuh-agentd"))
        XCTAssertTrue(refused("/Library/Sophos Anti-Virus/SophosUIServer.app/Contents/MacOS/SophosUIServer"))
    }

    func testSophosScriptIsFixedAndGuarded() {
        for action in [SophosCache.Action.measure, .empty] {
            let script = SophosCache.script(action)
            XCTAssertTrue(script.contains("p=/Library/Caches/com.sophos.cg\n"))
            XCTAssertTrue(script.contains("[ ! -L \"$p\" ]"))
            XCTAssertFalse(script.contains("\\"))
        }
        XCTAssertFalse(SophosCache.script(.measure).contains("-delete"))
        XCTAssertFalse(SophosCache.script(.measure).contains("chflags"))
    }

    func testSophosAnswers() throws {
        XCTAssertEqual(try SophosCache.parse(status: 0, text: "2048 0"), .init(size: 2_097_152, complete: true))
        XCTAssertEqual(try SophosCache.parse(status: 0, text: "4 1").complete, false)
        func problem(_ status: Int32, _ text: String) -> SophosCache.Problem? {
            do { _ = try SophosCache.parse(status: status, text: text); return nil } catch { return error as? SophosCache.Problem }
        }
        XCTAssertEqual(problem(1, "0:1: execution error: User canceled. (-128)"), .cancelled)
        XCTAssertEqual(problem(1, "0:1: execution error: x (3)"), .unexpectedFolder)
        XCTAssertEqual(problem(1, "0:1: execution error: x (4)"), .protected)
        XCTAssertNotNil(problem(0, " 0")); XCTAssertNotNil(problem(0, "-1 0")); XCTAssertNotNil(problem(1, "x"))
    }

    func testSophosIsEmptiedOnlyWhenNamed() throws {
        XCTAssertTrue(try CommandOptions.parse(["sophos", "vider", "--appliquer"], currentDirectory: "/").apply)
        for bad in [["sophos", "--appliquer"], ["sophos", "mesurer", "--appliquer"], ["sophos", "x"], ["sophos", "vider", "--tout"]] {
            XCTAssertThrowsError(try CommandOptions.parse(bad, currentDirectory: "/"))
        }
    }

    func testSophosIsJournaledAndNeverRunsWithoutJournal() throws {
        let journal = Journal(url: URL(fileURLWithPath: home + "/journal-sophos.jsonl"))
        _ = try SophosCache.empty(measured: 5, journal: journal) { .init(size: 0, complete: true) }
        XCTAssertEqual(journal.entries().first?.state, .emptied)
        XCTAssertThrowsError(try SophosCache.empty(measured: 5, journal: journal) { throw SophosCache.Problem.protected })
        XCTAssertTrue(journal.entries().contains { $0.state == .failed })
        var ran = false
        let broken = Journal(url: URL(fileURLWithPath: "/dev/null/x/journal.jsonl"))
        XCTAssertThrowsError(try SophosCache.empty(measured: 5, journal: broken) { ran = true; return .init(size: 0, complete: true) })
        XCTAssertFalse(ran)
    }
}
