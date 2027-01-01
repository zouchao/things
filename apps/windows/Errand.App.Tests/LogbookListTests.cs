// N34c、N39：日志分组是今天、昨天，再往前一个月一组；很长时先显示最近的一页，最下面一行「显示更多」再显示一页；
// 有关闭的项还等在列表里时，第一组上面有「已完成项移入日志」按钮。
// 译自 apps/macos/Tests/ErrandListTests/LogbookListTests.swift 和 LogbookPagingTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class LogbookListTests
{
    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    public LogbookListTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        store.SetLogMode(LogMode.Immediate);
    }

    /// 在 `day` 那天完成（或取消）一个新任务。
    private string Close(string title, LocalDay day, ItemStatus status = ItemStatus.Completed, ViewID? view = null)
    {
        store.SetToday(day);
        var id = store.Create(title, view ?? V.Anytime);
        store.SetStatus([id], status);
        return id;
    }

    private void Library()
    {
        foreach (var (title, day) in new[] { ("年终总结", new LocalDay(2025, 12, 31)), ("交季度税", new(2026, 10, 9)),
                     ("寄明信片", new(2026, 12, 2)), ("修自行车", D.AddingDays(-1)), ("买牛奶", D) }) Close(title, day);
    }

    private ListHarness Open(ViewID? view = null) => new(store, view ?? V.Logbook);

    [Fact]
    public void TodayYesterdayAndThenMonths()
    {
        Library();
        Assert.Equal(["#今天", "买牛奶", "#昨天", "修自行车", "#12月", "寄明信片", "#10月", "交季度税", "#2025年12月", "年终总结"], Open().Titles);
        L10n.Current = new Localizer(["en"]);
        Assert.Equal(["#Today", "#Yesterday", "#December", "#October", "#December 2025"], Open().Titles.Where(t => t.StartsWith('#')));
    }

    [Fact]
    public void EveryTitleIsPlainAndEquallyTallAndSpokenAsWritten()
    {
        L10n.Current = new Localizer(["en"]);
        Library();
        Assert.True(RowFormat.HasPlainTitles(V.Logbook));
        var list = Open();
        int[] headers = [.. list.Model.Rows.Index().Where(r => r.Item.IsHeader).Select(r => r.Index)];
        foreach (var n in headers)
            Assert.Equal(L10n.Format("section.spoken_pair", list.Model.Rows[n].Title, L10n.Format("section.count", 1)), list.Spoken(n));
        Assert.Single(headers.Skip(1).Select(list.Model.HeightOfRow).Distinct());
    }

    /// 开着日志过零点：今天 → 昨天 → 月份。任务早就入了日志，跨日的通知里没有它。
    [Fact]
    public void TheOpenLogbookFollowsMidnight()
    {
        store.Notify(SystemEvent.Launch);
        Close("买牛奶", D);
        var list = Open();
        Assert.Equal(["#今天", "买牛奶"], list.Titles);
        store.SetToday(D.AddingDays(1));
        store.Notify(SystemEvent.Tick);
        Assert.Equal(["#昨天", "买牛奶"], list.Titles);
        store.SetToday(D.AddingDays(2));
        store.Notify(SystemEvent.Tick);
        Assert.Equal(["#12月", "买牛奶"], list.Titles);
    }

    [Fact]
    public void ATagFilterLeavesNoEmptySection()
    {
        Library();
        var tagged = Close("寄包裹", new(2026, 11, 5));
        store.SetToday(D);
        var page = store.Page(V.Logbook, new ListFilter { Tags = [store.CreateTag("跑腿", [tagged])] });
        Assert.Equal<TaskSectionKind>([new TaskSectionKind.Month(new(2026, 11, 1))], page.Result.Sections.Select(s => s.Kind));
        Assert.Equal([tagged], page.Result.Rows.Select(r => r.Id));
    }

    [Fact]
    public void TheClosingDateIsTodayAMonthDayOrHasTheYear()
    {
        string[] Dates() => [.. new[] { D, D.AddingDays(-1), new(2026, 1, 1), new(2025, 12, 31) }.Select(day => RowFormat.ClosedDate(day, D))];
        Assert.Equal(["今天", "12月17日", "1月1日", "2025年12月31日"], Dates());
        L10n.Current = new Localizer(["en"]);
        Assert.Equal(["today", "Dec 17", "Jan 1", "Dec 31, 2025"], Dates());
    }

    /// 日志、已归档项目的行有完成日，没有灰色日期块；`InLogbook` 让标题保持正文色、不划线（取消的照旧划线）。
    [Fact]
    public void LogbookAndLoggedProjectRowsHaveTheClosingDate()
    {
        var work = store.CreateArea("工作");
        var id = Close("交季度税", new(2026, 10, 9), view: V.Area(work));
        var dropped = Close("学织毛衣", new(2026, 10, 9), ItemStatus.Canceled);
        store.SetToday(new(2025, 12, 31));
        var project = store.CreateProject("年终总结", work);
        store.SetStatus([project], ItemStatus.Completed);
        store.SetToday(D);
        var list = Open();
        var row = list.Model.Rows[list.Row(id)];
        Assert.Equal(("10月9日", null, true, "工作"), (row.ClosedDate, row.DateChip, row.InLogbook, row.ContainerTitle));
        Assert.Equal(ItemStatus.Canceled, list.Model.Rows[list.Row(dropped)].Status);
        var logged = Open(V.LoggedProjects);
        row = logged.Model.Rows[logged.Row(project)];
        Assert.Equal(("2025年12月31日", null, true), (row.ClosedDate, row.DateChip, row.InLogbook));
    }

    /// 项目页里已归档的项同样有完成日；完成了还没归档的没有。项目完成后直接列出来。
    [Fact]
    public void LoggedItemsInAProjectHaveTheDateOnlyOnceLogged()
    {
        var p = store.CreateProject("Go 夜读");
        var id = Close("确定分享时间", D, view: V.Project(p));
        var list = Open(V.Project(p));
        list.C.Toggle(list.Model.Rows.First(r => r.Kind == TaskListRowKind.Toggle));
        string? Date(string item) => list.Model.Rows[list.Row(item)].ClosedDate;
        Assert.Equal("今天", Date(id));
        Assert.False(list.Model.Rows[list.Row(id)].InLogbook);
        store.SetLogMode(LogMode.Manual);
        var waiting = Close("写提纲", D, view: V.Project(p));
        list.C.Show(V.Project(p));
        Assert.Null(Date(waiting));
        store.SetStatus([p], ItemStatus.Completed);
        store.ArchiveCompleted();
        list.C.Show(V.Project(p));
        Assert.Equal(("今天", "今天"), (Date(id), Date(waiting)));
    }

    /// 以后某天开始的任务提前做完：归档前照旧是灰色的开始日，归档后只有完成日。
    [Fact]
    public void AnEarlyFinisherHasOneDateInFront()
    {
        store.SetLogMode(LogMode.Manual);
        var p = store.CreateProject("准备演示");
        var id = store.Create("打印讲义", V.Project(p));
        store.SetWhen([id], On(D.AddingDays(3)));
        store.SetStatus([id], ItemStatus.Completed);
        (string?, string?) Dates(ViewID view) => TaskListRow.From(store.Task(id), view, D) is var row ? (row.DateChip, row.ClosedDate) : default;
        Assert.Equal(("周一", null), Dates(V.Project(p)));
        store.ArchiveCompleted();
        Assert.Equal((null, "今天"), Dates(V.Project(p)));
        Assert.Equal((null, "今天"), Dates(V.Logbook));
    }

    [Fact]
    public void TheTrashHasNoClosingDate()
    {
        var id = Close("旧的", D);
        store.Delete([id]);
        var row = Assert.Single(Open(V.Trash).Model.TaskRows);
        Assert.Equal((id, null, false), (row.Id, row.ClosedDate, row.InLogbook));
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class LogbookPagingTests
{
    private const int Page = TaskListController.ItemsPerPage;
    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    public LogbookPagingTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        store.SetLogMode(LogMode.Immediate);
    }

    /// 在 `day` 那天完成 `count` 项。
    private IReadOnlyList<string> Log(int count, LocalDay day, string name = "事")
    {
        store.SetToday(day);
        var ids = store.Paste(string.Join("\n", Enumerable.Range(1, count).Select(i => $"{name} {i}")), V.Anytime, null);
        store.SetStatus(ids, ItemStatus.Completed);
        store.SetToday(D);
        return ids;
    }

    private ListHarness Open(ViewID? view = null) => new(store, view ?? V.Logbook);
    private string[] All() => [.. store.Ids(V.Logbook)];
    private static IEnumerable<string> Shown(ListHarness list) => list.Model.TaskRows.Select(r => r.Id);
    private static IEnumerable<string> Headers(ListHarness list) => list.Model.Rows.Where(r => r.IsHeader).Select(r => r.Title);
    private static int? Hidden(ListHarness list) => list.Model.Rows.FirstOrDefault(r => r.IsMoreItems)?.HiddenCount;
    private static int MoreRow(ListHarness list) => list.Model.Rows.Index().First(r => r.Item.IsMoreItems).Index;
    private static bool OffersLogNow(ListHarness list) => list.Model.Rows.Any(r => r.Kind == TaskListRowKind.LogNow);

    /// 整组都还没显示的分组没有标题；读屏数的是整组。
    [Fact]
    public void APageOfTheLogbookThenMoreItems()
    {
        Log(Page - 10, new(2026, 11, 5));
        Log(Page + 20, D.AddingDays(-1));
        var expected = All();
        var list = Open();
        Assert.Equal(expected.Take(Page), Shown(list));
        Assert.Equal(["昨天"], Headers(list));
        Assert.Equal("显示更多", list.Model.Rows[^1].Title);
        Assert.Equal(Page + 10, Hidden(list));
        Assert.Equal(Page + 20, list.Model.Rows[0].SectionCount);

        list.C.ShowMoreItems();
        Assert.Equal(expected.Take(2 * Page), Shown(list));
        Assert.Equal(["昨天", "11月"], Headers(list));
        Assert.Equal(10, Hidden(list));

        list.C.ShowMoreItems();
        Assert.Equal(expected, Shown(list));
        Assert.Null(Hidden(list));
    }

    [Fact]
    public void ExactlyOnePageHasNoMoreItemsAndOtherListsAreWhole()
    {
        Log(Page, D);
        Assert.Null(Hidden(Open()));
        store.Paste(string.Join("\n", Enumerable.Range(1, Page + 5).Select(i => $"开 {i}")), V.Inbox, null);
        var list = Open(V.Inbox);
        Assert.Equal(Page + 5, Shown(list).Count());
        Assert.Null(Hidden(list));
    }

    /// 别处的改动不把它折回去；离开这个列表才折。
    [Fact]
    public void MoreItemsStayShownUntilTheListIsLeft()
    {
        Log(Page * 2 + 5, D);
        var list = Open();
        list.C.ShowMoreItems();
        Log(1, D, "刚完成");
        Assert.Equal(Page * 2, Shown(list).Count());
        Assert.Equal("刚完成 1", list.TaskTitles.First());
        list.C.Show(V.Inbox);
        list.C.Show(V.Logbook);
        Assert.Equal(Page, Shown(list).Count());
    }

    /// 标签先筛，再分页；换标签从头开始。筛选条上也有还没显示的那些项的标签。
    [Fact]
    public void TheTagFilterAppliesBeforePaging()
    {
        var old = Log(3, new(2026, 10, 5), "旧");
        var tag = store.CreateTag("旅行", old);
        Log(Page * 2, D);
        var list = Open();
        Assert.Contains(list.C.Header.Tags, t => t.Id == tag);
        list.C.ShowMoreItems();
        list.C.SetTagFilters(tag);
        AssertSet(old, Shown(list));
        Assert.Null(Hidden(list));
        list.C.SetTagFilters();
        Assert.Equal(Page, Shown(list).Count());
    }

    [Fact]
    public void MidnightRegroupsAndKeepsWhatIsShown()
    {
        Log(Page * 2 + 5, D);
        var list = Open();
        list.C.ShowMoreItems();
        Assert.Equal("今天", list.Model.Rows[0].Title);
        store.Advance(D.AddingDays(1));
        Assert.Equal("昨天", list.Model.Rows[0].Title);
        Assert.Equal(Page * 2, Shown(list).Count());
        store.Advance(D.AddingDays(2));
        Assert.Equal("12月", list.Model.Rows[0].Title);
        Assert.Equal(Page * 2, Shown(list).Count());
        Assert.Equal(5, Hidden(list));
    }

    [Fact]
    public void SelectAllTakesWhatIsShown()
    {
        Log(Page + 5, D);
        var list = Open();
        list.C.Perform("select.all");
        Assert.Equal(All().Take(Page), list.C.Selection);
    }

    [Fact]
    public void SelectingAHiddenItemShowsIt()
    {
        Log(Page * 3, D);
        var expected = All();
        var list = Open();
        list.C.SelectIds([expected[Page + 20]]);
        Assert.Equal([expected[Page + 20]], list.C.Selection);
        Assert.Equal(expected.Take(Page * 2), Shown(list));
        Assert.Equal(list.Row(expected[Page + 20]), list.Scrolled);
    }

    /// 选中（或打开）的是最后一行，又有一项进了日志：它被挤到下一页，但还选中着、开着。
    [Fact]
    public void ANewlyLoggedItemDoesNotPushTheSelectionOut()
    {
        Log(Page + 5, D);
        var last = All()[Page - 1];
        var list = Open();
        list.C.ExpandCard(last);
        Log(1, D, "刚完成");
        Assert.Equal([last], list.C.Selection);
        Assert.Equal(last, list.Model.ExpandedId);
    }

    /// 走到「显示更多」那一行：命令没有作用对象；打开它是再显示一页，接着选中新出来的第一项。
    [Fact]
    public void OpeningMoreItemsShowsTheNextPageAndGoesOnWithTheFirstNewOne()
    {
        Log(Page * 3, D);
        var expected = All();
        var list = Open();
        for (var i = 1; i <= 2; i++)
        {
            Assert.True(list.C.CanSelect(MoreRow(list)));
            list.C.SelectRows([MoreRow(list)]);
            Assert.Equal([MoreRow(list)], list.C.SelectedRowIndexes);
            Assert.Empty(list.C.Selection);
            list.C.Perform("todo.open");
            Assert.Equal(Page * (i + 1), Shown(list).Count());
            Assert.Equal([expected[Page * i]], list.C.Selection);
        }
        list.C.Perform("todo.open");
        Assert.Equal(expected[Page * 2], list.Model.ExpandedId);
    }

    [Fact]
    public void ShiftSelectingOverMoreItemsSelectsOnlyItems()
    {
        Log(Page + 5, D);
        var list = Open();
        var row = MoreRow(list);
        list.C.SelectRows([row - 2, row - 1, row]);
        Assert.Equal(2, list.C.Selection.Count);
        Assert.Equal([row - 2, row - 1], list.C.SelectedRowIndexes);
    }

    // 已完成项移入日志

    [Theory]
    [InlineData(LogMode.Manual)]
    [InlineData(LogMode.NextDay)]
    public void LogNowIsThereWhileSomethingWaits(LogMode mode)
    {
        Log(2, D);
        var id = store.Create("等着", V.Anytime);
        store.SetLogMode(mode);
        var list = Open();
        Assert.False(OffersLogNow(list));
        store.SetStatus([id], ItemStatus.Canceled);
        Assert.True(OffersLogNow(list));
        Assert.Equal(TaskListRowKind.LogNow, list.Model.Rows[0].Kind);
        Assert.Equal(2, Shown(list).Count());
        store.SetStatus([id], ItemStatus.Open);
        Assert.False(OffersLogNow(list));
        store.SetStatus([id], ItemStatus.Completed);
        store.Advance(D.AddingDays(1));
        Assert.Equal(mode == LogMode.Manual, OffersLogNow(list));
    }

    /// 空的日志也有。
    [Fact]
    public void LogNowIsOnlyInTheLogbook()
    {
        store.SetLogMode(LogMode.Manual);
        Log(1, D);
        Assert.Equal([TaskListRowKind.LogNow], Open().Model.Rows.Select(r => r.Kind));
        Assert.False(OffersLogNow(Open(V.Anytime)));
        Assert.False(OffersLogNow(Open(V.Trash)));
    }

    /// 和菜单项同一句话。
    [Fact]
    public void LogNowUsesTheWordsOfTheMenuItem()
    {
        store.SetLogMode(LogMode.Manual);
        Log(1, D);
        var list = Open();
        Assert.Equal(L10n.Text("command.todo.log_completed"), list.Model.Rows[0].Title);
        L10n.Current = new Localizer(["en"]);
        list.C.ReloadPage();
        Assert.Equal("Log Now", list.Model.Rows[0].Title);
    }
}
