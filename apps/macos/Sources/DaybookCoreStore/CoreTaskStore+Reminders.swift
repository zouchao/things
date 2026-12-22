// C4 的数据源入口（追加在 CoreTaskStore 上）：提醒命令、落实期次、提醒对账的规划。
// 规则全在核心的 ReminderPlanner（design.md §4.6），这里只做类型转换。

import DaybookCore
import DaybookStore
import Foundation

extension CoreTaskStore: RepeatReading {}
extension CoreTaskStore: LogModeReading {}

extension CoreTaskStore: ReminderEditing {
    public func setReminder(_ ids: [TaskID], time: String) throws {
        _ = try Self.wrap { try core.execute(command: .setReminder(ids: ids, time: time), expected: []) }
    }

    public func clearReminder(_ ids: [TaskID]) throws {
        _ = try Self.wrap { try core.execute(command: .clearReminder(ids: ids), expected: []) }
    }
}

public extension CoreTaskStore {
    /// 点预测期次的通知：按规则和期次键落实副本（不完成），返回副本 ID。规则以模板或副本的 ID 给出。
    @discardableResult
    func materialiseOccurrence(_ templateOrCopy: TaskID, on day: String) throws -> TaskID {
        let outcome = try Self.wrap {
            try core.execute(command: .materialiseOccurrence(id: templateOrCopy, date: day), expected: [])
        }
        guard let id = outcome.createdId else { throw StoreError.invalid("materialise created nothing") }
        return id
    }

    /// 规则 ID → 模板 ID（通知里只有期次键 `occurrence:<rule>:<date>`）。
    func template(ofRule rule: String) throws -> TaskID? {
        try repeatTemplates().first { (try? repeatRule($0.id))?.id == rule }?.id
    }

    /// 提醒对账（design.md §4.6）：`now` 本地墙钟，`zone` 当前偏移与切换点（UTC 时刻、偏移分钟），
    /// `pending` 系统里属于我们的预约。只读业务数据，不进撤销栈、不发变更通知。
    func planReminders(now: String, offsetMinutes: Int32, transitions: [(utc: String, offsetMinutes: Int32)],
                       capacity: Int, pending: [ReminderPlanEntry]) throws -> ReminderPlanSummary {
        let zone = FfiTimeZone(offsetMinutes: offsetMinutes,
                               transitions: transitions.map { FfiTzTransition(utc: $0.utc, offsetMinutes: $0.offsetMinutes) })
        let p = try Self.wrap {
            try core.planReminders(now: now, zone: zone, capacity: UInt64(max(0, capacity)),
                                   pending: pending.map { FfiPendingReminder(key: $0.key, fire: $0.fire, title: $0.title) })
        }
        let entry = { (e: FfiReminderEntry) in ReminderPlanEntry(key: e.key, title: e.title, fire: e.fire) }
        return ReminderPlanSummary(add: p.add.map(entry), remove: p.remove, update: p.update.map(entry),
                                   desired: Int(p.desiredCount), covered: Int(p.covered), uncovered: Int(p.uncoveredCount),
                                   earliestUncovered: p.earliestUncovered, beyondCapacity: Int(p.beyondCapacity),
                                   missed: Int(p.missedCount), earliestMissed: p.earliestMissed)
    }
}
