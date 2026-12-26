// 重复任务和项目的值类型（requirements §2.4、design.md §4.3）：与核心导出的 FfiRepeatSpec /
// FfiRepeatRule / FfiRepeatPreview / FfiOccurrence 一一对应，CoreTaskStore 只做类型转换。

import Foundation

/// 行的重复身份（ui-design.md §5.1）：模板和预测行标题前蓝色圆底箭头，副本小灰箭头（N13，Things 3.23）。
public enum RepeatBadge: Hashable, Sendable {
    /// 模板：不计为普通待办；勾选它等于完成最近一期。
    case template(ruleID: String)
    /// 已生成的副本；`occurrence` 是期次键，改期不变。
    case copy(templateID: TaskID, occurrence: LocalDay)
    /// 计划视图里尚未生成的期次；行 ID 是 `模板ID@期次`，只用于界面定位。
    case forecast(templateID: TaskID, occurrence: LocalDay)

    public var isForecast: Bool { if case .forecast = self { true } else { false } }
    public var isCopy: Bool { if case .copy = self { true } else { false } }
    public var isTemplate: Bool { if case .template = self { true } else { false } }

    /// 副本和预测行跳转、作用于的模板；模板本身返回 nil（它的 ID 就是行 ID）。
    public var templateID: TaskID? {
        switch self {
        case .template: nil
        case .copy(let t, _), .forecast(let t, _): t
        }
    }

    public var occurrence: LocalDay? {
        switch self {
        case .template: nil
        case .copy(_, let d), .forecast(_, let d): d
        }
    }
}

/// 改到哪一天（N27）：日期命令的三种写法。
public enum RedateTarget: Hashable, Sendable {
    case when(When)
    /// ±1 天、±1 周。
    case step(days: Int)
    /// Jump Start 输入框的文字，可以带时间。
    case text(String)
}

/// 改重复任务的日期前要问的（N27，Things 3.23）：固定日程的一期挪到日程里没有的日子。
public struct RescheduleQuestion: Hashable, Sendable {
    public let templateID: TaskID
    public let title: String
    public let from: LocalDay
    public let to: LocalDay
    /// 更新规则以后，这一期的期次键。
    public let occurrenceAfter: LocalDay

    public init(templateID: TaskID, title: String, from: LocalDay, to: LocalDay, occurrenceAfter: LocalDay) {
        self.templateID = templateID
        self.title = title
        self.from = from
        self.to = to
        self.occurrenceAfter = occurrenceAfter
    }
}

/// Things 的 Make Exception / Update Rule；取消是 nil。
public enum RescheduleAnswer: Hashable, Sendable {
    /// 只移动这一份，规则不变。
    case exception
    /// 改规则，以后的都跟着新日期。
    case updateRule
}

public enum RepeatMode: String, Hashable, Sendable {
    case schedule
    case afterCompletion = "after_completion"
}

public enum RepeatState: String, Hashable, Sendable {
    case active, waiting, paused, stopped
}

/// RepeatPicker 编辑的内容。`rule` 是 RFC 5545 子集，可含 `UNTIL` 或 `COUNT`。
public struct RepeatSetting: Hashable, Sendable {
    public var mode: RepeatMode
    public var rule: String
    public var anchor: LocalDay?
    /// 仅固定日程：有值时重复日是截止日，提前这么多天出现；0 = 当天截止。
    public var leadDays: Int?
    public var reminderTime: String?

    public init(mode: RepeatMode, rule: String, anchor: LocalDay? = nil, leadDays: Int? = nil, reminderTime: String? = nil) {
        self.mode = mode
        self.rule = rule
        self.anchor = anchor
        self.leadDays = leadDays
        self.reminderTime = reminderTime
    }
}

/// 一条重复规则的当前值。`setting.rule` 不含 `UNTIL` / `COUNT`，它们在 `until` / `remaining` 里。
public struct RepeatRuleInfo: Hashable, Sendable {
    public let id: String
    public let templateID: TaskID
    public let state: RepeatState
    public let setting: RepeatSetting
    public let until: LocalDay?
    public let remaining: Int?
    public let nextDate: LocalDay?

    public init(id: String, templateID: TaskID, state: RepeatState, setting: RepeatSetting, until: LocalDay?,
                remaining: Int?, nextDate: LocalDay?) {
        self.id = id
        self.templateID = templateID
        self.state = state
        self.setting = setting
        self.until = until
        self.remaining = remaining
        self.nextDate = nextDate
    }
}

/// 预览的一次：期次、出现日与截止日。
public struct RepeatPreviewItem: Hashable, Sendable {
    public let occurrence: LocalDay
    public let appear: LocalDay
    public let deadline: LocalDay?

    public init(occurrence: LocalDay, appear: LocalDay, deadline: LocalDay?) {
        self.occurrence = occurrence
        self.appear = appear
        self.deadline = deadline
    }
}

/// 尚未生成的期次（C4 的提醒排期用）。期次键是 `(ruleID, occurrence)`。
public struct RepeatOccurrence: Hashable, Sendable {
    public let ruleID: String
    public let templateID: TaskID
    public let title: String
    public let occurrence: LocalDay
    public let appear: LocalDay
    public let deadline: LocalDay?
    public let reminderTime: String?

    public init(ruleID: String, templateID: TaskID, title: String, occurrence: LocalDay, appear: LocalDay,
                deadline: LocalDay?, reminderTime: String?) {
        self.ruleID = ruleID
        self.templateID = templateID
        self.title = title
        self.occurrence = occurrence
        self.appear = appear
        self.deadline = deadline
        self.reminderTime = reminderTime
    }
}

// MARK: - 提醒对账（C4、design.md §4.6）

/// 核心 `plan_reminders` 的一条预约：键是 `item:<id>` 或 `occurrence:<rule>:<date>`，`fire` 是本地墙钟。
public struct ReminderPlanEntry: Hashable, Sendable {
    public let key: String
    public let title: String
    public let fire: String

    public init(key: String, title: String, fire: String) {
        self.key = key
        self.title = title
        self.fire = fire
    }
}

/// 核心 `plan_reminders` 的结果。
public struct ReminderPlanSummary: Hashable, Sendable {
    public let add: [ReminderPlanEntry]
    public let remove: [String]
    public let update: [ReminderPlanEntry]
    public let desired: Int
    public let covered: Int
    public let uncovered: Int
    public let earliestUncovered: String?
    public let beyondCapacity: Int
    public let missed: Int
    public let earliestMissed: String?

    public init(add: [ReminderPlanEntry], remove: [String], update: [ReminderPlanEntry], desired: Int, covered: Int,
                uncovered: Int, earliestUncovered: String?, beyondCapacity: Int, missed: Int, earliestMissed: String?) {
        self.add = add
        self.remove = remove
        self.update = update
        self.desired = desired
        self.covered = covered
        self.uncovered = uncovered
        self.earliestUncovered = earliestUncovered
        self.beyondCapacity = beyondCapacity
        self.missed = missed
        self.earliestMissed = earliestMissed
    }
}
