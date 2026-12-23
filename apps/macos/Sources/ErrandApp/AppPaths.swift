// 数据位置（design.md §5）：~/Library/Application Support/Errand/errand.sqlite，
// 快照在旁边的 errand.sqlite.backups/（B1）。ERRAND_DATA_DIR 可以改到别处（测试、并排试用）。

import Foundation

public struct AppPaths: Sendable {
    public let directory: URL

    public init(directory: URL) {
        self.directory = directory
    }

    /// 环境变量 `ERRAND_DATA_DIR` 优先，否则 Application Support/Errand。
    public static func standard(environment: [String: String] = ProcessInfo.processInfo.environment,
                                support: URL = applicationSupport) -> AppPaths {
        if let custom = environment["ERRAND_DATA_DIR"], !custom.isEmpty {
            return AppPaths(directory: URL(fileURLWithPath: custom, isDirectory: true))
        }
        return AppPaths(directory: support.appendingPathComponent("Errand", isDirectory: true))
    }

    /// 本用户的 ~/Library/Application Support。
    public static var applicationSupport: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
    }

    public var library: URL { directory.appendingPathComponent("errand.sqlite") }
    public var backups: URL { directory.appendingPathComponent("errand.sqlite.backups", isDirectory: true) }

    /// 建目录（只给本用户读写）。
    public func prepare(fileManager: FileManager = .default) throws {
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
    }
}
