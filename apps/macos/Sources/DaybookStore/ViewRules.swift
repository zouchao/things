// requirements.md §2.2 视图决策表的纯函数实现。模拟端用它决定每个任务出现在哪些列表；
// B2 交付后这张表由核心的 ViewQuery 负责，界面不再自己推导（design.md §2 第 1 点）。

import Foundation

/// 推导视图成员所需的全部事实。
public struct TaskFacts: Hashable, Sendable {
    public var when: When
    public var deadline: LocalDay?
    public var container: Container
    /// 所属项目在休眠（开始日在未来或某天）。
    public var parentDormant: Bool
    /// 所属项目已关闭、回收或永久删除，不再贡献活动子项。
    public var parentClosed: Bool
    public var status: TaskStatus
    /// 已关闭未归档的项冻结在关闭日（design.md §4.1）。
    public var closedDay: LocalDay?
    public var logged: Bool
    public var trashed: Bool

    public init(when: When, deadline: LocalDay? = nil, container: Container = .none, parentDormant: Bool = false,
                parentClosed: Bool = false, status: TaskStatus = .open, closedDay: LocalDay? = nil,
                logged: Bool = false, trashed: Bool = false) {
        self.when = when
        self.deadline = deadline
        self.container = container
        self.parentDormant = parentDormant
        self.parentClosed = parentClosed
        self.status = status
        self.closedDay = closedDay
        self.logged = logged
        self.trashed = trashed
    }
}

public enum ViewRules {
    /// 任务出现在哪些列表（系统视图 + 所属项目/领域）。
    public static func views(for facts: TaskFacts, today: LocalDay) -> Set<ViewID> {
        // 优先级：垃圾箱 → 日志 → 其余按表推导
        if facts.trashed { return [.trash] }
        if facts.logged { return [.logbook] }
        if facts.parentClosed { return [] }

        let day = facts.closedDay ?? today
        let due = facts.deadline.map { $0 <= day } ?? false
        var views: Set<ViewID> = []
        switch facts.when {
        case .inbox:
            // 收件箱项设截止日时由命令转为随时；这里只兜底，不让到期项从今天消失
            views.insert(.inbox)
            if due { views.insert(.today) }
        case .anytime:
            views.insert(.anytime)
            if due { views.insert(.today) } else if facts.deadline != nil { views.insert(.upcoming) }
        case .on(let start, _):
            if start <= day {
                views.formUnion([.today, .anytime])
            } else if due {
                views.insert(.today)
            } else {
                views.insert(.upcoming)
            }
        case .someday:
            views.insert(due ? .today : .someday)
        }

        // 未独立排期的子项跟随休眠的项目：只保留自己到期带来的今天
        if facts.parentDormant, facts.when == .anytime || facts.when == .inbox {
            views.subtract([.anytime, .upcoming])
        }

        switch facts.container {
        case .none: break
        case .project(let id): views.insert(.project(id))
        case .area(let id): views.insert(.area(id))
        }
        return views
    }

    /// 在计划视图里归到哪一天：开始日优先；只有截止日的随时项按截止日（§2.2、§4.1）。
    public static func upcomingDay(for facts: TaskFacts, today: LocalDay) -> LocalDay? {
        guard views(for: facts, today: today).contains(.upcoming) else { return nil }
        if case .on(let start, _) = facts.when { return start }
        return facts.deadline
    }

    /// 今晚只在计划日当晚分组，跨日回今天普通组。
    public static func isEvening(_ when: When, today: LocalDay) -> Bool {
        if case .on(let start, true) = when { return start == today }
        return false
    }

    /// 计划视图中一个任务归到哪个分组：未来 7 天逐日，之后按月（T06）。
    public static func upcomingSection(for day: LocalDay, today: LocalDay) -> TaskSection.Kind {
        day <= today.adding(days: 7) ? .day(day) : .month(day.firstOfMonth)
    }

    /// 计划视图中拖到某个分组后的新开始日（ui-design.md §5.14）：
    /// 拖到某天就是那天；拖到月份是该月 1 日，1 日已过则改为明天。
    public static func startDay(droppingInto kind: TaskSection.Kind, today: LocalDay) -> LocalDay? {
        switch kind {
        case .day(let d): d
        case .month(let first): first > today ? first : today.adding(days: 1)
        default: nil
        }
    }
}
