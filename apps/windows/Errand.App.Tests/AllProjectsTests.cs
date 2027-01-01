// K3：「所有项目」。行是项目，不是任务；每个领域末尾「显示另外 N 个以后的项目」，列表最后「显示已归档项目」。
// 译自 apps/macos/Tests/ErrandListTests/AllProjectsTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class AllProjectsTests
{
    public AllProjectsTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    private sealed record World(string Family, string Rome, string Bike, string Photo, string Loose, string Old);

    /// 散项目「副业」| 家庭：罗马度假（2/3 完成、有备注）、买自行车 | 家庭以后的：相册（某天）| 已归档：旧发布。
    private World Setup()
    {
        var family = store.CreateArea("家庭");
        var w = new World(family, store.CreateProject("罗马度假", family), store.CreateProject("买自行车", family),
            store.CreateProject("相册", family), store.CreateProject("副业"), store.CreateProject("旧发布"));
        List<string> tasks = [];
        foreach (var title in new[] { "订机票", "订酒店", "借指南" }) tasks.Add(store.Create(title, V.Project(w.Rome), tasks.LastOrDefault()));
        store.SetStatus([.. tasks.Take(2)], ItemStatus.Completed);
        store.Edit(w.Rome, null, "Antonia 和 Paolo");
        store.SetWhen([w.Photo], new When.Someday());
        store.SetStatus([w.Old], ItemStatus.Completed);
        return w;
    }

    private ListHarness Open(ViewID? view = null) => new(store, view ?? V.AllProjects);

    /// 每个项目在自己的那一天完成。
    private string[] Logged(string? area, params (string Title, LocalDay Day)[] projects) => [.. projects.Select(p =>
    {
        store.SetToday(p.Day);
        var id = store.CreateProject(p.Title, area);
        store.SetStatus([id], ItemStatus.Completed);
        return id;
    })];

    [Fact]
    public void TheStoreMapsLaterAndLoggedSections()
    {
        var w = Setup();
        Assert.Equal<TaskSectionKind>([Plain, new TaskSectionKind.Container(ContainerKind.Area, w.Family, "家庭"), new TaskSectionKind.Later(w.Family),
            new TaskSectionKind.Logged()], store.Kinds(V.AllProjects));
        var result = store.Query(V.AllProjects);
        Assert.Equal([[w.Loose], [w.Rome, w.Bike], [w.Photo], [w.Old]], result.Sections.Select(s => s.Rows.Select(r => r.Id).ToArray()));
        Assert.Equal(new ProjectProgress(1, 2), result.Rows.First(r => r.Id == w.Rome).ProjectProgress);
    }

    [Fact]
    public void KeysRoundTripAndTheListIsReadOnly()
    {
        foreach (var (view, key) in new[] { (V.AllProjects, "all_projects"), (V.LoggedProjects, "logged_projects") })
        {
            Assert.Equal(key, view.ToString());
            Assert.Equal(view, ViewID.Parse(key));
            Assert.False(view.AllowsCreate);
            Assert.False(view.AllowsManualOrder);
        }
    }

    /// 点「显示另外 1 个以后的项目」：这个领域以后的项目接在后面，本次会话一直展开。
    [Fact]
    public void LaterAndLoggedProjectsHideBehindShowRows()
    {
        var w = Setup();
        var list = Open();
        Assert.Equal(["副业", "#家庭", "罗马度假", "买自行车", "…显示另外 1 个以后的项目", "…显示已归档项目"], list.Outline);
        list.C.ShowMore(list.Model.Rows.First(r => r.Kind == TaskListRowKind.More && r.Section == new TaskSectionKind.Later(w.Family)).Section);
        Assert.Equal(["副业", "#家庭", "罗马度假", "买自行车", "相册", "…显示已归档项目"], list.Outline);
        list.C.ShowMore(new TaskSectionKind.Logged());
        Assert.Equal(["副业", "#家庭", "罗马度假", "买自行车", "相册", "旧发布"], list.Outline);
    }

    [Fact]
    public void LoggedProjectsOpensWithTheClosedOnesOnly()
    {
        Setup();
        Assert.Equal(["#12月", "旧发布"], Open(V.LoggedProjects).Outline);
    }

    // 已归档项目按月分组（N34，Things 的 Logged Projects）

    [Fact]
    public void LoggedProjectsAreGroupedUnderPlainMonthTitles()
    {
        var ids = Logged(store.CreateArea("工作"), ("年终总结", new(2025, 12, 31)), ("教程视频", new(2026, 8, 13)), ("挪威之旅", new(2026, 8, 20)));
        store.SetToday(D);
        var list = Open(V.LoggedProjects);
        Assert.Equal(["#8月", "挪威之旅", "教程视频", "#2025年12月", "年终总结"], list.Outline);
        Assert.True(RowFormat.HasPlainTitles(V.LoggedProjects));
        var row = list.Model.Rows[list.Row(ids[1])];
        Assert.Equal(("8月13日", "工作"), (row.ClosedDate, row.ContainerTitle));

        L10n.Current = new Localizer(["en"]);
        Assert.Equal(["August", "December 2025"], Open(V.LoggedProjects).Model.Rows.Where(r => r.IsHeader).Select(r => r.Title));
    }

    [Fact]
    public void ReopeningAProjectTakesItOutOfItsMonthAndUndoPutsItBack()
    {
        var ids = Logged(null, ("教程视频", new(2026, 8, 13)), ("挪威之旅", new(2026, 10, 3)));
        store.SetToday(D);
        var list = Open(V.LoggedProjects);
        store.SetStatus([ids[0]], ItemStatus.Open);
        Assert.Equal(["#10月", "挪威之旅"], list.Outline);
        store.Undo();
        Assert.Equal(["#10月", "挪威之旅", "#8月", "教程视频"], list.Outline);
    }

    /// 开着这一页跨年：「12月」要写上年份。项目早就归档了，跨年的通知里没有它。
    [Fact]
    public void TheTitlesFollowTheNewYearWhileThePageIsOpen()
    {
        store.Notify(SystemEvent.Launch);
        var ids = Logged(null, ("年终总结", new(2026, 12, 30)));
        var list = Open(V.LoggedProjects);
        Assert.Equal(["#12月", "年终总结"], list.Outline);
        Assert.Equal("今天", list.Model.Rows[list.Row(ids[0])].ClosedDate);
        store.SetToday(new(2026, 12, 31));
        Assert.Equal(ids, store.Notify(SystemEvent.Tick).Archived);
        store.SetToday(new(2027, 1, 1));
        store.Notify(SystemEvent.Tick);
        Assert.Equal(["#2026年12月", "年终总结"], list.Outline);
        Assert.Equal("2026年12月30日", list.Model.Rows[list.Row(ids[0])].ClosedDate);
    }

    [Fact]
    public void LoggedProjectsHaveATagFilter()
    {
        var ids = Logged(null, ("教程视频", new(2026, 8, 13)), ("辅导代数", new(2026, 4, 1)));
        var sam = store.CreateTag("Sam", [ids[1]]);
        Assert.Equal([sam], store.Page(V.LoggedProjects, new ListFilter()).Tags);
        var page = store.Page(V.LoggedProjects, new ListFilter { Tags = [sam] });
        Assert.Equal<TaskSectionKind>([new TaskSectionKind.Month(new(2026, 4, 1))], page.Result.Sections.Select(s => s.Kind));
        Assert.Equal([ids[1]], page.Result.Rows.Select(r => r.Id));
    }

    [Fact]
    public void AProjectRowHasItsProgressOpenCountAndNotes()
    {
        var w = Setup();
        var list = Open();
        var rome = list.Model.Rows[list.Row(w.Rome)];
        Assert.Equal(2.0 / 3, rome.ProjectProgress!.Value.Fraction, 3);
        Assert.Equal(1, rome.ProjectProgress.Value.Open);
        Assert.NotEqual("", rome.Notes);
        var bike = list.Model.Rows[list.Row(w.Bike)];
        Assert.Equal(0, bike.ProjectProgress!.Value.Open);
        Assert.Equal("", bike.Notes);
    }

    /// 回车打开项目，不是展开卡片；按着 Ctrl 双击在新窗口打开（M2）。
    [Fact]
    public void OpeningARowAsksToShowTheProject()
    {
        var w = Setup();
        var list = Open();
        List<ViewID> opened = [], inWindow = [];
        list.C.OnOpenList = opened.Add;
        list.C.OnOpenInNewWindow = inWindow.Add;
        list.C.SelectIds([w.Rome]);
        Assert.Equal(V.Project(w.Rome), list.C.SelectedProject);
        Assert.True(list.C.Perform("todo.open"));
        Assert.Null(list.Model.ExpandedId);
        Assert.Equal([V.Project(w.Rome)], opened);
        list.C.ToggleExpanded(list.Row(w.Bike), newWindow: true);
        Assert.Equal([V.Project(w.Bike)], inWindow);
        Assert.Single(opened);
    }

    [Fact]
    public void TheListFollowsStoreChanges()
    {
        var w = Setup();
        var list = Open();
        ProjectProgress? Bike() => list.Model.Rows[list.Row(w.Bike)].ProjectProgress;
        var t = store.Create("新任务", V.Project(w.Bike));
        Assert.Equal(new ProjectProgress(1, 0), Bike());
        store.SetStatus([t], ItemStatus.Completed);
        Assert.Equal(new ProjectProgress(0, 1), Bike());
        store.CreateProject("新项目");
        Assert.Contains("新项目", list.Outline);
    }
}
