// J3：标题前的灰色日期块：项目、领域、随时、标签列表里排在以后某天开始的任务；日志是蓝字的完成日；计划已经按天分组，没有。
// 译自 apps/macos/Tests/ErrandListTests/DateChipRowTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class DateChipRowTests
{
    public DateChipRowTests() => L10n.Current = new Localizer(["zh-Hans"]);

    /// 2026-12-21 周一。
    private static readonly LocalDay D = new(2026, 12, 21);
    private readonly CoreTaskStore store = InMemory(D);

    private Dictionary<string, string> Chips(ViewID view) => new TaskListModel(store.Query(view), D).TaskRows
        .Where(r => r.DateChip is not null).ToDictionary(r => r.Title, r => r.DateChip!);

    [Fact]
    public void AFutureStartDateShowsAGreyChipInProjectAreaAnytimeAndTagLists()
    {
        var work = store.CreateArea("工作");
        var p = store.CreateProject("准备演示", work);
        var print = store.Create("打印讲义", V.Project(p));
        var rehearse = store.Create("彩排", V.Project(p), print);
        var plain = store.Create("改幻灯片", V.Project(p), rehearse);
        var today = store.Create("查数据", V.Project(p), plain);
        store.SetWhen([print], On(new(2027, 1, 13)));
        store.SetWhen([rehearse], On(D.AddingDays(3)));
        store.SetWhen([today], On(D));
        store.SetWhen([store.Create("订会议室", V.Area(work))], On(D.AddingDays(1)));

        // 月日，或者一周内的星期；今天的照旧是星标。
        Assert.Equal(new() { ["打印讲义"] = "1月13日", ["彩排"] = "周四" }, Chips(V.Project(p)));
        Assert.Equal(new() { ["订会议室"] = "周二" }, Chips(V.Area(work)));
        Assert.True(new TaskListModel(store.Query(V.Project(p)), D).TaskRows.First(r => r.Id == today).ShowsTodayStar);

        Assert.Empty(Chips(V.Upcoming));
        Assert.Empty(Chips(V.Today));
        Assert.Equal(new() { ["打印讲义"] = "1月13日" }, Chips(new ViewID.Tag(store.CreateTag("差事", [print, plain]))));
    }

    [Fact]
    public void TheLogbookShowsTheCompletionDateInsteadOfAChip()
    {
        store.SetLogMode(LogMode.Immediate);
        var a = store.Create("交报告", V.Anytime);
        store.SetWhen([a], On(D.AddingDays(5)));
        store.SetStatus([a], ItemStatus.Completed);
        Assert.Empty(Chips(V.Logbook));
        string? Closed(LocalDay today) => new TaskListModel(store.Query(V.Logbook), today).TaskRows.First().ClosedDate;
        Assert.Equal("今天", Closed(D));
        // 跨过午夜：昨天完成的写「12月21日」（已经过去，不写星期）。
        store.SetToday(D.AddingDays(1));
        Assert.Equal("12月21日", Closed(D.AddingDays(1)));
    }
}
