// 日历事件在列表里的样子（N45）。事件是只读的系统数据：不入库、不能选、不能拖、不算进任何计数。
// 今天、明天、某一天的页：最上面一整块浅灰圆角底。计划：每一天标题下面、任务上面，没有灰底。
// 行里先是时间（日历的颜色）或全天的小竖条，再是灰色的标题。
// 移植自 apps/macos/Sources/ErrandList/CalendarRows.swift。
using System.Globalization;
using Errand.App.Store;

namespace Errand.App.Lists;

/// 这次重查要显示的日历事件，以及写时间用的时区和区域格式。默认是空的：没接日历的列表照旧。
/// Teams 会议也是它（Swift 的 TeamsPresentation 和它同形）。
public sealed record CalendarPresentation
{
    public static CalendarPresentation Empty { get; } = new();

    /// 按天给：跨天的事件在覆盖到的每一天都出现一次。
    public IReadOnlyDictionary<LocalDay, IReadOnlyList<CalendarEvent>> Events { get; init; } = new Dictionary<LocalDay, IReadOnlyList<CalendarEvent>>();
    /// null 是系统时区。
    public TimeZoneInfo? Zone { get; init; }
    /// null 是用户的区域格式。
    public CultureInfo? Culture { get; init; }
    /// 功能开没开（N65）：只有搜索里的「日历」「Teams」两页读它（今天／计划照旧不读）。
    public bool IsEnabled { get; init; } = true;

    internal IReadOnlyList<CalendarEvent> On(LocalDay day) => Events.GetValueOrDefault(day, []);
}

internal static class CalendarRows
{
    /// 这一天的一段事件行。`block`：画不画浅灰底（今天、明天、某一天画，计划不画）。
    public static IReadOnlyList<TaskListRow> Rows(
        IEnumerable<CalendarEvent> events, LocalDay day, TaskSectionKind section, bool block, CalendarPresentation p)
    {
        var list = CalendarDay.Events(events, day, p.Zone);
        return
        [
            .. list.Select((e, index) =>
            {
                // 全天，以及跨天事件的后面几天：不写时间，画日历颜色的小竖条。
                var time = !e.IsAllDay && CalendarDay.StartsOn(e, day, p.Zone)
                    ? TimeZoneInfo.ConvertTime(e.Start, p.Zone ?? TimeZoneInfo.Local).ToString("t", p.Culture ?? CultureInfo.CurrentCulture) : null;
                return new TaskListRow($"event:{e.Id}:{day}", e.Title)
                {
                    Kind = TaskListRowKind.Event, Section = section, Event = e, EventColor = e.Color, EventTime = time,
                    EventSpoken = L10n.Format("calendar.event.spoken", time ?? L10n.Text(e.IsAllDay ? "calendar.all_day" : "calendar.continues"),
                        e.Title, L10n.Format("calendar.from_calendar", e.CalendarTitle)),
                    EventBlock = !block ? null : list.Count == 1 ? EventBlock.Single
                        : index == 0 ? EventBlock.First : index == list.Count - 1 ? EventBlock.Last : EventBlock.Middle,
                    EventEndsGroup = index == list.Count - 1,
                };
            }),
        ];
    }
}
