using Errand.App.CoreStore;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// C3：清单、标签、分组标题、关闭项目时的剩余子项、清空垃圾箱、列表页的标签筛选与隐藏以后的项、继续搜索。
/// 业务规则在核心测试里，这里只验证类型转换和契约。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/OrganizeStoreTests.swift。
public class OrganizeStoreTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    [Fact]
    public void ChecklistCountsShowOnTheRowAndPasteIsOneUndoStep()
    {
        using var store = InMemory(D);
        var t = store.Create("打包", V.Anytime);
        var lines = CoreTaskStore.ChecklistLines("- 衣服\n- 电脑\n- 护照", PasteTarget.Notes)!;
        var before = store.Revision;
        store.AddChecklist(t, lines, null);
        Assert.Equal(before + 1, store.Revision); // 整次粘贴是一个命令
        var items = store.Checklist(t);
        Assert.Equal(["衣服", "电脑", "护照"], items.Select(i => i.Title));
        store.ToggleChecklist(items[1].Id);
        Assert.Equal([false, true, false], store.Checklist(t).Select(i => i.IsDone));
        Assert.Equal(new ChecklistProgress(Done: 1, Total: 3), store.Query(V.Anytime).Rows.First().Checklist);
        Assert.Null(CoreTaskStore.ChecklistLines("第一段\n第二段", PasteTarget.Notes)); // 普通几行还是备注
        Assert.Equal(["第一段", "第二段"], CoreTaskStore.ChecklistLines("第一段\n第二段", PasteTarget.Checklist));
        store.Undo();
        store.Undo();
        Assert.Empty(store.Checklist(t));
    }

    /// Mac 上由卡片的测试覆盖。
    [Fact]
    public void ChecklistItemsRenameMoveAndDelete()
    {
        using var store = InMemory(D);
        var t = store.Create("打包", V.Anytime);
        var first = store.AddChecklist(t, ["a", "b"], null)!;
        var c = store.AddChecklist(t, ["c"], after: first)!;
        Assert.Equal(["a", "c", "b"], store.Checklist(t).Select(i => i.Title));
        store.RenameChecklist(c, "C");
        store.MoveChecklist(c, after: null, before: first);
        Assert.Equal(["C", "a", "b"], store.Checklist(t).Select(i => i.Title));
        store.DeleteChecklist(first);
        Assert.Equal(["C", "b"], store.Checklist(t).Select(i => i.Title));
    }

    [Fact]
    public void TagsMixedStateAndListFilter()
    {
        using var store = InMemory(D);
        var work = store.CreateTag("工作");
        var mail = store.CreateTag("邮件", parent: work);
        var p = store.CreateProject("p");
        var a = store.Create("A", V.Project(p));
        var b = store.Create("B", V.Project(p));
        store.EditTags([a], add: [mail], remove: []);
        Assert.Equal([new TagState(mail, IsMixed: true)], store.TagStates([a, b]));
        Assert.Equal([mail], store.Task(a).TagIds);
        Assert.Equal(["工作", "邮件"], store.Tags().Select(t => t.Title));
        Assert.Equal(work, store.Tags()[^1].ParentId);

        var page = store.Page(V.Project(p), new ListFilter { Tags = [work] });
        Assert.Equal([a], page.Result.Rows.Select(r => r.Id)); // 父标签的筛选含子标签
        Assert.Equal([mail], page.Tags); // 筛选条里是这一页上有的标签
        var all = store.Page(new ViewID.Tag(work), new ListFilter());
        Assert.Equal([a], all.Result.Rows.Select(r => r.Id));
        Assert.Equal("工作", all.Result.Title);
    }

    /// Mac 上由标签窗口的测试覆盖。
    [Fact]
    public void TagsRenameNestShortcutToggleAndDelete()
    {
        using var store = InMemory(D);
        Assert.Equal(2, store.SeedDefaultTags(["重要", "差事"]));
        Assert.Equal(0, store.SeedDefaultTags(["重要", "差事"]));
        var (big, errand) = (store.Tags()[0].Id, store.Tags()[1].Id);
        store.RenameTag(errand, "跑腿");
        store.SetTagParent(errand, big);
        store.SetTagShortcut(errand, "e");
        Assert.Equal(new TagInfo(errand, "跑腿", big, "e"), store.Tags()[1]);
        var a = store.Create("A", V.Inbox);
        store.ToggleTag(errand, [a]);
        Assert.Equal([errand], store.Task(a).TagIds);
        store.ToggleTag(errand, [a]);
        Assert.Empty(store.Task(a).TagIds);
        store.SetTagShortcut(errand, null);
        store.SetTagParent(errand, null);
        Assert.Equal(new TagInfo(errand, "跑腿"), store.Tags().Single(t => t.Id == errand));
        store.DeleteTag(errand);
        Assert.Equal([big], store.Tags().Select(t => t.Id));
    }

    [Fact]
    public void InheritedTagsComeFromTheAreaAndProject()
    {
        using var store = InMemory(D);
        var area = store.CreateArea("工作");
        var tag = store.CreateTag("客户", [area]);
        var a = store.Create("A", V.Area(area));
        Assert.Equal([tag], store.Sidebar().Areas[0].TagIds);
        Assert.Equal([tag], store.Task(a).InheritedTagIds);
        Assert.Empty(store.Task(a).TagIds);
    }

    [Fact]
    public void ClosingAProjectWithOpenChildrenNeedsAChoice()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("搬家");
        var a = store.Create("装箱", V.Project(p));
        Assert.Equal(1, store.OpenChildren([p]));
        store.Close([p], ItemStatus.Completed, RemainingChoice.CancelAll);
        Assert.Equal(ItemStatus.Canceled, store.Task(a).Status);
        Assert.Equal(ItemStatus.Completed, store.Task(p).Status);
        Assert.Equal("todo.complete", store.History.UndoCommandId);
        store.Undo();
        Assert.Equal(ItemStatus.Open, store.Task(a).Status);
    }

    [Fact]
    public void HeadingsReorderArchiveRestoreAndConvert()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("p");
        var h1 = store.CreateHeading("一", p);
        var h2 = store.CreateHeading("二", p);
        store.Create("t", V.Heading(h1));
        store.MoveHeading(h1, after: h2, before: null);
        Assert.Equal(["二", "一"], store.Headings(p).Select(h => h.Title));
        store.RenameHeading(h2, "贰");
        store.ArchiveHeading(h1, RemainingChoice.CompleteAll);
        Assert.Equal([false, true], store.Headings(p).Select(h => h.IsArchived));
        Assert.Equal((0, 1), (store.Headings(p)[^1].Open, store.Headings(p)[^1].Total));
        store.RestoreHeading(h1);
        var converted = store.ConvertHeading(h1);
        Assert.True(store.Task(converted).IsProject);
        Assert.Equal(["贰"], store.Headings(p).Select(h => h.Title));
    }

    /// N4、I2：原地新建的分组标题，任务移进分组，整个分组移到另一个项目。Mac 上由列表的测试覆盖。
    [Fact]
    public void HeadingsAreMadeInPlaceAndMoveToAnotherProject()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("p");
        var q = store.CreateProject("q");
        var old = store.CreateHeading("旧", p);
        var a = store.Create("a", V.Project(p));
        var b = store.Create("b", V.Project(p));
        var made = store.CreateHeading("新", p, before: old, [a]);
        Assert.Equal([made, old], store.Headings(p).Select(h => h.Id));
        Assert.Equal(made, store.Task(a).HeadingId);
        store.MoveToHeading([b], old);
        Assert.Equal(old, store.Task(b).HeadingId);
        Assert.Equal([new TaskSectionKind.Heading(made, "新"), new TaskSectionKind.Heading(old, "旧")],
            store.Query(V.Project(p)).Sections.Where(s => s.Rows.Count > 0).Select(s => s.Kind));
        store.Move([a], V.Project(p), new TaskSectionKind.Heading(old, "旧"), after: b, before: null);
        Assert.Equal([b, a], store.Query(V.Project(p)).Sections.Last(s => s.Rows.Count > 0).Rows.Select(r => r.Id));
        var moved = store.MoveHeadingToProject(old, q);
        Assert.Equal([moved], store.Headings(q).Select(h => h.Id));
        Assert.Equal(["b", "a"], store.Titles(V.Project(q)));
    }

    /// 移动菜单的每种目标（I2）。Mac 上由移动菜单的测试覆盖。
    [Fact]
    public void TheMoveMenuReachesEveryTarget()
    {
        using var store = InMemory(D);
        var area = store.CreateArea("工作");
        var p = store.CreateProject("p");
        var h = store.CreateHeading("一", p);
        var a = store.Create("a", V.Today);
        Assert.Null(store.Move([a], new MoveTarget.Area(area)));
        Assert.Equal(new Container.Area(area), store.Task(a).Container);
        store.Move([a], new MoveTarget.Project(p));
        Assert.Equal(new Container.Project(p), store.Task(a).Container);
        store.Move([a], new MoveTarget.Heading(h, p));
        Assert.Equal(h, store.Task(a).HeadingId);
        store.Move([a], new MoveTarget.NoProject());
        Assert.Equal(new Container.None(), store.Task(a).Container);
        Assert.Equal(On(D), store.Task(a).When); // 只去掉归属，日期不变
        store.Move([a], new MoveTarget.Inbox());
        Assert.Equal(new When.Inbox(), store.Task(a).When);
        var made = store.Move([a], new MoveTarget.NewProject("新项目"))!;
        Assert.Equal(new Container.Project(made), store.Task(a).Container);
        Assert.Equal("新项目", store.Task(made).Title);
        store.Undo();
        Assert.Equal(new When.Inbox(), store.Task(a).When); // 建项目和移进去是一步
        AssertFails("not_found", () => store.Task(made));
        AssertFails("invalid_argument", () => store.Move([a], new MoveTarget.NewProject(" ")));
    }

    /// N12、N31：任务、项目、笔记互相转换。
    [Fact]
    public void ToDosConvertToProjectsAndNotesAndBack()
    {
        using var store = InMemory(D);
        var a = store.Create("a", V.Anytime);
        store.AddChecklist(a, ["一", "二"], null);
        store.ConvertToNote([a]);
        Assert.True(store.Task(a).IsNote);
        Assert.True(store.ItemInfo(a).IsNote);
        store.ConvertToTodo([a]);
        Assert.False(store.Task(a).IsNote);
        store.Undo();
        store.Undo();
        store.ConvertToProjects([a]);
        Assert.True(store.Task(a).IsProject);
        Assert.Equal(new ProjectProgress(2, 0), store.Task(a).ProjectProgress);
        Assert.Equal(["一", "二"], store.Titles(V.Project(a)));
    }

    [Fact]
    public void EmptyTrashReportsCountsThenDeletesForGood()
    {
        using var store = InMemory(D);
        var a = store.Create("A", V.Anytime);
        store.Delete([a]);
        Assert.Equal((1, 0), store.EmptyTrashPreview());
        store.EmptyTrash();
        Assert.Empty(store.Query(V.Trash).Rows);
        AssertFails("not_found", () => store.Task(a));
    }

    [Fact]
    public void HideLaterIsAGlobalPreferenceAndCountsLaterItems()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("p");
        var now = store.Create("now", V.Project(p));
        store.SetWhen([store.Create("later", V.Project(p))], new When.Someday());
        Assert.False(store.HideLater());
        store.SetHideLater(true);
        Assert.True(store.HideLater());
        var page = store.Page(V.Project(p), new ListFilter { HideLater = true });
        Assert.Equal([now], page.Result.Rows.Select(r => r.Id));
        Assert.Equal(1, page.HiddenLater);
    }

    [Fact]
    public void FullSearchCoversTagsAndLogbookWithHighlights()
    {
        using var store = InMemory(D);
        store.SetLogMode(LogMode.Immediate);
        var t = store.Create("Straße fahren", V.Anytime);
        store.SetStatus([t], ItemStatus.Completed);
        var hit = Assert.Single(store.FullSearch("strasse"));
        Assert.Equal(t, hit.Id);
        Assert.True(hit.IsLogged);
        Assert.True(hit.IsDone);
        Assert.Equal([new TextRange(0, 6)], hit.TitleRanges);
        Assert.Empty(store.Search("next"));
        var p = store.CreateProject("p");
        store.CreateHeading("Next Action", p);
        var tag = store.CreateTag("next");
        Assert.Equal(["heading", "tag"], store.Search("next").Select(h => h.Kind));
        Assert.Equal(p, store.Search("next")[0].ProjectId);
        // 备注命中：给那一行原文。结果页按标签筛。
        var noted = store.Create("别的", "第一行\n  next week", V.Anytime, null);
        store.EditTags([noted], [tag], []);
        var inNotes = Assert.Single(store.FullSearch("next week"), h => h.Id == noted);
        Assert.False(inNotes.InTitle);
        var range = Assert.Single(inNotes.SnippetRanges);
        Assert.Equal("next week", inNotes.Snippet!.Substring(range.Location, range.Length));
        var page = store.SearchPage("next", [tag]);
        Assert.Equal([tag], page.Tags);
        Assert.Contains(noted, page.Results.Select(h => h.Id));
    }

    /// N30：格式在核心里，这里只看文字传过来了。Mac 上由剪贴板的测试覆盖。
    [Fact]
    public void CopyAsTextAndJsonComeFromTheCore()
    {
        using var store = InMemory(D);
        var a = store.Create("买票", "备注", V.Anytime, null);
        store.SetDeadline([a], D);
        var text = store.CopyAsText([a], "截止日期：");
        Assert.Contains("买票", text);
        Assert.Contains("截止日期：", text);
        using var json = System.Text.Json.JsonDocument.Parse(store.CopyAsJson([a]));
        Assert.Equal(1, json.RootElement.GetArrayLength());
    }
}

/// L2：领域改名、删除领域、复制项目、复制任务，侧边栏里已完成未入日志的项目。
/// 译自 apps/macos/Tests/ErrandCoreStoreTests/AreasProjectsStoreTests.swift。
public class AreasProjectsStoreTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    [Fact]
    public void RenameAndDeleteAnAreaAndUndo()
    {
        using var store = InMemory(D);
        var a = store.CreateArea("工作");
        var p = store.CreateProject("周报", a);
        store.Create("写", V.Project(p));
        store.RenameArea(a, "教英语");
        Assert.Equal(["教英语"], store.Sidebar().Areas.Select(x => x.Title));
        Assert.Equal("教英语", store.Query(V.Area(a)).Title);
        Assert.Equal(2, store.DeletePreview([a]).Items);
        store.DeleteArea(a);
        Assert.Empty(store.Sidebar().Areas);
        Assert.Equal(["周报"], store.Titles(V.Trash));
        store.Undo();
        Assert.Equal(["教英语"], store.Sidebar().Areas.Select(x => x.Title));
    }

    [Fact]
    public void DuplicateProjectAndToDo()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("入职", when: new When.Someday());
        var t = store.Create("开账号", "邮箱", V.Project(p), null);
        store.AddChecklist(t, ["VPN"], null);
        var copy = store.DuplicateProject(p);
        Assert.NotEqual(p, copy);
        Assert.Equal(new When.Someday(), store.Task(copy).When);
        Assert.Equal(["开账号"], store.Titles(V.Project(copy)));
        Assert.Equal("入职", store.Query(V.Project(copy)).Title);
        var duplicate = store.Duplicate([t])!;
        Assert.Equal("邮箱", store.Task(duplicate).Notes);
        Assert.Equal(["VPN"], store.Checklist(duplicate).Select(i => i.Title));
        Assert.Equal([t, duplicate], store.Ids(V.Project(p)));
    }

    [Fact]
    public void ACompletedProjectIsClosedInTheSidebarUntilLogged()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("分享会");
        Assert.Equal([false], store.Sidebar().Projects.Select(x => x.IsClosed));
        store.Close([p], ItemStatus.Completed, null);
        Assert.Equal([true], store.Sidebar().Projects.Select(x => x.IsClosed));
    }
}
