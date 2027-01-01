// 行与分组标题上的文字。规则（今天到期、已过期、明天、按月）在这里集中，便于测试；文案按资源键查 L10n。
// 移植自 apps/macos/Sources/ErrandList/RowFormat.swift。
using Errand.App.Commands;
using Errand.App.Store;

namespace Errand.App.Lists;

public static class RowFormat
{
    /// <param name="Text">显示的文字。</param>
    /// <param name="IsDue">今天到期或已过期：整段用红字，并且文字里写明（ui-design.md §9 第 4 条）。</param>
    public readonly record struct Deadline(string Text, bool IsDue);

    /// 1 = 周日 … 7 = 周六。
    private static string Weekday(LocalDay day) => L10n.Text($"date.weekday.{day.Weekday}");

    /// 星期全称的资源键（「周一」「Monday」）。
    private static string LongWeekdayKey(LocalDay day) => $"repeat.weekday.{RepeatWeekday.From(day).Code}";

    public static Deadline DeadlineText(LocalDay day, LocalDay today)
    {
        if (day < today) return new(L10n.Format("deadline.overdue", MonthDay(day)), true);
        if (day == today) return new(L10n.Text("deadline.today"), true);
        return new(day <= today.AddingDays(6) ? Weekday(day) : MonthDay(day), false);
    }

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

    /// 「有截止日期」（N17）行右边：到期、过期红字（「今天」「已过期 2 天」），其余灰字「还剩 N 天」，
    /// 和卡片截止日那一行后面的说法一样。
    public static Deadline DeadlineCountdown(LocalDay day, LocalDay today)
    {
        var days = today.DaysUntil(day);
        return new(days == 0 ? L10n.Text("sidebar.deadline_today") : DaysLeft(day, today), days <= 0);
    }

    /// 标题都是普通粗体小字的列表（`PlainTitle`）：「有截止日期」（N17）、「已归档项目」（N34）、日志（N34c）。
    /// 计划里的日子、月份是大号的。
    public static bool HasPlainTitles(ViewID? view) => view is ViewID.Deadlines or ViewID.LoggedProjects or ViewID.Logbook;

    /// 这些列表的分组标题（「Today」「Tomorrow」「April」）：已过期、今天、明天，再往后一周内写星期（「Monday」），
    /// 然后今年的月份写月名，别的年份写「2027年4月」，12 个月以后写年份。
    public static string PlainTitle(TaskSectionKind section, LocalDay today) => section switch
    {
        TaskSectionKind.Overdue => L10n.Text("section.overdue"),
        TaskSectionKind.Day(var day) when day == today => L10n.Text("section.today"),
        TaskSectionKind.Day(var day) when day > today.AddingDays(1) => L10n.Text(LongWeekdayKey(day)),
        TaskSectionKind.Month(var first) when first.Year == today.Year => L10n.Text($"repeat.month_name.{first.Month}"),
        TaskSectionKind.Month(var first) => L10n.Format("section.month_year", L10n.Text($"repeat.month_name.{first.Month}"), first.Year),
        TaskSectionKind.Year(var first) => L10n.Format("date.year", first.Year),
        _ => Title(section, today),
    };

    /// 列表自己的名字：窗口的大标题、读屏都用它。某一天的页（N34）是那一天，「Friday, Jan 1」「1月1日 周五」；
    /// 一年以后的写上年份。项目、领域、标签的名字在库里，这里只是种类（「项目」）。
    public static string ListTitle(ViewID view, LocalDay today, Localizer? localizer = null)
    {
        localizer ??= L10n.Current;
        return view switch
        {
            ViewID.Day(var day) => DateSuggestionText.LongDate(
                day, day < today.AddingMonths(12) ? "day_page.title" : "day_page.title_with_year", LongWeekdayKey(day), localizer),
            ViewID.Tomorrow or ViewID.Deadlines or ViewID.Repeating or ViewID.AllProjects or ViewID.LoggedProjects or ViewID.Notes =>
                localizer[$"jump.{view}"],
            // 特殊列表（N44）：Things 只说「a special list」，没给名字，这个名字是 Errand 自己的。
            ViewID.Items => localizer["view.items"],
            _ => localizer[$"view.{view.ToString().Split(':')[0]}"],
        };
    }

    public static string Title(TaskSectionKind section, LocalDay today) => section switch
    {
        TaskSectionKind.Plain => "",
        TaskSectionKind.Evening => L10n.Text("section.evening"),
        TaskSectionKind.Day(var day) when day == today.AddingDays(1) => L10n.Text("section.tomorrow"),
        TaskSectionKind.Day(var day) => $"{MonthDay(day)} {Weekday(day)}",
        TaskSectionKind.Year(var first) => L10n.Format("date.year", first.Year),
        TaskSectionKind.Overdue => L10n.Text("section.overdue"),
        TaskSectionKind.Month(var first) when first.Year == today.Year => L10n.Format("date.month", first.Month),
        TaskSectionKind.Month(var first) => L10n.Format("date.year_month", first.Year, first.Month),
        TaskSectionKind.ClosedOn(var day) => L10n.Text(day == today ? "section.today" : "section.yesterday"),
        TaskSectionKind.Heading(_, var title) => title,
        TaskSectionKind.Container(_, _, var title) => title,
        TaskSectionKind.EveningGroup(_, _, var title) => title,
        TaskSectionKind.Paused => L10n.Text("section.paused"),
        // 领域页（N8）：和侧边栏的列表同名（Things 截图里就是「Upcoming」）。
        TaskSectionKind.Upcoming => L10n.Text("view.upcoming"),
        TaskSectionKind.Someday => L10n.Text("view.someday"),
        TaskSectionKind.Later or TaskSectionKind.Logged or TaskSectionKind.ActiveProjects => "",
    };

    /// 计划里某一天的标题（Things 的「19 Tomorrow」「20 Thursday」）：大号日子数字和后面的灰字。明天写「明天」，其余写星期。
    public static (string Number, string Detail) DayHeader(LocalDay day, LocalDay today) =>
        ($"{day.Day}", day == today.AddingDays(1) ? L10n.Text("section.tomorrow") : Weekday(day));

    /// 分组标题给读屏的说法：「12月20日，周日，没有任务」「明天，12月19日，2 项」「罗马度假，项目，3 项」。
    /// `drawn`：画出来的标题。
    public static string SpokenHeader(TaskSectionKind section, string drawn, LocalDay today, int count)
    {
        var name = section switch
        {
            TaskSectionKind.Day(var day) when day == today.AddingDays(1) => SpokenPair(L10n.Text("section.tomorrow"), MonthDay(day)),
            TaskSectionKind.Day(var day) => SpokenPair(MonthDay(day), Weekday(day)),
            TaskSectionKind.Container(var kind, _, var title) => SpokenPair(title, SpokenKind(kind)),
            TaskSectionKind.EveningGroup(var kind, _, var title) => SpokenPair(title, SpokenKind(kind)),
            _ => drawn,
        };
        return SpokenPair(name, count == 0 ? L10n.Text("section.empty") : L10n.Format("section.count", count));
    }

    private static string SpokenPair(string a, string b) => L10n.Format("section.spoken_pair", a, b);
    private static string SpokenKind(ContainerKind kind) => L10n.Text(kind == ContainerKind.Area ? "section.area" : "section.project");

    /// 标题前的日期块（Things：「Thu」「Sep 2」）：一周内（明天起 6 天）写星期，今天写「今天」，其余（含已经过去的日子）月日。
    public static string DateChip(LocalDay day, LocalDay today)
    {
        if (day == today) return L10n.Text("section.today");
        return day > today && day <= today.AddingDays(6) ? Weekday(day) : MonthDay(day);
    }

    /// 日志、已归档项目里标题前的蓝字（N34c，Things 的「today」「Aug 13」「04/30/2024」）：今天、月日，别的年份写全。
    public static string ClosedDate(LocalDay day, LocalDay today)
    {
        if (day == today) return L10n.Text("sidebar.deadline_today");
        return day.Year == today.Year ? DateSuggestionText.LongDate(day, "row.closed_date") : DeadlineDate(day);
    }

    internal static string MonthDay(LocalDay day) => L10n.Format("date.month_day", day.Month, day.Day);

    /// 卡片日期行上的日期：「周二 11月11日」（Things 的「Tue, Nov 11」）。
    public static string CardDate(LocalDay day) => L10n.Format("card.date", Weekday(day), day.Month, day.Day);

    /// 卡片截止日期行里的日期：「2026年1月19日」（Things「Deadline: Jan 19, 2026」）。
    public static string DeadlineDate(LocalDay day) => DateSuggestionText.LongDate(day, "card.deadline_date");

    /// 卡片截止日那一行后面的灰字：「还剩 17 天」「今天到期」「已过期 2 天」。
    public static string DaysLeft(LocalDay deadline, LocalDay today) => today.DaysUntil(deadline) switch
    {
        < 0 and var days => L10n.Format("card.days_overdue", -days),
        0 => L10n.Text("card.due_today"),
        1 => L10n.Text("card.day_left"),
        var days => L10n.Format("card.days_left", days),
    };
}
