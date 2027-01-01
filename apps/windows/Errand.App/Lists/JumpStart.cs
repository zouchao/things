// Jump Start（When 弹窗，D2，照 Things 3）不含界面的部分：月历的排法和键盘选择。
// 月历星期一开头；当月从今天所在的那一周开始，今天以前的格子空着（不能选），今天画成 ★；
// 月末后面一格是 `>`，翻到下个月；翻过去以后才能回来（`<`），不早于当月。
// 一列从上到下：今天、今晚、日历、某天、添加提醒、清除（已有日期时）。截止日模式只有日历和清除。
// 「添加提醒」不关弹窗（K2，Things：→ + Add Reminder → 输入时间）：同一个面板换成输入时间的那一步。
// 移植自 apps/macos/Sources/ErrandList/JumpStart.swift。
using System.Globalization;
using Errand.App.Store;

namespace Errand.App.Lists;

/// 月历的一格（Swift 的 MonthGrid.Cell）。
public closed record MonthCell
{
    public sealed record Blank : MonthCell;
    public sealed record Day(LocalDay Date) : MonthCell;
    /// 翻到下个月的 `>`。
    public sealed record Next : MonthCell;
}

public sealed record MonthGrid
{
    public LocalDay Today { get; }
    /// 显示的月份（1 号）；不早于今天所在的月。
    public LocalDay Month { get; }
    /// 一行 7 格，星期一开头。
    public ValueList<MonthCell> Cells { get; }

    public MonthGrid(LocalDay today, LocalDay? month = null)
    {
        Today = today;
        var first = (month ?? today).FirstOfMonth;
        Month = first > today.FirstOfMonth ? first : today.FirstOfMonth;
        Cells = Layout(today, Month);
    }

    public bool IsCurrentMonth => Month == Today.FirstOfMonth;
    public bool CanGoBack => !IsCurrentMonth;
    /// 能选的日子，按先后。
    public IReadOnlyList<LocalDay> Days => [.. Cells.OfType<MonthCell.Day>().Select(c => c.Date)];

    public bool IsToday(LocalDay day) => day == Today;
    public bool Contains(LocalDay day) => day >= Today && day.FirstOfMonth == Month;

    public MonthGrid Next() => new(Today, Month.AddingMonths(1));
    public MonthGrid Previous() => new(Today, Month.AddingMonths(-1));

    /// 月份名只在不是当月时显示（Things 没有年月标题栏）。
    public string? Title(CultureInfo culture) =>
        IsCurrentMonth ? null : new DateTime(Month.Year, Month.Month, 1).ToString(culture.DateTimeFormat.YearMonthPattern, culture);

    /// 星期一 … 星期日的短名称。
    public static IReadOnlyList<string> WeekdaySymbols(CultureInfo culture)
    {
        var symbols = culture.DateTimeFormat.AbbreviatedDayNames;
        return [.. symbols[1..], symbols[0]];
    }

    /// 星期一 = 0 … 星期日 = 6。
    internal static int Column(LocalDay day) => (day.Weekday + 5) % 7;

    private static ValueList<MonthCell> Layout(LocalDay today, LocalDay month)
    {
        var start = month == today.FirstOfMonth ? today : month;
        List<MonthCell> cells = [.. Enumerable.Repeat(new MonthCell.Blank(), Column(start))];
        for (var day = start; day.FirstOfMonth == month; day = day.AddingDays(1)) cells.Add(new MonthCell.Day(day));
        cells.Add(new MonthCell.Next());
        while (cells.Count % 7 != 0) cells.Add(new MonthCell.Blank());
        return cells.ToValueList();
    }
}

public enum JumpStartMode { When, Deadline }

/// 弹窗里的一行；日历算一行。
public enum JumpStartItem { Today, Evening, Calendar, Someday, AddReminder, Clear }

/// 键盘选中的是哪一行，日历里是哪一天。
public closed record JumpStartSelection
{
    public sealed record Today : JumpStartSelection;
    public sealed record Evening : JumpStartSelection;
    public sealed record Day(LocalDay Date) : JumpStartSelection;
    public sealed record Someday : JumpStartSelection;
    public sealed record AddReminder : JumpStartSelection;
    public sealed record Clear : JumpStartSelection;
}

public closed record JumpStartOutcome
{
    public sealed record When(Store.When Value) : JumpStartOutcome;
    public sealed record Deadline(LocalDay? Day) : JumpStartOutcome;
    /// 留在弹窗里，换成输入时间（输入框里打「3pm」设日期 + 提醒）。
    public sealed record AddReminder : JumpStartOutcome;
}

public sealed class JumpStartModel
{
    public JumpStartMode Mode { get; }
    public IReadOnlyList<JumpStartItem> Items => items;
    public MonthGrid Grid { get; private set; }
    public JumpStartSelection Selection { get; private set; }

    private readonly List<JumpStartItem> items;

    /// `hasDate`：选中项已有计划日期（或截止日期），多一行「清除」。`offersReminder`：有「添加提醒」（笔记没有，N31）。
    public JumpStartModel(JumpStartMode mode, LocalDay today, bool hasDate, bool offersReminder = true)
    {
        Mode = mode;
        items = mode == JumpStartMode.When
            ? [JumpStartItem.Today, JumpStartItem.Evening, JumpStartItem.Calendar, JumpStartItem.Someday, JumpStartItem.AddReminder]
            : [JumpStartItem.Calendar];
        if (!offersReminder) items.Remove(JumpStartItem.AddReminder);
        if (hasDate) items.Add(JumpStartItem.Clear);
        Grid = new MonthGrid(today);
        Selection = mode == JumpStartMode.When ? new JumpStartSelection.Today() : new JumpStartSelection.Day(today);
    }

    public LocalDay Today => Grid.Today;

    public void Select(JumpStartSelection selection)
    {
        if (selection is JumpStartSelection.Day(var day))
        {
            if (day < Today) return;
            if (!Grid.Contains(day)) Grid = new MonthGrid(Today, day);
        }
        Selection = selection;
    }

    public void MoveDown() => MoveRow(1);
    public void MoveUp() => MoveRow(-1);
    public void MoveLeft() => MoveDay(-1);
    public void MoveRight() => MoveDay(1);

    public void ShowNextMonth() => ChangeMonth(Grid.Next());
    public void ShowPreviousMonth() => ChangeMonth(Grid.Previous());

    public JumpStartOutcome Outcome(JumpStartSelection selection) => selection switch
    {
        JumpStartSelection.Today => new JumpStartOutcome.When(new When.On(Today)),
        JumpStartSelection.Evening => new JumpStartOutcome.When(new When.On(Today, Evening: true)),
        JumpStartSelection.Day(var day) when Mode == JumpStartMode.When => new JumpStartOutcome.When(new When.On(day)),
        JumpStartSelection.Day(var day) => new JumpStartOutcome.Deadline(day),
        JumpStartSelection.Someday => new JumpStartOutcome.When(new When.Someday()),
        JumpStartSelection.AddReminder => new JumpStartOutcome.AddReminder(),
        JumpStartSelection.Clear when Mode == JumpStartMode.When => new JumpStartOutcome.When(new When.Anytime()),
        JumpStartSelection.Clear => new JumpStartOutcome.Deadline(null),
    };

    private JumpStartItem Item => Selection switch
    {
        JumpStartSelection.Today => JumpStartItem.Today,
        JumpStartSelection.Evening => JumpStartItem.Evening,
        JumpStartSelection.Day => JumpStartItem.Calendar,
        JumpStartSelection.Someday => JumpStartItem.Someday,
        JumpStartSelection.AddReminder => JumpStartItem.AddReminder,
        JumpStartSelection.Clear => JumpStartItem.Clear,
    };

    /// ↑↓：日历里按周走，走出日历就到上一行 / 下一行。
    private void MoveRow(int offset)
    {
        if (Selection is JumpStartSelection.Day(var day) && Grid.Contains(day.AddingDays(7 * offset)))
            Selection = new JumpStartSelection.Day(day.AddingDays(7 * offset));
        else
            Step(offset);
    }

    /// 移到上一行 / 下一行；进日历时从上面进选第一天，从下面进选最后一天。
    private void Step(int offset)
    {
        var next = items.IndexOf(Item) + offset;
        if (next < 0 || next >= Items.Count) return;
        Selection = Items[next] switch
        {
            JumpStartItem.Today => new JumpStartSelection.Today(),
            JumpStartItem.Evening => new JumpStartSelection.Evening(),
            JumpStartItem.Calendar => new JumpStartSelection.Day(offset > 0 ? Grid.Days[0] : Grid.Days[^1]),
            JumpStartItem.Someday => new JumpStartSelection.Someday(),
            JumpStartItem.AddReminder => new JumpStartSelection.AddReminder(),
            JumpStartItem.Clear => new JumpStartSelection.Clear(),
        };
    }

    /// ←→ 按天走，能跨月（日历跟着翻），不早于今天。
    private void MoveDay(int offset)
    {
        if (Selection is JumpStartSelection.Day(var day)) Select(new JumpStartSelection.Day(day.AddingDays(offset)));
    }

    private void ChangeMonth(MonthGrid next)
    {
        Grid = next;
        if (Selection is JumpStartSelection.Day) Selection = new JumpStartSelection.Day(Grid.Days[0]);
    }
}
