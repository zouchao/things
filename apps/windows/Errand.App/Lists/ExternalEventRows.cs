// 搜索里 Teams／日历两页的行（N65）。会议和事件都是只读的外部数据：不入库、不能选、不能拖、不算进任何计数。
// 形状照 JiraRows：整页都是外部数据（核心不服务这两个视图键），行全从这里来。
//
// 排法照**计划页**的事件分组：每一天的日标题下面接那天的事件行，**没有**灰底块（今天页才有块）。
// 只列有事件的那几天——这是搜索里的一页，不是看一周日程，空的日子不占一屏标题。
// 窗口＝ExternalEventWindow（昨天到往后八天）。页内筛选按标题过滤，折叠和快速查找共用 TextMatch。
// 移植自 apps/macos/Sources/ErrandList/ExternalEventRows.swift。
using Errand.App.Commands;
using Errand.App.Store;

namespace Errand.App.Lists;

internal static class ExternalEventRows
{
    /// 一页外部事件。`key` 是资源键前缀（teams / calendar）：空态、未启用、无匹配三行文案都按它取。
    public static IReadOnlyList<TaskListRow> Rows(CalendarPresentation p, ViewID view, LocalDay today, string key, string filter)
    {
        if (!p.IsEnabled) return [TaskListRow.ForNotice($"{key}:disabled", L10n.Text($"{key}.disabled"))];
        var needle = TextMatch.Fold(filter);
        List<TaskListRow> rows = [];
        foreach (var day in ExternalEventWindow.Days(today))
        {
            TaskSectionKind section = new TaskSectionKind.Day(day);
            // 已取消／已拒绝的照旧不显示，排序也照 CalendarDay（全天与跨天续日在前）。
            var events = CalendarRows.Rows(p.On(day).Where(e => needle.Length == 0 || TextMatch.Matches(e.Title, needle)), day, section, block: false, p);
            if (events.Count > 0) rows.AddRange([TaskListRow.ForHeader(section, today, view), .. events]);
        }
        if (rows.Count > 0) return rows;
        return needle.Length == 0
            ? [TaskListRow.ForNotice($"{key}:empty", L10n.Text($"{key}.empty"))]
            : [TaskListRow.ForNotice($"{key}:no_matches", L10n.Format("external.no_matches", filter))];
    }
}
