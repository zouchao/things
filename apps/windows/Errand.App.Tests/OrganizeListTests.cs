// C3 的列表：顶部标签筛选、清单进度「2/5」、清单的粘贴、分组标题的整组拖动与操作、已归档的分组一栏、只读的标签视图。
// 译自 apps/macos/Tests/ErrandListTests/OrganizeListTests.swift。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class OrganizeListTests
{
    public OrganizeListTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    [Fact]
    public void RowShowsChecklistProgressAndTagNames()
    {
        var t = store.Create("打包", V.Anytime);
        store.EditTags([t], [store.CreateTag("出行")], []);
        store.AddChecklist(t, ["a", "b", "c", "d", "e"], null);
        var items = store.Checklist(t);
        store.ToggleChecklist(items[0].Id);
        store.ToggleChecklist(items[1].Id);
        var row = Assert.Single(new ListHarness(store, V.Anytime).Model.TaskRows);
        Assert.Equal("2/5", row.ChecklistText);
        Assert.Equal(["出行"], row.TagTitles);
    }

    [Fact]
    public void TagFilterBarFiltersTheListAndClears()
    {
        var work = store.CreateTag("工作");
        var p = store.CreateProject("p");
        var a = store.Create("A", V.Project(p));
        store.Create("B", V.Project(p));
        store.EditTags([a], [work], []);
        var list = new ListHarness(store, V.Project(p));
        List<ListHeader> headers = [];
        list.C.OnHeaderChange = headers.Add;
        Assert.Equal(["工作"], list.C.Header.Tags.Select(t => t.Title));
        list.C.SetTagFilters(work);
        Assert.Equal(["A"], list.Titles);
        Assert.Equal([work], list.C.Header.SelectedTags);
        list.C.SetTagFilters();
        Assert.Equal(["A", "B"], list.Titles);
        Assert.Equal([1, 0], headers.Select(h => h.SelectedTags.Count));
    }

    [Fact]
    public void HeadingDragMovesTheWholeGroupAndKeepsItsOrder()
    {
        var p = store.CreateProject("p");
        var h1 = store.CreateHeading("一", p);
        var h2 = store.CreateHeading("二", p);
        var a = store.Create("a", V.Heading(h1));
        store.Create("b", V.Heading(h1), a);
        store.Create("c", V.Heading(h2));
        var list = new ListHarness(store, V.Project(p));
        Assert.Equal(["#一", "a", "b", "#二", "c"], list.Titles);
        // 把「一」整组拖到末尾（放在最后一行之后）。
        Assert.True(list.C.DropHeading(h1, list.Model.Rows.Count));
        Assert.Equal(["#二", "c", "#一", "a", "b"], list.Titles);
        // 键盘等价：上移一组（ui-design §9 第 3 条）。
        list.C.NudgeHeading(h1, -1);
        Assert.Equal(["#一", "a", "b", "#二", "c"], list.Titles);
        store.Undo();
        Assert.Equal(["二", "一"], store.Headings(p).Select(h => h.Title));
        // 核心撤销分组标题的改动时不通知项目页（W1D-REPORT.md「核心的问题」），这里手动重查。
        list.C.ReloadPage();
        Assert.Equal(["#二", "c", "#一", "a", "b"], list.Titles);
        // 正好放在第一个标题那一行之前；到头了再移就什么都不做，也不占一步撤销。（C# 另加。）
        Assert.True(list.C.DropHeading(h1, 0));
        Assert.Equal(["#一", "a", "b", "#二", "c"], list.Titles);
        var revision = store.Revision;
        list.C.NudgeHeading(h1, -1);
        list.C.NudgeHeading(h2, 1);
        Assert.Equal(revision, store.Revision);
    }

    [Fact]
    public void ArchivedHeadingsSectionShowsCountsAndRestores()
    {
        var p = store.CreateProject("p");
        var h = store.CreateHeading("完成的阶段", p);
        store.SetStatus([store.Create("a", V.Heading(h))], ItemStatus.Completed);
        var list = new ListHarness(store, V.Project(p));
        Assert.Equal(["todo.create", "heading.rename", "heading.move", "heading.archive", "heading.convert"], list.C.HeadingActions(h).Select(a => a.Id));
        Assert.True(list.C.HeadingShowsArchiveButton(h));
        store.ArchiveHeading(h, null);
        list.C.ReloadPage();
        Assert.Empty(list.Titles);
        Assert.Equal(["完成的阶段 · 1 项"], list.C.Header.ArchivedHeadings.Select(a => a.Title));
        list.C.RestoreArchivedHeading(h);
        Assert.Equal(["#完成的阶段", "a"], list.Titles);
    }

    [Fact]
    public void TagViewIsReadOnly()
    {
        var tag = store.CreateTag("急");
        store.EditTags([store.Create("A", V.Anytime)], [tag], []);
        ViewID view = new ViewID.Tag(tag);
        Assert.Equal(["A"], new ListHarness(store, view).Titles);
        Assert.False(view.AllowsCreate);
        Assert.False(view.AllowsManualOrder);
    }

    /// 带列表符号的变成清单项；普通的几行照常粘贴。
    [Fact]
    public void PastingAListIntoTheNotesMakesChecklistItemsAsOneUndoStep()
    {
        var t = store.Create("买菜", V.Anytime);
        var c = new ListHarness(store, V.Anytime).C;
        c.ExpandCard(t);
        Assert.True(c.Paste("- 牛奶\n- 鸡蛋", PasteTarget.Notes));
        Assert.False(c.Paste("第一段\n第二段", PasteTarget.Notes));
        Assert.Equal(["牛奶", "鸡蛋"], store.Checklist(t).Select(i => i.Title));
        Assert.Equal("", store.Task(t).Notes);
        Assert.Equal("checklist.add", store.History.UndoCommandId);
        Assert.Equal(["牛奶", "鸡蛋"], c.CardChecklist.Select(i => i.Title));
        store.Undo();
        Assert.Empty(store.Checklist(t));
    }

    /// 审查发现的数据错误：收起 T 的卡片再新建，新卡片里不能还是 T 的清单（在新卡片里勾选会勾到 T）。
    /// 展开哪一行，清单就跟着哪一行；收起后清空。
    [Fact]
    public void ANewCardDoesNotCarryThePreviousCardsChecklist()
    {
        var t = store.Create("打包", V.Anytime);
        var other = store.Create("空的", V.Anytime, t);
        store.AddChecklist(t, ["a", "b", "c"], null);
        var list = new ListHarness(store, V.Anytime);
        var c = list.C;

        c.ExpandCard(t);
        Assert.Equal(["a", "b", "c"], c.CardChecklist.Select(i => i.Title));
        Assert.Equal(3, c.Model.ExpandedChecklistRows);

        c.CollapseCard();
        Assert.Empty(c.CardChecklist);
        Assert.Null(c.Model.ExpandedChecklistRows);

        c.CreateTask();
        var pending = c.Model.ExpandedId!;
        Assert.True(TaskListModel.IsPendingId(pending));
        Assert.Empty(c.CardChecklist);
        Assert.Null(c.Model.ExpandedChecklistRows);
        Assert.Equal(TaskListModel.ExpandedHeight, c.Model.HeightOfRow(list.Row(pending)));

        // 别的任务的卡片显示它自己的（空）清单；选中别的行收起卡片也清空。
        c.CollapseCard();
        c.ExpandCard(other);
        Assert.Empty(c.CardChecklist);
        Assert.Null(c.Model.ExpandedChecklistRows);
        c.ExpandCard(t);
        Assert.Equal(3, c.CardChecklist.Count);
        c.SelectIds([other]);
        Assert.Null(c.Model.ExpandedId);
        Assert.Empty(c.CardChecklist);
    }

    // 分组标题下新建、拖进分组（G2）

    private void AssertHeadingRows(string project, params string[][] titles) => Assert.Equal(titles, store.TitlesBySection(V.Project(project)));

    /// Things：选中分组标题后新建，新任务放在这个分组的最前面；分组还没有任务也一样。
    [Fact]
    public void NewToDoWithAHeadingSelectedGoesFirstInThatHeading()
    {
        var p = store.CreateProject("p");
        var h1 = store.CreateHeading("一", p);
        var h2 = store.CreateHeading("二", p);
        store.Create("a", V.Heading(h1));
        var list = new ListHarness(store, V.Project(p));
        var c = list.C;

        var empty = list.HeadingRow(h2);
        Assert.True(c.CanSelect(empty));
        c.SelectRows([empty]);
        Assert.Equal(h2, c.Model.SelectedHeading);
        c.CreateTask();
        Assert.Equal(empty + 1, list.Row(c.Model.ExpandedId!));
        Assert.Equal(c.Model.Rows[empty].Section, c.Model.Rows[empty + 1].Section);
        list.Type(title: "擦窗");
        c.CollapseCard();
        AssertHeadingRows(p, [], ["a"], ["擦窗"]);

        c.SelectRows([list.HeadingRow(h1)]);
        c.CreateTask();
        list.Type(title: "买胶带");
        c.CollapseCard();
        AssertHeadingRows(p, [], ["买胶带", "a"], ["擦窗"]);
        Assert.Equal(["#一", "买胶带", "a", "#二", "擦窗"], list.Titles);
        store.Undo();
        AssertHeadingRows(p, [], ["a"], ["擦窗"]);
    }

    /// 分组标题的 ··· 菜单第一项是「新建任务」（Things 一样）。
    [Fact]
    public void HeadingMenuNewToDoAddsAtTheTopOfTheHeading()
    {
        var p = store.CreateProject("p");
        var h = store.CreateHeading("打包", p);
        store.Create("装箱", V.Heading(h));
        var list = new ListHarness(store, V.Project(p));
        var header = list.HeadingRow(h);
        Assert.Equal(new HeadingAction("todo.create", "新建任务"), list.C.HeadingActions(h)[0]);
        list.C.PerformHeadingAction("todo.create", h);
        Assert.Equal(header + 1, list.Row(list.Model.ExpandedId!));
        list.Type(title: "买胶带");
        list.C.CollapseCard();
        AssertHeadingRows(p, [], ["买胶带", "装箱"]);
    }

    /// 拖到还没有任务的分组标题上：任务进这个分组；拖回顶部离开分组。
    [Fact]
    public void DroppingOntoAnEmptyHeadingMovesTheToDoIntoIt()
    {
        var p = store.CreateProject("p");
        var a = store.Create("a", V.Project(p));
        store.Create("b", V.Project(p), a);
        var h = store.CreateHeading("空的", p);
        var list = new ListHarness(store, V.Project(p));
        Assert.True(list.Drag([list.Row(a)], list.HeadingRow(h), on: true));
        Assert.Equal(h, store.Task(a).HeadingId);
        AssertHeadingRows(p, ["b"], ["a"]);
        Assert.Equal(["b", "#空的", "a"], list.Titles);
        Assert.True(list.Drag([list.Row(a)], 0));
        Assert.Null(store.Task(a).HeadingId);
        AssertHeadingRows(p, ["a", "b"], []);
    }
}
