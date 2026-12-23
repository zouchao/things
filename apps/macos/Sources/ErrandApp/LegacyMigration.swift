// N1：应用从 Daybook 改名为 Errand。启动时（打开库之前）把旧名字下的资料库和偏好接过来，用户的数据一条不丢：
//
// 资料库（Application Support）：
// - ERRAND_DATA_DIR 设了就什么都不做（试用库、测试）。
// - 只有 Daybook/ 没有 Errand/：先拿旧目录里的 daybook.lock（Daybook 还开着这个库就不动，下次启动再试），
//   再把整个目录原子地改名成 Errand/（同一卷里一次 rename，RENAME_EXCL：目标已存在就失败，绝不覆盖）。
//   然后在新目录里把 daybook.sqlite 及其 -wal/-shm、daybook.sqlite.backups/ 等改成 errand 的名字。
//   这时没有任何连接开着库（锁保证 Daybook 没开，我们自己还没打开），WAL 和主库一起改名，下次打开时 SQLite
//   照常把 WAL 合进来；主库最后改名，所以中途被打断时下次启动还会认出这是没搬完的库，接着改完。
// - 两个目录都在：用 Errand/，Daybook/ 原样留着，记一条日志。
// - 从不删除任何文件；新名字已经被占用的文件保留旧名字，不覆盖。
//
// 偏好：第一次启动时把 app.daybook.dev 的偏好域复制进 app.errand.dev，只做一次（标记键）。
// 键名里带旧名字的（窗口尺寸 `NSWindow Frame DaybookMain`、侧边栏的 `daybook.sidebar.collapsedAreas`）换成新名字；
// Errand 里已经有的键不覆盖。旧偏好域只读，不改。
//
// 通知：系统的待触发提醒属于旧 bundle ID，带不过来。新应用启动后照常从核心重建预约（ReminderService 对账），
// 系统会为 Errand 重新询问一次通知权限。

import Darwin
import ErrandPlatform
import Foundation

public enum LegacyMigration {
    public enum Outcome: Equatable, Sendable {
        /// ERRAND_DATA_DIR 指定了数据目录，不迁移。
        case overridden
        /// 没有旧库（或者已经搬过了）。
        case nothingToMigrate
        /// Daybook/ 和 Errand/ 都在：用 Errand/，Daybook/ 不动。
        case bothExist
        /// Daybook 还开着旧库：这次不搬，用新目录（还不存在，会新建）之前先退回。
        case legacyInUse
        case migrated
    }

    public static let legacyDirectoryName = "Daybook"
    public static let legacyBundleID = "app.daybook.dev"
    static let legacyLockName = "daybook.lock"
    /// 偏好已经从 app.daybook.dev 复制过（不论旧域里有没有东西）。
    public static let preferencesMarker = "migration.daybookPreferencesCopied"

    /// 启动时调用，先于 AppPaths.prepare() 和打开库。偏好的复制也只在没有 ERRAND_DATA_DIR 时做：
    /// 试用库和冒烟测试不该替用户消耗这次一次性的复制。
    @discardableResult
    public static func atLaunch(environment: [String: String] = ProcessInfo.processInfo.environment,
                                support: URL = AppPaths.applicationSupport,
                                defaults: UserDefaults = .standard,
                                legacyDomain: String = legacyBundleID) throws -> Outcome {
        if isOverridden(environment) { return .overridden }
        if copyPreferences(from: defaults.persistentDomain(forName: legacyDomain), into: defaults) {
            log("copied preferences from \(legacyDomain)")
        }
        return try migrateLibrary(support: support, environment: environment)
    }

    static func isOverridden(_ environment: [String: String]) -> Bool {
        !(environment["ERRAND_DATA_DIR"] ?? "").isEmpty
    }

    // MARK: - 资料库

    public static func migrateLibrary(support: URL, environment: [String: String]) throws -> Outcome {
        if isOverridden(environment) { return .overridden }
        let fm = FileManager.default
        let old = support.appendingPathComponent(legacyDirectoryName, isDirectory: true)
        let new = AppPaths.standard(environment: [:], support: support).directory
        let oldExists = isDirectory(old)
        if isDirectory(new) {
            if oldExists {
                // 上次搬到一半（目录已改名、文件没改完）的话，旧目录不会还在；两个都在就是用户自己的两份，不碰。
                log("both \(old.path) and \(new.path) exist; using \(new.lastPathComponent), leaving \(old.lastPathComponent) untouched")
                return .bothExist
            }
            // 目录搬过了但文件没改完名（被打断）：接着改。
            return try renameFiles(in: new, fileManager: fm) ? .migrated : .nothingToMigrate
        }
        guard oldExists else { return .nothingToMigrate }

        // Daybook 还开着这个库就不搬：搬走正在写的库会让它写到已经不在原处的文件里。
        guard let lock = try LibraryLock.acquire(in: old, fileName: legacyLockName, recordsHolder: false) else {
            log("\(old.path) is in use by Daybook (pid \(LibraryLock.holder(in: old, fileName: legacyLockName).map(String.init) ?? "?")); not migrating now")
            return .legacyInUse
        }
        defer { lock.release() }
        try moveExclusively(old, to: new)
        log("moved \(old.path) to \(new.path)")
        _ = try renameFiles(in: new, fileManager: fm)
        return .migrated
    }

    /// 旧文件名 → 新文件名：`daybook.` 开头的换成 `errand.`（daybook.sqlite、-wal、-shm、.backups、.lock、.sock、
    /// 恢复用的 .restore-*），别的原样。
    static func newName(_ relativePath: String) -> String {
        guard relativePath.hasPrefix("daybook.") else { return relativePath }
        return "errand." + relativePath.dropFirst("daybook.".count)
    }

    /// 在（已经搬好的）目录里把旧名字的文件改成新名字。主库 `daybook.sqlite` 放到最后。返回是否改了什么。
    private static func renameFiles(in dir: URL, fileManager fm: FileManager) throws -> Bool {
        let names = try fm.contentsOfDirectory(atPath: dir.path).filter { newName($0) != $0 }
        let ordered = names.filter { $0 != "daybook.sqlite" } + names.filter { $0 == "daybook.sqlite" }
        var changed = false
        for name in ordered {
            let from = dir.appendingPathComponent(name)
            let to = dir.appendingPathComponent(newName(name))
            do {
                try moveExclusively(from, to: to)
                changed = true
            } catch let error as POSIXError where error.code == .EEXIST {
                // 新名字已被占用：两个都留着，记下来，不覆盖。
                log("kept \(from.lastPathComponent): \(to.lastPathComponent) already exists")
            }
        }
        if changed { log("renamed the library files in \(dir.path) to errand.*") }
        return changed
    }

    /// 一次 rename：原子，不跨卷，目标已存在时失败（EEXIST），不覆盖。
    private static func moveExclusively(_ from: URL, to: URL) throws {
        guard renamex_np(from.path, to.path, UInt32(RENAME_EXCL)) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }

    private static func isDirectory(_ url: URL) -> Bool {
        var isDir: ObjCBool = false
        return FileManager.default.fileExists(atPath: url.path, isDirectory: &isDir) && isDir.boolValue
    }

    // MARK: - 偏好

    /// 旧偏好的键名 → 新键名：窗口和分栏的自动保存名 DaybookMain、侧边栏的 daybook.* 键。
    static func newPreferenceKey(_ key: String) -> String {
        key.replacingOccurrences(of: "DaybookMain", with: "ErrandMain")
            .replacingOccurrences(of: "daybook.", with: "errand.")
    }

    /// 把旧偏好复制进 `defaults`，只做一次。`legacy` 为 nil 表示没有旧偏好域。返回是否复制了东西。
    @discardableResult
    public static func copyPreferences(from legacy: [String: Any]?, into defaults: UserDefaults) -> Bool {
        guard !defaults.bool(forKey: preferencesMarker) else { return false }
        var copied = false
        for (key, value) in legacy ?? [:] where key != preferencesMarker {
            let target = newPreferenceKey(key)
            guard defaults.object(forKey: target) == nil else { continue }
            defaults.set(value, forKey: target)
            copied = true
        }
        defaults.set(true, forKey: preferencesMarker)
        return copied
    }

    private static func log(_ message: String) {
        FileHandle.standardError.write(Data("errand: migration: \(message)\n".utf8))
    }
}
