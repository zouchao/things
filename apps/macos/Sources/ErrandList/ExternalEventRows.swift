// 搜索里 Teams／日历两页的行（N65）。会议和事件都是只读的外部数据：不入库、不能选、不能拖、不算进任何计数。
// 形状照 JiraRows：整页都是外部数据（核心不服务这两个视图键，loadPage 短路），行全从这里来。
//
// 排法照**计划页**的事件分组：每一天的日标题下面接那天的事件行，**没有**灰底块（今天页才有块）。
// 只列有事件的那几天——这是搜索里的一页，不是看一周日程，空的日子不占一屏标题。
// 一天最后一行下面留 eventGroupGap 到下一天（CalendarRows 的 eventEndsGroup 已经算好）。
//
// 窗口＝ExternalEventWindow（昨天到往后八天，和 TeamsService 的默认滚动窗口同一个来源）。
// 页内筛选按标题客户端过滤，折叠和快速查找共用 TextMatch。

import ErrandCommands
import ErrandStore
import Foundation

/// 这次重查要显示的 Teams 会议。形状照 CalendarPresentation：按天给，跨天的会议在覆盖到的每一天各出现一次。
public struct TeamsPresentation: Sendable {
    public var events: [LocalDay: [CalendarEvent]]
    public var zone: TimeZone
    public var locale: Locale
    /// 功能开没开：没开时这一页是引导去设置的空态（入口本身照旧显示）。
    public var isEnabled: Bool

    public init(events: [LocalDay: [CalendarEvent]] = [:], zone: TimeZone = .current,
                locale: Locale = .current, isEnabled: Bool = true) {
        self.events = events
        self.zone = zone
        self.locale = locale
        self.isEnabled = isEnabled
    }

    /// 事件行复用日历那一套（同一种只读行、同一套行高、同一套排序）。
    var calendar: CalendarPresentation {
        CalendarPresentation(events: events, zone: zone, locale: locale, isEnabled: isEnabled)
    }
}

enum ExternalEventRows {
    /// 一页外部事件。`key` 是资源键前缀（teams / calendar）：空态、未启用、无匹配三行文案都按它取。
    static func rows(_ p: CalendarPresentation, view: ViewID, today: LocalDay, key: String,
                     filter: String) -> [TaskListModel.Row] {
        guard p.isEnabled else { return [TaskListModel.externalNotice(L10n["\(key).disabled"], id: "\(key):disabled")] }
        let needle = TextMatch.fold(filter)
        var out: [TaskListModel.Row] = []
        for day in ExternalEventWindow.days(today: today) {
            let all = p.events[day] ?? []
            let kept = needle.isEmpty ? all : all.filter { TextMatch.matches($0.title, needle) }
            // 已取消／已拒绝的照旧不显示，排序也照 CalendarDay（全天与跨天续日在前）。
            guard !CalendarDay.events(kept, on: day, in: p.zone).isEmpty else { continue }
            out.append(.header(.day(day), today: today, view: view))
            out += CalendarRows.rows(kept, on: day, section: .day(day), block: false, p)
        }
        guard !out.isEmpty else {
            return [needle.isEmpty
                ? TaskListModel.externalNotice(L10n["\(key).empty"], id: "\(key):empty")
                : TaskListModel.externalNotice(L10n.format("external.no_matches", filter), id: "\(key):no_matches")]
        }
        return out
    }
}