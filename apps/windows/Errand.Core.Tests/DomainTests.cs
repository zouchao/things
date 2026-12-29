using Errand.Core;

namespace Errand.Core.Tests;

/// B5 导出的领域接口：带分组的视图、完整行、期望版本、撤销、垃圾箱恢复和新错误码都原样到达 C#。
public class DomainTests
{
    private static string Create(ErrandCore core, string title, FfiCreateTarget target) =>
        core.Execute(new FfiCommand.Create(title, "", target, null), []).CreatedId!;

    [Fact]
    public void ViewReturnsSectionsAndFullRows()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var a = Create(core, "a", new FfiCreateTarget.Today());
        var b = Create(core, "b", new FfiCreateTarget.Evening());
        var today = core.View(new FfiViewKey.System(FfiView.Today));
        Assert.Equal<FfiSectionKind>([new FfiSectionKind.Plain(), new FfiSectionKind.Evening()], today.Select(s => s.Kind));
        var row = today[0].Rows.Single();
        Assert.Equal((a, FfiStartBucket.Dated, "2026-12-18", false), (row.Id, row.StartBucket, row.StartDate, row.Evening));
        Assert.True(row.InToday);
        Assert.Equal(b, today[1].Rows.Single().Id);
        // 计划视图只有有任务的日子（G2）：先是空的，明天新建一项后只有明天这一组。
        Assert.Empty(core.View(new FfiViewKey.System(FfiView.Upcoming)));
        Create(core, "c", new FfiCreateTarget.Upcoming());
        var upcoming = core.View(new FfiViewKey.System(FfiView.Upcoming));
        Assert.Equal<FfiSectionKind>([new FfiSectionKind.Day("2026-12-19")], upcoming.Select(s => s.Kind));
    }

    /// N26（显示简介）：创建、完成的时间是 UTC 毫秒；没有发生的是 null。
    [Fact]
    public void ItemInfoCarriesTheStoredTimes()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var before = DateTimeOffset.UtcNow.ToUnixTimeMilliseconds();
        var p = core.Execute(new FfiCommand.CreateProject("Rome", "", null), []).CreatedId!;
        var open = core.ItemInfo(p);
        Assert.Equal((p, FfiItemKind.Project, "Rome", FfiItemStatus.Open), (open.Id, open.Kind, open.Title, open.Status));
        Assert.InRange(open.CreatedAt, before, DateTimeOffset.UtcNow.ToUnixTimeMilliseconds());
        Assert.Equal((null, null, null), (open.ClosedAt, open.LoggedAt, open.TrashedAt));
        core.Execute(new FfiCommand.Complete([p]), []);
        var done = core.ItemInfo(p);
        Assert.Equal(FfiItemStatus.Completed, done.Status);
        Assert.True(done.ClosedAt >= done.CreatedAt);
    }

    /// N56：计划里的预测行（`模板ID@期次`）没有对应的任务，核心用模板的内容加这一期的日子合成。
    /// 单行读法与计划视图里同一期逐字段相同（lead-day/deadline/reminder 只有核心一处数学）；
    /// 模板下一期的出现日＝「重复」列表行首的日期块。
    [Fact]
    public void ItemOrForecastSynthesisesThePlanRow()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var t = Create(core, "交房租", new FfiCreateTarget.Anytime());
        core.Execute(new FfiCommand.SetRepeat(t,
            new FfiRepeatSpec(FfiRepeatMode.Schedule, "FREQ=MONTHLY;BYMONTHDAY=15", null, 5, "09:00")), []);
        var forecastId = $"{t}@2027-01-15";
        var plan = core.View(new FfiViewKey.System(FfiView.Upcoming)).SelectMany(s => s.Rows).Single(r => r.Id == forecastId);
        var got = core.ItemOrForecast(forecastId);
        Assert.Equivalent(plan, got);
        Assert.Equal((FfiStartBucket.Dated, "2027-01-10", "2027-01-15", "09:00"),
            (got.StartBucket, got.StartDate, got.Deadline, got.ReminderTime));
        Assert.Equal((FfiRepeatKind.Forecast, t, "2027-01-15"), (got.RepeatKind, got.RepeatTemplateId, got.OccurrenceDate));
        // 非预测 ID 与 Item() 相同（纯增量，不改既有语义）。
        Assert.Equivalent(core.Item(t), core.ItemOrForecast(t));
        Assert.Equal("2027-01-10", core.NextAppear(t));
        Assert.Equal(core.RepeatingList().SelectMany(s => s.Rows).Single(r => r.Id == t).NextAppear, core.NextAppear(t));
        // 期次不是日子：照 Item() 的约定报 not_found。
        var err = Assert.Throws<FfiException.Failed>(() => core.ItemOrForecast($"{t}@nope"));
        Assert.Equal("not_found", err.code);
    }

    /// N30（拷贝为 JSON、纯文本）：核心给整段文字，截止日前面的文字由界面给。
    [Fact]
    public void CopyAsReturnsTheTextToPutOnTheClipboard()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var a = Create(core, "交报告", new FfiCreateTarget.Inbox());
        core.Execute(new FfiCommand.SetDeadline([a], "2026-12-25"), []);
        Assert.Equal("交报告\n截止日期：2026-12-25", core.CopyAsText([a], "截止日期："));
        using var json = System.Text.Json.JsonDocument.Parse(core.CopyAsJson([a]));
        var item = json.RootElement.EnumerateArray().Single();
        Assert.Equal("to-do", item.GetProperty("type").GetString());
        Assert.Equal("2026-12-25", item.GetProperty("attributes").GetProperty("deadline").GetString());
    }

    /// K3：「所有项目」按领域分组，以后的项目在 later 组，已关闭的在最后的 logged 组；行带进度。
    [Fact]
    public void AllProjectsGroupsByAreaWithLaterAndLogged()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var area = core.Execute(new FfiCommand.CreateArea("Family"), []).CreatedId!;
        var rome = core.Execute(new FfiCommand.CreateProject("Rome", "", area), []).CreatedId!;
        var photo = core.Execute(new FfiCommand.CreateProject("Photo", "", area), []).CreatedId!;
        var done = core.Execute(new FfiCommand.CreateProject("Done", "", null), []).CreatedId!;
        var t = Create(core, "t", new FfiCreateTarget.Project(rome));
        Create(core, "u", new FfiCreateTarget.Project(rome));
        core.Execute(new FfiCommand.Complete([t]), []);
        core.Execute(new FfiCommand.SetWhen([photo], new FfiWhenInput.Someday()), []);
        core.Execute(new FfiCommand.Complete([done]), []);
        var sections = core.AllProjects();
        Assert.Equal([("area", area), ("later", area), ("logged", null)],
                     sections.Select(s => { var f = TypedOutputs.Flat(s.Kind); return (f.Kind, f.ContainerId); }));
        var row = sections[0].Rows.Single();
        Assert.Equal((rome, 1UL, 1UL), (row.Id, row.ProjectOpen, row.ProjectCompleted));
    }

    /// N17：「有截止日期」按截止日分组（overdue / day / month / year），项目也在；list_page("deadlines") 带标签筛选。
    [Fact]
    public void DeadlinesGroupsByDeadlineAndIncludesProjects()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var p = core.Execute(new FfiCommand.CreateProject("Launch", "", null), []).CreatedId!;
        var t = Create(core, "t", new FfiCreateTarget.Anytime());
        core.Execute(new FfiCommand.SetDeadline([t], "2026-12-17"), []);
        core.Execute(new FfiCommand.SetDeadline([p], "2027-02-03"), []);
        var sections = core.Deadlines();
        Assert.Equal([("overdue", null), ("month", "2027-02-01")],
                     sections.Select(s => { var f = TypedOutputs.Flat(s.Kind); return (f.Kind, f.Date); }));
        Assert.Equal(FfiItemKind.Project, sections[1].Rows.Single().Kind);
        var page = core.ListPage(new FfiPageKey.Deadlines(), Array.Empty<string>(), false);
        Assert.Equal(2, page.Sections.Length);
    }

    /// N34：明天、某一天的页和「笔记」页；快速查找里输入的日期给那一天和它的视图键。
    [Fact]
    public void DayPagesAndTheNotesPage()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var t = Create(core, "t", new FfiCreateTarget.On("2026-12-19"));
        var y = Create(core, "y", new FfiCreateTarget.On("2027-01-01"));
        string[] Rows(FfiPageKey key) =>
            core.ListPage(key, Array.Empty<string>(), false).Sections.SelectMany(s => s.Rows).Select(r => r.Id).ToArray();
        Assert.Equal([t], Rows(new FfiPageKey.Tomorrow()));
        Assert.Equal([y], Rows(new FfiPageKey.On("2027-01-01")));
        Assert.Empty(Rows(new FfiPageKey.Notes()));
        Assert.Equal(new FfiDayPage("2027-01-01", "day:2027-01-01"), core.DayPage("1/1", false));
        Assert.Null(core.DayPage("report", false));
    }

    /// N8：领域页里开始日在以后的在 upcoming 组，某天的在 someday 组；隐藏以后的项时两组都不要。
    [Fact]
    public void AreaPageGroupsUpcomingAndSomeday()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var area = core.Execute(new FfiCommand.CreateArea("Review"), []).CreatedId!;
        var now = Create(core, "now", new FfiCreateTarget.Area(area));
        var soon = Create(core, "soon", new FfiCreateTarget.Area(area));
        var idea = Create(core, "idea", new FfiCreateTarget.Area(area));
        core.Execute(new FfiCommand.SetWhen([soon], new FfiWhenInput.On("2027-03-18")), []);
        core.Execute(new FfiCommand.SetWhen([idea], new FfiWhenInput.Someday()), []);
        var page = core.ListPage(new FfiPageKey.View(new FfiViewKey.List(new FfiListKey.Area(area))), Array.Empty<string>(), false);
        Assert.Equal([("plain", now), ("upcoming", soon), ("someday", idea)],
                     page.Sections.Select(s => (TypedOutputs.Flat(s.Kind).Kind, s.Rows.Single().Id)));
        Assert.Equal<FfiSectionKind>([new FfiSectionKind.Plain()],
            core.ListPage(new FfiPageKey.View(new FfiViewKey.List(new FfiListKey.Area(area))), Array.Empty<string>(), true).Sections.Select(s => s.Kind));
    }

    /// N39：日志上面的「移入日志」按钮只在有关闭的项还等在列表里时出现。
    [Fact]
    public void HasUnloggedWhileClosedItemsWait()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var t = Create(core, "t", new FfiCreateTarget.Anytime());
        Assert.False(core.HasUnlogged());
        core.Execute(new FfiCommand.Complete([t]), []);
        Assert.True(core.HasUnlogged());
        core.Execute(new FfiCommand.LogCompleted(), []);
        Assert.False(core.HasUnlogged());
    }

    [Fact]
    public void ChangeCarriesLists()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);
        var p = core.Execute(new FfiCommand.CreateProject("P", "", null), []).CreatedId!;
        var a = Create(core, "a", new FfiCreateTarget.Inbox());
        core.Execute(new FfiCommand.Move([a], new FfiListTarget.Project(p)), []);
        // N59：容器列表是 payload 枚举（ID 在 payload 里），派生视图由核心算。
        Assert.Equal([new FfiListKey.Project(p)], recorder.Last()!.Lists);
        Assert.Contains(FfiView.Inbox, recorder.Last()!.Views);
        Assert.Equal([FfiDerivedView.AllProjects], recorder.Last()!.Derived);
    }

    /// N59：扇出规则以前只长在 Swift 绑定里，C# 拿不到；现在核心给 derived，两个绑定一样。
    [Fact]
    public void ChangeCarriesTheDerivedViewsTheCoreFannedOut()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);
        var a = Create(core, "a", new FfiCreateTarget.Anytime());
        core.Execute(new FfiCommand.SetWhen([a], new FfiWhenInput.On("2026-12-25")), []);
        Assert.Contains(FfiView.Upcoming, recorder.Last()!.Views);
        // 「重复」「明天」没有自己的视图键（K3），计划视图变动要带上它们。
        Assert.Equal([FfiDerivedView.Repeating, FfiDerivedView.Tomorrow], recorder.Last()!.Derived);
        Assert.Equal(["repeating", "tomorrow"], recorder.Last()!.Derived.Select(TypedOutputs.Spelling));

        var p = core.Execute(new FfiCommand.CreateProject("P", "", null), []).CreatedId!;
        Assert.Equal([new FfiListKey.Project(p)], recorder.Last()!.Lists);
        Assert.Equal([FfiDerivedView.AllProjects], recorder.Last()!.Derived);
    }

    [Fact]
    public void StaleExpectedVersionIsAConflictAndCanceledIsReported()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var a = Create(core, "a", new FfiCreateTarget.Inbox());
        var version = core.Item(a).Version;
        core.Execute(new FfiCommand.Edit(a, "b", null), [new FfiExpected(a, version)]);
        var err = Assert.Throws<FfiException.Failed>(() =>
            core.Execute(new FfiCommand.Edit(a, "c", null), [new FfiExpected(a, version)]));
        Assert.Equal("conflict", err.code);
        core.Execute(new FfiCommand.Cancel([a]), []);
        Assert.Equal(("b", FfiItemStatus.Canceled), (core.Item(a).Title, core.Item(a).Status));
    }

    [Fact]
    public void UndoRedoAndEmptyHistoryCodes()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        Assert.Equal("nothing_to_undo", Assert.Throws<FfiException.Failed>(() => core.Execute(new FfiCommand.Undo(), [])).code);
        var a = Create(core, "a", new FfiCreateTarget.Inbox());
        core.Execute(new FfiCommand.Complete([a]), []);
        Assert.Equal("todo.complete", core.History().UndoLabel);
        core.Execute(new FfiCommand.Undo(), []);
        Assert.Equal(FfiItemStatus.Open, core.Item(a).Status);
        core.Execute(new FfiCommand.Redo(), []);
        Assert.Equal("nothing_to_redo", Assert.Throws<FfiException.Failed>(() => core.Execute(new FfiCommand.Redo(), [])).code);
    }

    [Fact]
    public void RestoreTargetMissingThenNoList()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var p = core.Execute(new FfiCommand.CreateProject("P", "", null), []).CreatedId!;
        var a = Create(core, "a", new FfiCreateTarget.Project(p));
        core.Execute(new FfiCommand.Delete([a]), []);
        core.Execute(new FfiCommand.Delete([p]), []);
        var err = Assert.Throws<FfiException.Failed>(() => core.Execute(new FfiCommand.Restore([a], null), []));
        Assert.Equal("restore_target_missing", err.code);
        core.Execute(new FfiCommand.Restore([a], new FfiListTarget.NoList()), []);
        Assert.Equal([a], core.View(new FfiViewKey.System(FfiView.Anytime)).SelectMany(s => s.Rows).Select(r => r.Id));
    }

    [Fact]
    public void DayClockTickArchivesAndNotifies()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var recorder = new Recorder();
        core.Subscribe(recorder);
        var a = Create(core, "a", new FfiCreateTarget.Today());
        core.Execute(new FfiCommand.Complete([a]), []);
        core.NotifySystemEvent(FfiSystemEvent.Launch);
        core.SetToday("2026-12-19");
        var report = core.NotifySystemEvent(FfiSystemEvent.Tick);
        Assert.True(report.DayChanged);
        Assert.Equal([a], report.Archived);
        Assert.Contains(FfiView.Logbook, recorder.Last()!.Views);
    }

    [Fact]
    public void EveryErrorCodeHasTextInBothLanguages()
    {
        foreach (var code in ErrandFfiMethods.ErrorCodes())
        {
            Assert.True(ErrorText.Has(code, "en"), $"en is missing {code}");
            Assert.True(ErrorText.Has(code, "zh-Hans"), $"zh-Hans is missing {code}");
        }
        Assert.Equal("没有可撤销的操作。", ErrorText.For("nothing_to_undo", "zh-CN"));
        Assert.Equal("unknown_code", ErrorText.For("unknown_code", "en"));
    }

    /// N58：注是第三种项（不是注释里写的两值）；搜索结果六种；取消在搜索和扁平查询里
    /// 折叠成完成（两值 FfiStatus），而单行读法仍是三值 FfiItemStatus。
    [Fact]
    public void TypedKindsCoverNotesSearchAndTheTwoValuedStatus()
    {
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var area = core.Execute(new FfiCommand.CreateArea("生活"), []).CreatedId!;
        var p = core.Execute(new FfiCommand.CreateProject("装修", "", area), []).CreatedId!;
        var h = core.Execute(new FfiCommand.CreateHeading(p, "第一步"), []).CreatedId!;
        var t = Create(core, "买猫粮", new FfiCreateTarget.Project(p));
        var n = core.Execute(new FfiCommand.CreateNote("备注一条", "", new FfiCreateTarget.Project(p), null), []).CreatedId!;
        var tag = core.Execute(new FfiCommand.CreateTag("家里", null), []).CreatedId!;
        Assert.Equal(FfiItemKind.Note, core.Item(n).Kind);
        Assert.Equal(FfiItemKind.Note, core.ItemInfo(n).Kind);
        Assert.Equal(FfiItemKind.Todo, core.Item(t).Kind);
        Assert.Equal(FfiItemKind.Project, core.Item(p).Kind);

        FfiSearchHit Hit(string query, string id) =>
            core.Search(query, FfiSearchScope.Full).Single(x => x.Id == id);
        Assert.Equal(FfiSearchHitKind.Area, Hit("生活", area).Kind);
        Assert.Equal(FfiSearchHitKind.Project, Hit("装修", p).Kind);
        Assert.Equal(FfiSearchHitKind.Heading, Hit("第一步", h).Kind);
        Assert.Equal(FfiSearchHitKind.Todo, Hit("买猫粮", t).Kind);
        Assert.Equal(FfiSearchHitKind.Note, Hit("备注", n).Kind);
        Assert.Equal(FfiSearchHitKind.Tag, Hit("家里", tag).Kind);

        core.Execute(new FfiCommand.Cancel([t]), []);
        Assert.Equal(FfiItemStatus.Canceled, core.Item(t).Status);
        Assert.Equal(FfiStatus.Completed, Hit("买猫粮", t).Status);
        Assert.Equal(FfiStatus.Completed, core.Query(FfiView.Anytime).Single(r => r.Id == t).Status);
    }

    [Fact]
    public void CatalogAndSearchAreExported()
    {
        var catalog = ErrandFfiMethods.CommandCatalog();
        Assert.Equal(FfiMilestone.M2, catalog.CurrentMilestone);
        Assert.Contains(catalog.Commands, c => c.Id == "todo.restore" && c.Enabled);
        using var core = ErrandCore.OpenInMemory("2026-12-18", "09:00");
        var a = Create(core, "Buy milk", new FfiCreateTarget.Inbox());
        Assert.Equal([a], core.Search("milk", FfiSearchScope.QuickFind).Select(h => h.Id));
    }
}
