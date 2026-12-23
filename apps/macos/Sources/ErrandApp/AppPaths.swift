// 数据位置（design.md §5）：~/Library/Application Support/Daybook/daybook.sqlite，
// 快照在旁边的 daybook.sqlite.backups/（B1）。DAYBOOK_DATA_DIR 可以改到别处（测试、并排试用）。

import Foundation

public struct AppPaths: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// 环境变量 `DAYBOOK_DATA_DIR` 优先，否则 Application Support/Daybook。
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment,
                                fileManager: FileManager = .default) -> AppPaths {
        if let custom = environment["DAYBOOK_DATA_DIR"], !custom.isEmpty {
            return AppPaths(directory: URL(fileURLWithPath: custom, isDirectory: true))
        }
        let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return AppPaths(directory: support.appendingPathComponent("Daybook", isDirectory: true))
    }

    public var library: URL { directory.appendingPathComponent("daybook.sqlite") }
    public var backups: URL { directory.appendingPathComponent("daybook.sqlite.backups", isDirectory: true) }

    /// 建目录（只给本用户读写）。
    public func prepare(fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
    }
}
