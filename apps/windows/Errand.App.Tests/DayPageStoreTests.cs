using System.Globalization;
using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// N34：明天、任意一天的页和「笔记」。成员和顺序由核心给（core/errand-core/tests/day_pages.rs），这里看界面这一侧：
/// 视图键、新建和排序送对了列表、通知让开着的明天重查、快速查找的日期。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/DayPageStoreTests.swift。
public class DayPageStoreTests
{
    /// 2026-12-30，周三：明天是年底，后天是元旦。
    private static readonly LocalDay D = new(2026, 12, 30), NewYear = D.AddingDays(2);
    private static readonly RepeatSetting Daily = new(RepeatMode.Schedule, "FREQ=DAILY");

    [Fact]
    public void TheKeysRoundTripAndSayWhatEachPageAllows()
    {
        foreach (var (view, key) in new[] { (V.Tomorrow, "tomorrow"), (V.Day(NewYear), "day:2027-01-01"), (V.Notes, "notes") })
        {
            Assert.Equal(key, view.ToString());
            Assert.Equal(view, ViewID.Parse(key));
            Assert.Null(MoveDestination.From(view)); // 不在侧边栏里，没有东西会拖到它上面
        }
        Assert.Null(ViewID.Parse("day:soon"));
        foreach (var view in new[] { V.Tomorrow, V.Day(NewYear) })
        {
            Assert.True(view.AllowsCreate);
            Assert.True(view.AllowsManualOrder);
        }
        Assert.False(V.Notes.AllowsCreate);
        Assert.False(V.Notes.AllowsManualOrder);
    }

    [Fact]
    public void TomorrowAndADayShowWhatUpcomingShowsUnderThatDay()
    {
        using var store = InMemory(D);
        var trip = store.CreateProject("旅行");
        var pack = store.Create("收拾行李", V.Project(trip));
        var call = store.Create("打电话", V.Anytime);
        var water = store.Create("浇花", V.Anytime);
        store.SetWhen([pack], On(D.AddingDays(1)));
        store.SetWhen([call], On(NewYear));
        store.SetRepeat(water, Daily);
        foreach (var (view, day) in new[] { (V.Tomorrow, D.AddingDays(1)), (V.Day(NewYear), NewYear) })
        {
            var page = store.Query(view);
            var group = Assert.Single(store.Query(V.Upcoming).Sections, s => s.Kind == new TaskSectionKind.Day(day));
            Assert.Equal(view, page.View);
            Assert.Equal([Plain], page.Sections.Select(s => s.Kind));
            Assert.Equal(group.Rows.Select(r => r.Id), page.Rows.Select(r => r.Id));
            Assert.True(page.Rows.Last().RepeatBadge?.IsForecast); // 下一期的浇花
        }
        Assert.Equal("旅行", store.Query(V.Tomorrow).Rows.First().ContainerTitle);
    }

    [Fact]
    public void ANewToDoGetsTheDateAndGoesBelowTheSelectedRow()
    {
        using var store = InMemory(D);
        var a = store.Create("a", V.Tomorrow);
        store.Create("b", V.Tomorrow);
        store.Create("c", V.Tomorrow, after: a);
        Assert.Equal(["a", "c", "b"], store.Titles(V.Tomorrow));
        Assert.Equal(On(D.AddingDays(1)), store.Task(a).When);
        var n = store.CreateNote("笔记", "", V.Day(NewYear), null);
        Assert.Equal(On(NewYear), store.Task(n).When);
        Assert.True(store.Task(n).IsNote);
        AssertFails("invalid_argument", () => store.Create("x", V.Notes));
    }

    /// 预测行没有对应的任务，不能当邻居：在它下面新建、放在它旁边都落在真实的行最后。
    [Fact]
    public void ForecastRowsAreNotNeighbours()
    {
        using var store = InMemory(D);
        store.SetRepeat(store.Create("浇花", V.Anytime), Daily);
        var a = store.Create("a", V.Tomorrow);
        var b = store.Create("b", V.Tomorrow);
        var forecast = store.Ids(V.Tomorrow).Last();
        store.Create("c", V.Tomorrow, after: forecast);
        Assert.Equal(["a", "b", "c", "浇花"], store.Titles(V.Tomorrow));
        store.Move([a], V.Tomorrow, Plain, after: forecast, before: null);
        Assert.Equal(["b", "c", "a", "浇花"], store.Titles(V.Tomorrow));
        store.Move([b], V.Tomorrow, Plain, after: a, before: forecast);
        Assert.Equal(["c", "a", "b", "浇花"], store.Titles(V.Tomorrow));
    }

    /// 粘贴：每一行新建一项，都在这一天，按粘贴的顺序接在选中的行（或最后）下面。
    [Fact]
    public void PastingMakesToDosOnThatDay()
    {
        using var store = InMemory(D);
        store.SetRepeat(store.Create("浇花", V.Anytime), Daily);
        var a = store.Create("a", V.Tomorrow);
        store.Create("b", V.Tomorrow);
        Assert.Equal(2, store.Paste("一\n二", V.Tomorrow, a).Count);
        Assert.Equal(["a", "一", "二", "b", "浇花"], store.Titles(V.Tomorrow));
        store.Paste("三", V.Tomorrow, store.Ids(V.Tomorrow).Last());
        Assert.Equal(["a", "一", "二", "b", "三", "浇花"], store.Titles(V.Tomorrow));
        Assert.Single(store.Paste("四", V.Day(NewYear), null));
        Assert.Equal(["四", "浇花"], store.Titles(V.Day(NewYear)));
    }

    [Fact]
    public void ReorderingADayAlsoReordersUpcomingAndADropFromElsewhereIsRedated()
    {
        using var store = InMemory(D);
        var a = store.Create("a", V.Day(NewYear));
        var b = store.Create("b", V.Day(NewYear));
        store.Move([b], V.Day(NewYear), Plain, after: null, before: a);
        Assert.Equal(["b", "a"], store.Titles(V.Day(NewYear)));
        Assert.Equal(["b", "a"], store.Titles(V.Upcoming));
        var other = store.Create("别处的", V.Inbox);
        store.Move([other], V.Day(NewYear), Plain, after: b, before: a);
        Assert.Equal(["b", "别处的", "a"], store.Titles(V.Day(NewYear)));
        Assert.Equal(On(NewYear), store.Task(other).When);
        store.Undo();
        Assert.Equal(["别处的"], store.Titles(V.Inbox)); // 一步撤销
    }

    [Fact]
    public void TomorrowIsNotifiedWithUpcomingAndMovesOnAtMidnight()
    {
        using var store = InMemory(D);
        store.Notify(SystemEvent.Launch);
        var a = store.Create("年底", V.Tomorrow);
        var b = store.Create("元旦", V.Day(NewYear));
        Assert.Equal([a], store.Ids(V.Tomorrow));
        var changes = store.Changes();
        store.SetToday(D.AddingDays(1));
        store.Notify(SystemEvent.Tick);
        Assert.Contains(V.Tomorrow, changes.SelectMany(c => c.Views));
        Assert.Equal([b], store.Ids(V.Tomorrow));
        Assert.Equal([a], store.Ids(V.Today));
    }

    [Fact]
    public void NotesListsEveryNoteUnderItsProjectOrArea()
    {
        using var store = InMemory(D);
        var work = store.CreateArea("工作");
        var p = store.CreateProject("发布", work);
        store.CreateNote("想法", "", V.Anytime, null);
        store.CreateNote("发布的笔记", "", V.Project(p), null);
        store.SetWhen([store.CreateNote("以后看", "", V.Area(work), null)], new When.Someday());
        store.Create("任务", V.Anytime);
        Assert.Equal(
            [Plain, new TaskSectionKind.Container(ContainerKind.Area, work, "工作"), new TaskSectionKind.Container(ContainerKind.Project, p, "发布")],
            store.Kinds(V.Notes));
        Assert.Equal([["想法"], ["以后看"], ["发布的笔记"]], store.TitlesBySection(V.Notes));
    }

    [Fact]
    public void ThePagesHaveATagFilter()
    {
        using var store = InMemory(D);
        var a = store.Create("a", V.Tomorrow);
        store.Create("b", V.Tomorrow);
        var n = store.CreateNote("n", "", V.Anytime, null);
        var tag = store.CreateTag("急", [a, n]);
        foreach (var (view, id) in new[] { (V.Tomorrow, a), (V.Notes, n) })
        {
            Assert.Equal([tag], store.Page(view, new ListFilter()).Tags);
            Assert.Equal([id], store.Page(view, new ListFilter { Tags = [tag] }).Result.Rows.Select(r => r.Id));
        }
    }

    /// 快速查找里输入的日期：今天、明天是它们自己的列表，过去的日子和不是日期的字没有。
    [Fact]
    public void TypedDatesOpenTheirPage()
    {
        using var culture = new CultureScope("en-US");
        using var store = InMemory(D);
        foreach (var (text, view) in new (string, ViewID?)[]
                 {
                     ("今天", V.Today), ("12/30", V.Today), ("明天", V.Tomorrow), ("12/31", V.Tomorrow), ("tomorrow", V.Tomorrow),
                     ("in 3 days", V.Day(D.AddingDays(3))), ("周五", V.Day(NewYear)), ("2027-01-01", V.Day(NewYear)),
                     ("2026-12-01", null), ("买菜", null), ("12", null), ("", null),
                 })
            Assert.Equal((text, view), (text, store.DayPage(text)));
        var friday = Assert.IsType<ViewID.Day>(store.DayPage("next friday")).Date;
        Assert.Equal(6, friday.Weekday);
        Assert.True(friday >= NewYear);
    }

    /// 日月的先后跟着用户的短日期格式（Mac 用 DateFormatter 的模板）：三个入口都认。
    [Theory]
    [InlineData("en-US", null, "2027-10-03")] // M/d/yyyy
    [InlineData("zh-CN", null, "2027-10-03")] // yyyy/M/d
    [InlineData("en-GB", null, "2027-03-10")] // dd/MM/yyyy
    [InlineData("de-DE", null, "2027-03-10")] // dd.MM.yyyy
    // 在系统里改过的以改过的为准，不看是哪个区域。
    [InlineData("en-US", "dd-MMM-yy", "2027-03-10")]
    [InlineData("en-GB", "yyyy-MM-dd", "2027-10-03")]
    [InlineData("en-US", "ddd, M/d/yyyy", "2027-10-03")] // 星期不是日
    public void ANumericDateFollowsTheUsersShortDate(string culture, string? shortDate, string day)
    {
        using var scope = new CultureScope(culture, shortDate);
        using var store = InMemory(D);
        var expected = LocalDay.Parse(day)!.Value;
        Assert.Equal(V.Day(expected), store.DayPage("10/3"));
        Assert.Equal(expected, store.DateCandidates("10-3", deadline: false)[0].Day);
        Assert.Equal(expected, store.DateCandidates("10-3", deadline: true)[0].Day);
    }

    /// 界面语言不影响日月先后：中文界面、英国区域还是日在前。
    [Fact]
    public void TheInterfaceLanguageDoesNotChangeTheDayMonthOrder()
    {
        using var scope = new CultureScope("en-GB");
        var previous = CultureInfo.CurrentUICulture;
        CultureInfo.CurrentUICulture = new CultureInfo("zh-CN");
        try
        {
            using var store = InMemory(D);
            Assert.Equal(V.Day(new LocalDay(2027, 3, 10)), store.DayPage("10/3"));
        }
        finally
        {
            CultureInfo.CurrentUICulture = previous;
        }
    }

    /// 用户中途改了区域格式，下一次解析就用新的。
    [Fact]
    public void TheShortDateIsReadOnEveryCall()
    {
        using var store = InMemory(D);
        using (new CultureScope("en-GB")) Assert.Equal(V.Day(new LocalDay(2027, 3, 10)), store.DayPage("10/3"));
        using (new CultureScope("en-US")) Assert.Equal(V.Day(new LocalDay(2027, 10, 3)), store.DayPage("10/3"));
    }

    [Theory]
    [InlineData("d/M/yyyy", true)]
    [InlineData("M/d/yyyy", false)]
    [InlineData("yyyy/M/d", false)]
    [InlineData("dddd, d MMMM yyyy", true)]
    [InlineData("dddd M.d", false)]
    [InlineData("'d' M-d", false)]
    [InlineData("\"d\" M-d", false)]
    [InlineData("\\d M-d", false)]
    [InlineData("'M' d-M", true)]
    [InlineData("M/yyyy", false)]
    [InlineData("", false)]
    public void OnlyTheDayAndMonthFieldsCount(string pattern, bool dayFirst) => Assert.Equal(dayFirst, CoreTaskStore.IsDayFirst(pattern));
}
