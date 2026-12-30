// 日历事件在列表里的样子（N45）。事件是只读的系统数据：不入库、不能选、不能拖、不算进任何计数。
// 今天、明天、某一天的页：最上面一整块浅灰圆角底（list-today.jpg、quickfind-lists-311.png）。
// 计划：每一天标题下面、任务上面，没有灰底（list-upcoming.jpg）。
// 行里先是时间（日历的颜色）或全天的小竖条，再是灰色的标题；字号 13，行距 16（照 quickfind-lists-311.png 量，
// 那张图 1px = 1pt）。

import ErrandCommands
import ErrandStore
import Foundation

/// 这次重查要显示的日历事件，以及写时间用的时区和语言。默认是空的：没接日历的列表照旧。
public struct CalendarPresentation: Sendable {
    /// 按天给：跨天的事件在覆盖到的每一天都出现一次。
    public var events: [LocalDay: [CalendarEvent]]
    public var zone: TimeZone
    public var locale: Locale
    /// 功能开没开（N65）：只有搜索里的「日历」这一页读它（今天／计划照旧不读）。
    public var isEnabled: Bool

    public init(events: [LocalDay: [CalendarEvent]] = [:], zone: TimeZone = .current, locale: Locale = .current,
                isEnabled: Bool = true) {
        self.events = events
        self.zone = zone
        self.locale = locale
        self.isEnabled = isEnabled
    }
}

extension TaskListModel {
    /// 灰底块里这一行的位置：决定圆角画在哪两头。计划里的事件没有块（nil）。
    public enum EventBlock: Equatable, Sendable { case single, first, middle, last }
}

enum CalendarRows {
    /// 这一天的一段事件行。`block`：画不画浅灰底（今天、明天、某一天画，计划不画）。
    static func rows(_ events: [CalendarEvent], on day: LocalDay, section: TaskSection.Kind,
                     block: Bool, _ p: CalendarPresentation) -> [TaskListModel.Row] {
        let list = CalendarDay.events(events, on: day, in: p.zone)
        guard !list.isEmpty else { return [] }
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        formatter.timeZone = p.zone
        formatter.locale = p.locale
        return list.enumerated().map { index, event in
            var row = TaskListModel.Row(id: "event:\(event.id):\(day)", title: event.title)
            row.kind = .event
            row.section = section
            row.event = event
            row.eventColor = event.color
            let starts = CalendarDay.startsOn(event, day, in: p.zone)
            // 全天，以及跨天事件的后面几天：不写时间，画日历颜色的小竖条。
            let timed = !event.isAllDay && starts
            row.eventTime = timed ? formatter.string(from: event.start) : nil
            let lead = timed ? row.eventTime! : L10n[event.isAllDay ? "calendar.all_day" : "calendar.continues"]
            row.eventSpoken = L10n.format("calendar.event.spoken", lead, event.title,
                                          L10n.format("calendar.from_calendar", event.calendarTitle))
            if block {
                row.eventBlock = list.count == 1 ? .single : (index == 0 ? .first : (index == list.count - 1 ? .last : .middle))
            }
            row.eventEndsGroup = index == list.count - 1
            return row
        }
    }
}