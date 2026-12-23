// N1：改名前（Daybook）的资料库和偏好搬到 Errand。只用临时目录和临时偏好域，
// 不碰真的 ~/Library/Application Support/Daybook 和 app.daybook.dev。

import ErrandCoreStore
import ErrandPlatform
import ErrandStore
import XCTest
@testable import ErrandApp

@MainActor
final class LegacyMigrationTests: XCTestCase {
    private var support: URL!
    private var old: URL { support.appendingPathComponent("Daybook", isDirectory: true) }
    private var new: URL { support.appendingPathComponent("Errand", isDirectory: true) }
    private let fm = FileManager.default

    override func setUp() async throws {
        support = fm.temporaryDirectory.appendingPathComponent("errand-migration-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: support, withIntermediateDirectories: true)
    }

    override func tearDown() async throws {
        try? fm.removeItem(at: support)
    }

    private func write(_ text: String, _ name: String, in dir: URL) throws {
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: dir.appendingPathComponent(name))
    }

    private func read(_ path: String, in dir: URL) throws -> String {
        String(decoding: try Data(contentsOf: dir.appendingPathComponent(path)), as: UTF8.self)
    }

    /// 目录里所有文件（相对路径 → 内容），用来比对「每个文件都在、内容不变」。
    private func contents(of dir: URL) throws -> [String: Data] {
        var out: [String: Data] = [:]
        let base = dir.resolvingSymlinksInPath().path
        for case let url as URL in fm.enumerator(at: dir, includingPropertiesForKeys: [.isRegularFileKey])! {
            guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else { continue }
            let path = url.resolvingSymlinksInPath().path
            out[String(path.dropFirst(base.count + 1))] = try Data(contentsOf: url)
        }
        return out
    }

    private func migrate(_ environment: [String: String] = [:]) throws -> LegacyMigration.Outcome {
        try LegacyMigration.migrateLibrary(support: support, environment: environment)
    }

    func testMovesTheOldLibraryAndRenamesItsFilesKeepingEveryByte() throws {
        try write("main", "daybook.sqlite", in: old)
        try write("wal", "daybook.sqlite-wal", in: old)
        try write("shm", "daybook.sqlite-shm", in: old)
        try write("snapshot", "daily-1.sqlite", in: old.appendingPathComponent("daybook.sqlite.backups"))
        try write("meta", "daily-1.meta", in: old.appendingPathComponent("daybook.sqlite.backups"))
        try write("123\n", "daybook.lock", in: old)
        try write("mine", "notes.txt", in: old)
        let before = try contents(of: old)

        XCTAssertEqual(try migrate(), .migrated)

        XCTAssertFalse(fm.fileExists(atPath: old.path), "the old directory became the new one")
        XCTAssertEqual(try read("errand.sqlite", in: new), "main")
        XCTAssertEqual(try read("errand.sqlite-wal", in: new), "wal")
        XCTAssertEqual(try read("errand.sqlite-shm", in: new), "shm")
        XCTAssertEqual(try read("errand.sqlite.backups/daily-1.sqlite", in: new), "snapshot")
        XCTAssertEqual(try read("notes.txt", in: new), "mine", "files without the old name keep theirs")
        let renamed = Dictionary(uniqueKeysWithValues: before.map { (LegacyMigration.newName($0.key), $0.value) })
        XCTAssertEqual(try contents(of: new), renamed, "every file the old library had, same contents")
        XCTAssertEqual(AppPaths.standard(environment: [:], support: support).library.lastPathComponent, "errand.sqlite")
    }

    /// 没 checkpoint 的 WAL（上次 Daybook 崩了）：三个文件一起改名，打开新库时数据都在。
    func testARealLibraryWithAPendingWALOpensAfterTheMove() throws {
        let scratch = support.appendingPathComponent("scratch", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        let live = scratch.appendingPathComponent("daybook.sqlite")
        let store = try CoreTaskStore.open(at: live, today: LocalDay(year: 2026, month: 12, day: 18))
        let id = try store.create(title: "旧库里的任务", notes: "", in: .inbox, after: nil)
        // 打开着就拷：主库里还没有这条，它只在 WAL 里。
        try fm.createDirectory(at: old, withIntermediateDirectories: true)
        for suffix in ["", "-wal", "-shm"] {
            try fm.copyItem(at: scratch.appendingPathComponent("daybook.sqlite\(suffix)"),
                            to: old.appendingPathComponent("daybook.sqlite\(suffix)"))
        }
        store.close()
        let wal = try fm.attributesOfItem(atPath: old.appendingPathComponent("daybook.sqlite-wal").path)[.size] as? Int
        XCTAssertGreaterThan(wal ?? 0, 0, "the copy has a WAL with data in it")

        XCTAssertEqual(try migrate(), .migrated)

        XCTAssertFalse(fm.fileExists(atPath: new.appendingPathComponent("daybook.sqlite-wal").path))
        let reopened = try CoreTaskStore.open(at: new.appendingPathComponent("errand.sqlite"))
        defer { reopened.close() }
        XCTAssertEqual(try reopened.task(id).title, "旧库里的任务")
    }

    func testBothDirectoriesLeavesDaybookAlone() throws {
        try write("old", "daybook.sqlite", in: old)
        try write("new", "errand.sqlite", in: new)
        let before = try contents(of: old)

        XCTAssertEqual(try migrate(), .bothExist)

        XCTAssertEqual(try contents(of: old), before, "Daybook untouched")
        XCTAssertEqual(try read("errand.sqlite", in: new), "new")
    }

    func testTheEnvironmentOverrideSkipsMigration() throws {
        try write("old", "daybook.sqlite", in: old)
        let custom = support.appendingPathComponent("custom").path

        XCTAssertEqual(try migrate(["ERRAND_DATA_DIR": custom]), .overridden)

        XCTAssertEqual(try read("daybook.sqlite", in: old), "old")
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }

    func testNothingToDoWithoutAnOldLibrary() throws {
        XCTAssertEqual(try migrate(), .nothingToMigrate)
        XCTAssertFalse(fm.fileExists(atPath: new.path), "migration does not create the new directory")
        try write("new", "errand.sqlite", in: new)
        XCTAssertEqual(try migrate(), .nothingToMigrate)
    }

    /// Daybook 还开着这个库（拿着 daybook.lock）：不搬，也不建新目录（否则下次就成了「两个都有」）。
    func testALibraryStillInUseByDaybookIsNotMoved() throws {
        try write("old", "daybook.sqlite", in: old)
        let held = try XCTUnwrap(try LibraryLock.acquire(in: old, fileName: "daybook.lock"))
        defer { held.release() }

        XCTAssertEqual(try migrate(), .legacyInUse)

        XCTAssertEqual(try read("daybook.sqlite", in: old), "old")
        XCTAssertFalse(fm.fileExists(atPath: new.path))
    }

    /// 上次搬到一半（文件改了一部分名）就被打断：再启动时接着做完，不覆盖已经改好的。
    func testAnInterruptedMigrationFinishesOnTheNextLaunch() throws {
        try write("main", "daybook.sqlite", in: old)
        try write("wal", "errand.sqlite-wal", in: old)
        try write("shm", "daybook.sqlite-shm", in: old)

        XCTAssertEqual(try migrate(), .migrated)

        XCTAssertEqual(try read("errand.sqlite", in: new), "main")
        XCTAssertEqual(try read("errand.sqlite-wal", in: new), "wal")
        XCTAssertEqual(try read("errand.sqlite-shm", in: new), "shm")
    }

    /// 同一个名字新旧都有（不该发生）：两个都留着，不覆盖、不删。
    func testNeverOverwritesAFileThatAlreadyHasTheNewName() throws {
        try write("old", "daybook.sqlite", in: old)
        try write("other", "errand.sqlite", in: old)

        XCTAssertEqual(try migrate(), .migrated)

        XCTAssertEqual(try read("daybook.sqlite", in: new), "old")
        XCTAssertEqual(try read("errand.sqlite", in: new), "other")
    }

    // MARK: - 偏好

    private func suite() -> (UserDefaults, String) {
        let name = "errand.tests.migration.\(UUID().uuidString)"
        addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: name) }
        return (UserDefaults(suiteName: name)!, name)
    }

    func testPreferencesAreCopiedOnceWithTheirNamesRenamed() throws {
        let (target, _) = suite()
        let legacy: [String: Any] = [
            "NSWindow Frame DaybookMain": "10 20 900 600 0 0 1440 900 ",
            "NSSplitView Subview Frames DaybookMain.split": ["0, 0, 200, 600, NO, NO"],
            "daybook.sidebar.collapsedAreas": ["a1"],
            "quickAdd.hotKey": Data([1, 2, 3]),
            "statusItem.visible": false,
            "reminders.sound": false,
        ]
        target.set(true, forKey: "statusItem.visible")

        XCTAssertTrue(LegacyMigration.copyPreferences(from: legacy, into: target))

        XCTAssertEqual(target.string(forKey: "NSWindow Frame ErrandMain"), "10 20 900 600 0 0 1440 900 ")
        XCTAssertEqual(target.stringArray(forKey: "NSSplitView Subview Frames ErrandMain.split"), ["0, 0, 200, 600, NO, NO"])
        XCTAssertEqual(target.stringArray(forKey: "errand.sidebar.collapsedAreas"), ["a1"])
        XCTAssertEqual(target.data(forKey: "quickAdd.hotKey"), Data([1, 2, 3]))
        XCTAssertEqual(target.object(forKey: "statusItem.visible") as? Bool, true, "a key Errand already has is not overwritten")
        XCTAssertEqual(target.object(forKey: "reminders.sound") as? Bool, false)
        XCTAssertNil(target.object(forKey: "NSWindow Frame DaybookMain"))
        XCTAssertTrue(target.bool(forKey: LegacyMigration.preferencesMarker))

        // 第二次：标记在，什么都不做（之后在 Errand 里改的设置不会被旧值盖掉）。
        target.set(true, forKey: "reminders.sound")
        XCTAssertFalse(LegacyMigration.copyPreferences(from: legacy, into: target))
        XCTAssertEqual(target.object(forKey: "reminders.sound") as? Bool, true)
    }

    func testNoOldPreferencesStillSetsTheMarker() {
        let (target, _) = suite()
        XCTAssertFalse(LegacyMigration.copyPreferences(from: nil, into: target))
        XCTAssertTrue(target.bool(forKey: LegacyMigration.preferencesMarker))
        XCTAssertFalse(LegacyMigration.copyPreferences(from: ["reminders.sound": false], into: target), "only once")
        XCTAssertNil(target.object(forKey: "reminders.sound"))
    }

    /// 启动时的整套：读旧偏好域（这里是临时域）、搬库；有环境变量时两样都不做。
    func testLaunchRunsBothStepsUnlessOverridden() throws {
        try write("old", "daybook.sqlite", in: old)
        let (target, _) = suite()
        let (legacy, legacyName) = suite()
        legacy.set(false, forKey: "reminders.sound")

        let skipped = try LegacyMigration.atLaunch(environment: ["ERRAND_DATA_DIR": "/tmp/x"], support: support,
                                                   defaults: target, legacyDomain: legacyName)
        XCTAssertEqual(skipped, .overridden)
        XCTAssertNil(target.object(forKey: "reminders.sound"))
        XCTAssertFalse(target.bool(forKey: LegacyMigration.preferencesMarker))

        let outcome = try LegacyMigration.atLaunch(environment: [:], support: support, defaults: target,
                                                   legacyDomain: legacyName)
        XCTAssertEqual(outcome, .migrated)
        XCTAssertEqual(target.object(forKey: "reminders.sound") as? Bool, false)
        XCTAssertEqual(try read("errand.sqlite", in: new), "old")
        XCTAssertEqual(legacy.object(forKey: "reminders.sound") as? Bool, false, "the old domain is left as it was")
    }
}
