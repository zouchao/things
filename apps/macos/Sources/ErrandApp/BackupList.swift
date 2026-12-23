// 设置 → 高级 → 备份与恢复（ui-design §5.10）：列出快照（时间、版本），恢复前确认。
// 规则在这里（纯 Swift，可测）；视图在 SettingsWindow。

import DaybookCoreStore
import DaybookStore
import Foundation

@MainActor
public final class BackupListModel {
    public struct Entry: Equatable, Sendable {
        public let snapshot: SnapshotRecord
        /// 「2026-12-18 09:00 · 每日 · v0.1.0 / 数据版本 3」
        public let title: String
    }

    private let store: CoreTaskStore
    private let localizer: (String) -> String
    public private(set) var entries: [Entry] = []
    public private(set) var lastError: Error?

    public init(store: CoreTaskStore, localizer: @escaping (String) -> String) {
        self.store = store
        self.localizer = localizer
    }

    public func reload() {
        do {
            entries = try store.snapshots().map { Entry(snapshot: $0, title: describe($0)) }
            lastError = nil
        } catch {
            entries = []
            lastError = error
        }
    }

    public func describe(_ s: SnapshotRecord) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .medium
        formatter.timeStyle = .short
        let kind = localizer("settings.backup.kind.\(s.kind.rawValue)")
        return "\(formatter.string(from: s.createdAt)) · \(kind) · \(s.appVersion) / \(localizer("settings.backup.schema")) \(s.schemaVersion)"
    }

    /// 确认框的说明：恢复会替换当前全部数据，恢复前自动再做一份快照，可以再恢复回来。
    public func confirmationText(for entry: Entry) -> String {
        "\(localizer("settings.backup.confirm"))\n\n\(entry.title)"
    }

    /// 用户确认后恢复。`confirm` 返回 false 时什么都不做。
    public func restore(_ entry: Entry, confirm: (String) -> Bool) throws {
        guard confirm(confirmationText(for: entry)) else { return }
        try store.restore(snapshot: entry.snapshot)
        reload()
    }

    /// 立即备份一份。
    public func backUpNow() throws {
        try store.snapshotNow()
        reload()
    }
}
