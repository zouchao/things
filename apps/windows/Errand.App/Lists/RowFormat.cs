// 行上的文字。规则（今天到期、已过期…）在这里集中，便于测试；文案按资源键查 L10n。
// 移植自 apps/macos/Sources/ErrandList/RowFormat.swift。现在只有侧边栏用到的截止日，其余随列表（W1d）移植。
using Errand.App.Store;

namespace Errand.App.Lists;

public static class RowFormat
{
    /// <param name="Text">显示的文字。</param>
    /// <param name="IsDue">今天到期或已过期：整段用红字，并且文字里写明（ui-design.md §9 第 4 条）。</param>
    public readonly record struct Deadline(string Text, bool IsDue);

    /// 侧边栏里项目的截止日能写成「还剩 N 天」的天数（L3），和计划里逐日显示的天数一样。
    public const int SidebarDaysLeftLimit = 7;

    /// 侧边栏项目行右边的截止日（L3）：今天到期红字「今天」，已过期红字「已过 N 天」，
    /// 一周内灰字「还剩 N 天」，再往后灰色的短日期「5/16」。
    public static Deadline SidebarDeadline(LocalDay day, LocalDay today) => today.DaysUntil(day) switch
    {
        < 0 and var days => new Deadline(L10n.Format("sidebar.deadline_days_ago", -days), true),
        0 => new Deadline(L10n.Text("sidebar.deadline_today"), true),
        <= SidebarDaysLeftLimit and var days => new Deadline(L10n.Format("sidebar.deadline_days_left", days), false),
        _ => new Deadline(MonthDay(day), false),
    };

    internal static string MonthDay(LocalDay day) => L10n.Format("date.month_day", day.Month, day.Day);
}
