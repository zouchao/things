// N42：时间线。小组件不会自己每秒醒来：系统按时间线里的条目换画面，所以除了「现在」，
// 还要放一条「下一个零点」——今天列表过了零点要换成新的一天，计划里的「明天」也要跟着走。
// 之后用 .atEnd 让系统再来要（应用每次提交也会主动 reload）。

import ErrandStore
import Foundation
import WidgetKit

public struct WidgetEntry: TimelineEntry, Sendable {
    public let date: Date
    public let content: WidgetContent
    public let plus: WidgetPlusButton

    public init(date: Date, content: WidgetContent, plus: WidgetPlusButton = .inbox) {
        self.date = date
        self.content = content
        self.plus = plus
    }
}

public enum WidgetTimelinePlan {
    /// `load` 按给定的本地日算内容（扩展会按那一天只读打开副本）。读不到时返回 `unavailable` 的内容，
    /// 时间线照样有两条：零点还是要换画面，那时应用可能已经跑过、副本已经在了。
    public static func entries(now: Date, calendar: Calendar = .current,
                               load: (LocalDay) -> WidgetContent) -> [WidgetEntry] {
        let today = LocalDay.today(in: calendar.timeZone, now: now)
        let midnight = calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: now) ?? now)
        return [WidgetEntry(date: now, content: load(today)),
                WidgetEntry(date: midnight, content: load(today.adding(days: 1)))]
    }
}
