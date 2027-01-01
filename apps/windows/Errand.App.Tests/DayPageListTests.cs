// N34：明天和某一天的页是一张平的列表（项目名在标题下面，没有分组），能手动排序；重复的下一期没有对应的任务，不能拖。
// 「笔记」页像随时那样按领域、项目分组。译自 apps/macos/Tests/ErrandListTests/DayPageListTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class DayPageListTests
{
    public DayPageListTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 30);
    private readonly CoreTaskStore store = InMemory(D);

    private ListHarness Open(ViewID view) => new(store, view);

    [Fact]
    public void TheTitleOfADayPageIsItsWeekdayAndDate()
    {
        Localizer zh = new(["zh-Hans"]), en = new(["en"]);
        var day = V.Day(new(2027, 1, 1));
        Assert.Equal("Friday, Jan 1", RowFormat.ListTitle(day, D, en));
        Assert.Equal("1月1日 周五", RowFormat.ListTitle(day, D, zh));
        // 一年以后的同一天要写年份才分得清。
        LocalDay far = new(2027, 12, 30);
        Assert.Equal("Wednesday, Dec 29", RowFormat.ListTitle(V.Day(far.AddingDays(-1)), D, en));
        Assert.Equal("Thursday, Dec 30, 2027", RowFormat.ListTitle(V.Day(far), D, en));
        Assert.Equal("2027年12月30日 周四", RowFormat.ListTitle(V.Day(far), D, zh));
        Assert.Equal("明天", RowFormat.ListTitle(V.Tomorrow, D, zh));
        Assert.Equal("笔记", RowFormat.ListTitle(V.Notes, D, zh));
        Assert.Equal("Notes", RowFormat.ListTitle(V.Notes, D, en));
    }

    /// 读屏念的列表名和大标题一样。
    [Fact]
    public void TheListIsLabelledWithItsTitle()
    {
        var c = Open(V.Today).C;
        foreach (var (view, title) in new[] { (V.Tomorrow, "明天"), (V.Day(D.AddingDays(2)), "1月1日 周五"), (V.Notes, "笔记"),
                     (V.Deadlines, "有截止日期"), (V.AllProjects, "所有项目"), (V.Upcoming, "计划") })
        {
            Assert.Equal(title, c.Title(view));
        }
    }

    [Fact]
    public void RowsNameTheirProjectAndHaveNoHeaders()
    {
        store.SetWhen([store.Create("收拾行李", V.Project(store.CreateProject("旅行")))], On(D.AddingDays(1)));
        var row = Assert.Single(Open(V.Tomorrow).Model.Rows);
        Assert.Equal(TaskListRowKind.Task, row.Kind);
        Assert.Equal("旅行", row.ContainerTitle);
        Assert.Null(row.DateChip);
    }

    [Fact]
    public void TheNextOccurrenceCannotBeDraggedButToDosCan()
    {
        store.SetRepeat(store.Create("浇花", V.Anytime), new RepeatSetting(RepeatMode.Schedule, "FREQ=DAILY"));
        var a = store.Create("a", V.Tomorrow);
        store.Create("b", V.Tomorrow);
        var list = Open(V.Tomorrow);
        Assert.False(list.C.AcceptsReorder([list.Model.Rows[^1].Id], 0));
        Assert.True(list.C.AcceptsReorder([a], 2));
        list.C.SelectIds([a]);
        list.C.NudgeSelection(1);
        Assert.Equal(["b", "a", "浇花"], list.Titles);
        Assert.Equal(["b", "a"], store.Titles(V.Upcoming).Take(2));
    }

    [Fact]
    public void NotesAreGroupedLikeAnytimeAndTheirRowsDoNotRepeatTheProject()
    {
        var p = store.CreateProject("发布");
        store.CreateNote("想法", "", V.Anytime, null);
        store.SetWhen([store.CreateNote("清单", "", V.Project(p), null)], On(D.AddingDays(2)));
        var list = Open(V.Notes);
        Assert.Equal(["想法", "#发布", "清单"], list.Titles);
        Assert.Null(list.Model.Rows[^1].ContainerTitle);
        Assert.Equal("周五", list.Model.Rows[^1].DateChip);
    }

    /// 笔记和某一天的页没有自己的通知键：别处的提交也要让开着的页重查。
    [Fact]
    public void OpenPagesFollowChangesMadeElsewhere()
    {
        var friday = D.AddingDays(2);
        ListHarness day = Open(V.Day(friday)), tomorrow = Open(V.Tomorrow), notes = Open(V.Notes);
        var a = store.Create("a", V.Inbox);
        store.SetWhen([a], On(friday));
        Assert.Equal([a], day.RowIds);
        store.SetWhen([a], On(D.AddingDays(1)));
        Assert.Empty(day.RowIds);
        Assert.Equal([a], tomorrow.RowIds);
        Assert.Equal([store.CreateNote("n", "", V.Someday, null)], notes.RowIds);
    }

    /// 那一天到了：页告诉窗口（窗口换到今天），不留在一张空的旧日期上。
    [Fact]
    public void ADayPageSaysWhenItsDayHasCome()
    {
        store.Notify(SystemEvent.Launch);
        var c = Open(V.Day(D.AddingDays(2))).C;
        var came = 0;
        c.OnDayCame = () => came++;
        store.SetToday(D.AddingDays(1));
        store.Notify(SystemEvent.Tick);
        Assert.Equal(0, came);
        store.SetToday(D.AddingDays(2));
        store.Notify(SystemEvent.Tick);
        Assert.Equal(1, came);
    }
}
