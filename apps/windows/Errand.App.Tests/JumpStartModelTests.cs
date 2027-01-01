using System.Globalization;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// D2：Jump Start（When 弹窗）。月历按星期一开头排；当月从今天所在的那一周开始，今天以前的格子空着；
/// 只有一个 `>` 翻到下个月，翻过去以后才有 `<`。
/// 键盘：↑↓ 在 今天 → 今晚 → 日历 → 某天 → 添加提醒 → 清除 之间走，日历里 ←→ 按天、↑↓ 按周，←→ 能跨月。
/// 译自 apps/macos/Tests/ErrandListTests/JumpStartModelTests.swift。
public class JumpStartModelTests
{
    /// 2026-12-18 是星期五。
    private static readonly LocalDay Today = new(2026, 12, 18);

    private static readonly MonthCell Blank = new MonthCell.Blank(), Next = new MonthCell.Next();
    private static MonthCell Cell(int year, int month, int day) => new MonthCell.Day(new(year, month, day));

    private static readonly JumpStartSelection TodayRow = new JumpStartSelection.Today(), Evening = new JumpStartSelection.Evening(),
        Someday = new JumpStartSelection.Someday(), AddReminder = new JumpStartSelection.AddReminder(), Clear = new JumpStartSelection.Clear();
    private static JumpStartSelection Day(int year, int month, int day) => new JumpStartSelection.Day(new(year, month, day));

    private static JumpStartModel WhenModel(bool hasDate = false) => new(JumpStartMode.When, Today, hasDate);

    // 月历

    [Fact]
    public void CurrentMonthStartsAtTodaysWeekWithPastDaysBlank()
    {
        MonthGrid grid = new(Today);
        Assert.True(grid.IsCurrentMonth);
        Assert.False(grid.CanGoBack);
        // 第一行：周一 12-14 … 周四 12-17 空着，周五 ★，周六 19，周日 20。
        Assert.Equal([Blank, Blank, Blank, Blank, Cell(2026, 12, 18), Cell(2026, 12, 19), Cell(2026, 12, 20)], grid.Cells.Take(7));
        // 最后一行：28 … 31，然后是 `>`，剩下的空着。
        Assert.Equal([Cell(2026, 12, 28), Cell(2026, 12, 29), Cell(2026, 12, 30), Cell(2026, 12, 31), Next, Blank, Blank], grid.Cells.TakeLast(7));
        Assert.Equal(0, grid.Cells.Count % 7);
        Assert.Equal(Today, grid.Days[0]);
        Assert.Equal(new LocalDay(2026, 12, 31), grid.Days[^1]);
        Assert.Equal(14, grid.Days.Count);
        Assert.True(grid.IsToday(Today));
        Assert.False(grid.Contains(new(2026, 12, 17)), "yesterday is not selectable");
    }

    [Fact]
    public void NextMonthIsAFullMondayFirstMonth()
    {
        var grid = new MonthGrid(Today).Next();
        Assert.False(grid.IsCurrentMonth);
        Assert.True(grid.CanGoBack);
        Assert.Equal(new LocalDay(2027, 1, 1), grid.Month);
        // 2027-01-01 是星期五：前四格空着。
        Assert.Equal([Blank, Blank, Blank, Blank, Cell(2027, 1, 1)], grid.Cells.Take(5));
        Assert.Equal(31, grid.Days.Count);
        Assert.DoesNotContain(grid.Days, grid.IsToday);
        Assert.Single(grid.Cells, Next);
        Assert.Equal(new MonthGrid(Today), grid.Previous());
        Assert.Equal(new MonthGrid(Today), new MonthGrid(Today).Previous());
    }

    [Fact]
    public void ArrowGetsItsOwnRowWhenTheMonthEndsOnSunday()
    {
        // 2027-02-28 是星期日：`>` 放到新的一行第一格。
        MonthGrid grid = new(Today, new(2027, 2, 1));
        Assert.Equal([Next, Blank, Blank, Blank, Blank, Blank, Blank], grid.Cells.TakeLast(7));
        Assert.Equal(35, grid.Cells.Count);
    }

    [Fact]
    public void TodayOnMondayAndOnTheLastDay()
    {
        Assert.Equal(Cell(2026, 12, 14), new MonthGrid(new(2026, 12, 14)).Cells[0]);
        MonthGrid last = new(new(2026, 12, 31));
        Assert.Equal([Blank, Blank, Blank, Cell(2026, 12, 31), Next, Blank, Blank], last.Cells.Take(7));
        Assert.Equal([new LocalDay(2026, 12, 31)], last.Days);
    }

    [Fact]
    public void MonthTitleOnlyAwayFromTheCurrentMonth()
    {
        var zh = CultureInfo.GetCultureInfo("zh-Hans");
        Assert.Null(new MonthGrid(Today).Title(zh));
        Assert.Equal("2027年1月", new MonthGrid(Today).Next().Title(zh));
        Assert.Equal("January 2027", new MonthGrid(Today, new(2027, 1, 1)).Title(CultureInfo.GetCultureInfo("en")));
    }

    [Fact]
    public void WeekdaySymbolsStartOnMonday()
    {
        Assert.Equal(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"], MonthGrid.WeekdaySymbols(CultureInfo.GetCultureInfo("en")));
        var zh = MonthGrid.WeekdaySymbols(CultureInfo.GetCultureInfo("zh-Hans"));
        Assert.Equal(("周一", "周日"), (zh[0], zh[^1]));
    }

    // 键盘选择

    [Fact]
    public void WhenModeStartsOnTodayAndWalksDownTheColumn()
    {
        var m = WhenModel(hasDate: true);
        void Down(JumpStartSelection expected)
        {
            m.MoveDown();
            Assert.Equal(expected, m.Selection);
        }
        void Up(JumpStartSelection expected)
        {
            m.MoveUp();
            Assert.Equal(expected, m.Selection);
        }

        Assert.Equal(TodayRow, m.Selection);
        Up(TodayRow); // 今天上面没有了
        Down(Evening);
        Down(Day(2026, 12, 18)); // 进日历选第一天
        Down(Day(2026, 12, 25)); // 日历里 ↓ 是一周
        Down(Someday); // 过了最后一行就离开日历
        Down(AddReminder);
        Down(Clear);
        Down(Clear);
        Up(AddReminder);
        Up(Someday);
        Up(Day(2026, 12, 31)); // 从下面进日历选最后一天
        Up(Day(2026, 12, 24));
        Up(Evening); // 再往前一周就早于今天了
    }

    [Fact]
    public void ClearOnlyWhenThereIsADate()
    {
        var m = WhenModel();
        Assert.Equal(
            [JumpStartItem.Today, JumpStartItem.Evening, JumpStartItem.Calendar, JumpStartItem.Someday, JumpStartItem.AddReminder], m.Items);
        m.Select(AddReminder);
        m.MoveDown();
        Assert.Equal(AddReminder, m.Selection);
        Assert.Equal(JumpStartItem.Clear, WhenModel(hasDate: true).Items[^1]);
    }

    [Fact]
    public void LeftAndRightMoveByDayAcrossMonthEdges()
    {
        var m = WhenModel();
        m.MoveRight();
        Assert.Equal(TodayRow, m.Selection); // 不在日历里时 ←→ 不动
        m.Select(Day(2026, 12, 18));
        m.MoveLeft();
        Assert.Equal(Day(2026, 12, 18), m.Selection); // 不早于今天
        m.Select(Day(2026, 12, 31));
        m.MoveRight();
        Assert.Equal(Day(2027, 1, 1), m.Selection);
        Assert.Equal(new LocalDay(2027, 1, 1), m.Grid.Month);
        m.MoveLeft();
        Assert.Equal(Day(2026, 12, 31), m.Selection);
        Assert.True(m.Grid.IsCurrentMonth);
    }

    [Fact]
    public void UpAndDownInALaterMonthStayInsideIt()
    {
        var m = WhenModel();
        m.ShowNextMonth();
        m.Select(Day(2027, 1, 5));
        m.MoveUp();
        Assert.Equal(Evening, m.Selection);
        m.Select(Day(2027, 1, 28));
        m.MoveDown();
        Assert.Equal(Someday, m.Selection);
        m.MoveUp();
        Assert.Equal(Day(2027, 1, 31), m.Selection);
        Assert.Equal(new LocalDay(2027, 1, 1), m.Grid.Month);
    }

    [Fact]
    public void ChangingMonthMovesADaySelectionIntoTheNewMonth()
    {
        var m = WhenModel();
        m.Select(Day(2026, 12, 20));
        m.ShowNextMonth();
        Assert.Equal(Day(2027, 1, 1), m.Selection);
        m.ShowPreviousMonth();
        Assert.Equal(Day(2026, 12, 18), m.Selection);
        m.Select(Evening);
        m.ShowNextMonth();
        Assert.Equal(Evening, m.Selection); // 选中的是一行时不动
    }

    [Fact]
    public void DeadlineModeIsJustTheCalendarAndClear()
    {
        JumpStartModel m = new(JumpStartMode.Deadline, Today, hasDate: true);
        Assert.Equal([JumpStartItem.Calendar, JumpStartItem.Clear], m.Items);
        Assert.Equal(Day(2026, 12, 18), m.Selection);
        m.MoveUp();
        Assert.Equal(Day(2026, 12, 18), m.Selection);
        m.MoveDown();
        m.MoveDown();
        Assert.Equal(Clear, m.Selection);
        Assert.Equal([JumpStartItem.Calendar], new JumpStartModel(JumpStartMode.Deadline, Today, hasDate: false).Items);
    }

    [Fact]
    public void Outcomes()
    {
        static JumpStartOutcome Set(When when) => new JumpStartOutcome.When(when);
        var when = WhenModel(hasDate: true);
        Assert.Equal(Set(On(Today)), when.Outcome(TodayRow));
        Assert.Equal(Set(On(Today, evening: true)), when.Outcome(Evening));
        Assert.Equal(Set(On(new(2026, 12, 19))), when.Outcome(Day(2026, 12, 19)));
        Assert.Equal(Set(new When.Someday()), when.Outcome(Someday));
        Assert.Equal(new JumpStartOutcome.AddReminder(), when.Outcome(AddReminder)); // 同一个面板里换成输入时间
        Assert.Equal(Set(new When.Anytime()), when.Outcome(Clear)); // Things：Clear 把项送到随时
        JumpStartModel deadline = new(JumpStartMode.Deadline, Today, hasDate: true);
        Assert.Equal(new JumpStartOutcome.Deadline(Today), deadline.Outcome(Day(2026, 12, 18)));
        Assert.Equal(new JumpStartOutcome.Deadline(null), deadline.Outcome(Clear));
    }

    /// 译自 apps/macos/Tests/ErrandAppTests/ListNotesTests.swift 的 testJumpStartOffersNoReminderForNotes。
    [Fact]
    public void NotesAreOfferedNoReminder()
    {
        JumpStartModel m = new(JumpStartMode.When, Today, hasDate: true, offersReminder: false);
        Assert.DoesNotContain(JumpStartItem.AddReminder, m.Items);
        m.Select(Someday);
        m.MoveDown();
        Assert.Equal(Clear, m.Selection);
    }
}
