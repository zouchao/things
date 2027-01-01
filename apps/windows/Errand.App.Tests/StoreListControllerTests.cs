// 接数据源的列表控制器：
// - 键盘与拖拽等价：KeyboardMoveLeavesTheStoreExactlyAsTheEquivalentDrag 等；
// - 切列表和多选不丢编辑：TitleEditCommitsOnceToTheOriginalTaskWhenSwitchingLists 等。
// 译自 apps/macos/Tests/ErrandListTests/StoreListControllerTests.swift；按键改为命令 ID，控件是 ListHarness。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class StoreListControllerTests
{
    public StoreListControllerTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);

    private sealed record Fixture(RecordingTaskStore Store, ListHarness List, string Project, string[] Ids)
    {
        public TaskListController C => List.C;
        public IEnumerable<string> ProjectTitles => Store.Titles(V.Project(Project));
    }

    /// 项目 P 里有 A…E，都排在今天；收件箱另有 X。
    private static Fixture Open(ViewID? view = null)
    {
        var store = Recording(D);
        var p = store.CreateProject("P");
        List<string> ids = [];
        foreach (var title in "ABCDE") ids.Add(store.Create(title.ToString(), V.Project(p), ids.LastOrDefault()));
        store.Create("X", V.Inbox);
        store.SetWhen(ids, On(D));
        return new Fixture(store, new ListHarness(store, view ?? V.Project(p)), p, [.. ids]);
    }

    // 键盘与拖拽等价

    [Fact]
    public void KeyboardMoveLeavesTheStoreExactlyAsTheEquivalentDrag()
    {
        var dragged = Open();
        Assert.True(dragged.List.Drag([3], 1));

        var keyed = Open();
        keyed.C.SelectRows([3]);
        keyed.C.Perform("todo.move_up");
        keyed.C.Perform("todo.move_up");

        Assert.Equal(["A", "D", "B", "C", "E"], dragged.ProjectTitles);
        Assert.Equal(dragged.ProjectTitles, keyed.ProjectTitles);
        Assert.Equal([1], keyed.C.SelectedRowIndexes);
        Assert.Equal([1], dragged.C.SelectedRowIndexes);
        Assert.Equal("D，第 2 项，共 5 项", keyed.C.LastAnnouncement);
        Assert.Equal(keyed.C.LastAnnouncement, dragged.C.LastAnnouncement);
    }

    [Fact]
    public void MoveToTopAndBottomMatchDraggingToTheEnds()
    {
        var keyed = Open();
        keyed.C.SelectRows([1, 3]);
        keyed.C.Perform("todo.move_bottom");
        var dragged = Open();
        Assert.True(dragged.List.Drag([1, 3], 5));
        Assert.Equal(["A", "C", "E", "B", "D"], keyed.ProjectTitles);
        Assert.Equal(dragged.ProjectTitles, keyed.ProjectTitles);
        Assert.Equal([3, 4], keyed.C.SelectedRowIndexes);

        keyed.C.Perform("todo.move_top");
        Assert.Equal(["B", "D", "A", "C", "E"], keyed.ProjectTitles);
        Assert.Equal("已移动 2 项，B，第 1 项，共 5 项", keyed.C.LastAnnouncement);
    }

    [Fact]
    public void KeyboardIntoEveningMatchesDraggingUnderTheEveningHeader()
    {
        var keyed = Open(V.Today);
        keyed.Store.SetWhen([keyed.Ids[4]], On(D, evening: true));
        Assert.Equal([TaskListRowKind.Task, TaskListRowKind.Task, TaskListRowKind.Task, TaskListRowKind.Task, TaskListRowKind.Header, TaskListRowKind.Task],
            keyed.C.Model.Rows.Select(r => r.Kind));
        keyed.C.SelectRows([3]);
        keyed.C.Perform("todo.move_down");

        var dragged = Open(V.Today);
        dragged.Store.SetWhen([dragged.Ids[4]], On(D, evening: true));
        Assert.True(dragged.List.Drag([3], 5));

        foreach (var f in new[] { keyed, dragged })
        {
            Assert.Equal(On(D, evening: true), f.Store.Task(f.Ids[3]).When);
            Assert.Equal([["A", "B", "C"], ["D", "E"]], f.Store.TitlesBySection(V.Today));
        }
        Assert.Equal("D，今晚第 1 项，共 2 项", keyed.C.LastAnnouncement);
    }

    [Fact]
    public void ReorderingTodayDoesNotChangeTheProjectOrder()
    {
        var f = Open(V.Today);
        f.C.SelectRows([4]);
        f.C.Perform("todo.move_top");
        Assert.Equal(["E", "A", "B", "C", "D"], f.Store.Titles(V.Today));
        Assert.Equal(["A", "B", "C", "D", "E"], f.ProjectTitles);
    }

    [Fact]
    public void DroppingIntoAnUpcomingDayReschedulesEverySelectedTask()
    {
        var f = Open(V.Upcoming);
        string a = f.Ids[0], b = f.Ids[1], c = f.Ids[2];
        f.Store.SetWhen([a], On(D.AddingDays(1)));
        f.Store.SetWhen([c], On(D.AddingDays(2)));
        f.Store.SetWhen([b], On(D.AddingDays(3)));
        // 明天 | A | 12月20日 | C | 12月21日 | B（只显示有任务的日子，G2）
        Assert.True(f.List.Drag([f.List.Row(a), f.List.Row(b)], f.List.Row($"header:day:{D.AddingDays(2)}") + 1));
        Assert.Equal(On(D.AddingDays(2)), f.Store.Task(a).When);
        Assert.Equal(On(D.AddingDays(2)), f.Store.Task(b).When);
    }

    [Fact]
    public void DropOnAHeaderGoesToTheTopOfThatGroup()
    {
        var f = Open(V.Today);
        f.Store.SetWhen([f.Ids[4]], On(D, evening: true));
        Assert.Equal(5, f.C.ValidateDrop([f.Ids[0]], 4, on: true));
        Assert.Equal(new TaskSectionKind.Evening(), f.C.DropSection);
        Assert.Equal([4], f.List.Redrawn);
        f.C.EndDrag();
        Assert.Null(f.C.DropSection);
    }

    [Fact]
    public void ReadOnlyListsRefuseDrops()
    {
        var f = Open(V.Trash);
        Assert.Null(f.C.ValidateDrop([f.Ids[0]], 0));
    }

    // 切列表和多选不丢编辑（UX02）

    /// 停输保存还没触发：只靠切列表提交。
    [Fact]
    public void TitleEditCommitsOnceToTheOriginalTaskWhenSwitchingLists()
    {
        var f = Open();
        f.C.SelectRows([1]);
        f.C.Perform("todo.open");
        f.List.Type(title: "B 改过");

        f.C.Show(V.Inbox);

        Assert.Equal([new RecordingTaskStore.EditRecord(f.Ids[1], "B 改过", null)], f.Store.Edits);
        Assert.Equal(["X"], f.Store.Titles(V.Inbox));
        Assert.Null(f.C.Model.ExpandedId);

        f.C.Show(V.Project(f.Project));
        Assert.Equal(["A", "B 改过", "C", "D", "E"], f.List.TaskTitles);
        Assert.Single(f.Store.Edits);
    }

    [Fact]
    public void NotesEditCommitsOnceWhenExtendingTheSelection()
    {
        var f = Open();
        f.C.SelectRows([2]);
        f.C.ExpandCard(f.Ids[2]);
        f.List.Type(notes: "带上钥匙");

        f.C.SelectRows([2, 3]);

        Assert.Equal([new RecordingTaskStore.EditRecord(f.Ids[2], null, "带上钥匙")], f.Store.Edits);
        Assert.Null(f.C.Model.ExpandedId);
        AssertSet([f.Ids[2], f.Ids[3]], f.C.Model.SelectedIds);
        Assert.Equal("", f.Store.Task(f.Ids[3]).Notes);
        // 之后再收起、再切列表都不会再提交
        f.C.CollapseCard();
        f.C.Show(V.Inbox);
        Assert.Single(f.Store.Edits);
    }

    [Fact]
    public void TypingPauseSavesOnceAndLaterSwitchDoesNotResave()
    {
        var f = Open();
        f.C.ExpandCard(f.Ids[0]);
        f.List.Type(title: "A0");
        f.List.Clock.Advance(0.2);
        f.List.Type(title: "A1");
        f.List.Clock.Advance(0.2);
        Assert.Empty(f.Store.Edits);
        f.List.Clock.Advance(0.1);
        Assert.Equal(["A1"], f.Store.Edits.Select(e => e.Title));
        f.List.Clock.Advance(5);
        f.C.Show(V.Inbox);
        Assert.Single(f.Store.Edits);
    }

    /// 别处的改动触发重查。
    [Fact]
    public void CardKeepsTheDraftWhenTheStoreRefreshesTheList()
    {
        var f = Open();
        f.C.ExpandCard(f.Ids[0]);
        f.List.Type(title: "A 草稿");

        f.Store.SetStatus([f.Ids[4]], ItemStatus.Completed);

        Assert.Equal(f.Ids[0], f.C.Model.ExpandedId);
        Assert.Equal("A 草稿", f.C.Model.Draft?.Title);
        Assert.Empty(f.Store.Edits);
    }

    /// 清除排期回随时（§2.2），不回收件箱。
    [Fact]
    public void RemovingTheWhenRowSendsTheTaskToAnytime()
    {
        var f = Open();
        f.C.ExpandCard(f.Ids[0]);
        Assert.Equal(1, f.C.Model.ExpandedDateRows);
        f.C.ClearWhen(f.Ids[0]);
        Assert.Equal(new When.Anytime(), f.Store.Task(f.Ids[0]).When);
        Assert.Equal(0, f.C.Model.ExpandedDateRows);
    }

    // 多选与批量（T09）

    [Fact]
    public void CompletingTheWholeSelectionIsOneCommandAndAgainReopens()
    {
        var f = Open();
        f.C.SelectRows([0, 2]);
        var before = f.Store.CommandCount;
        f.C.Perform("todo.complete");
        Assert.Equal(before + 1, f.Store.CommandCount);
        Assert.Equal(ItemStatus.Completed, f.Store.Task(f.Ids[0]).Status);
        Assert.Equal(ItemStatus.Completed, f.Store.Task(f.Ids[2]).Status);
        Assert.Equal(ItemStatus.Open, f.Store.Task(f.Ids[1]).Status);
        Assert.Equal([0, 2], f.C.SelectedRowIndexes);

        f.C.Perform("todo.complete");
        Assert.Equal(ItemStatus.Open, f.Store.Task(f.Ids[0]).Status);
    }

    [Fact]
    public void DeleteMovesSelectionToTrashAndSelectsTheNextRow()
    {
        var f = Open();
        f.C.SelectRows([1, 2]);
        f.C.Perform("todo.delete");
        Assert.Equal(["A", "D", "E"], f.ProjectTitles);
        AssertSet(["B", "C"], f.Store.Titles(V.Trash));
        AssertSet([f.Ids[3]], f.C.Model.SelectedIds);
        Assert.Equal("已删除 2 项", f.C.LastAnnouncement);
    }

    [Fact]
    public void CreateGoesBelowTheSelectionAndOpensTheCard()
    {
        var f = Open();
        f.C.SelectRows([1]);
        f.C.Perform("todo.create");
        var rows = f.C.Model.TaskRows.ToArray();
        Assert.Equal(6, rows.Length);
        Assert.Equal("", rows[2].Title);
        Assert.Equal(rows[2].Id, f.C.Model.ExpandedId);
        Assert.Equal(1, f.List.TitleFocused);
    }

    /// UX01：新建后什么都没写就收起，不入库、不占撤销；写了标题才建，而且只建一次、插在选中行下面。
    [Fact]
    public void BlankNewTaskIsNotStoredAndTypedOneIsCreatedOnceBelowTheSelection()
    {
        var f = Open();
        var before = f.Store.CommandCount;
        f.C.SelectRows([1]);
        f.C.Perform("todo.create");
        f.C.CollapseCard();
        Assert.Equal(before, f.Store.CommandCount);
        Assert.Equal(5, f.C.Model.TaskRows.Count());
        Assert.Equal(5, f.List.RowCount);
        Assert.NotEqual("todo.create", f.Store.Inner.History.UndoCommandId);

        f.C.SelectRows([1]);
        f.C.Perform("todo.create");
        f.List.Type(title: "新的");
        f.C.CollapseCard();
        Assert.Equal(before + 1, f.Store.CommandCount);
        Assert.Equal(["A", "B", "新的", "C", "D", "E"], f.ProjectTitles);
        Assert.Equal(["A", "B", "新的", "C", "D", "E"], f.List.TaskTitles);
        f.C.Show(V.Inbox);
        Assert.Equal(before + 1, f.Store.CommandCount);
    }

    [Fact]
    public void MoveAsksForTheMovePopoverWithTheSelection()
    {
        var f = Open();
        IReadOnlyList<string> requested = [];
        f.C.OnRequestMove = ids => requested = ids;
        f.C.SelectRows([3, 1]);
        f.C.Perform("todo.move");
        Assert.Equal([f.Ids[1], f.Ids[3]], requested);
    }

    [Fact]
    public void FailedCommandReportsAndRestoresTheStoreOrder()
    {
        var f = Open();
        f.C.Move([f.Ids[0]], new MoveDestination.Project("missing"));
        Assert.Single(f.List.Errors);
        Assert.Equal(["A", "B", "C", "D", "E"], f.List.TaskTitles);
    }

    [Fact]
    public void DetachStopsListening()
    {
        var f = Open();
        f.C.Detach();
        f.Store.Create("后来", V.Project(f.Project));
        Assert.Equal(5, f.C.Model.TaskRows.Count());
    }

    // 与命令目录对齐

    [Fact]
    public void EveryListCommandIdExistsInTheCoreCatalog() =>
        Assert.Subset(CommandCatalog.Shared.Commands.Select(c => c.Id).ToHashSet(), TaskListController.CommandIds.ToHashSet());

    /// 每个登记的命令都真的有人做；没登记的不认领。
    [Fact]
    public void EveryRegisteredCommandIsPerformedAndOthersAreNot()
    {
        foreach (var id in TaskListController.CommandIds) Assert.True(Open().C.Perform(id), id);
        Assert.False(Open().C.Perform("nav.today"));
    }

    /// 选第一项、最后一项，逐行和到头的扩展选择（C# 另加：Mac 在 AppKit 的键盘测试里顺带覆盖）。
    [Fact]
    public void SelectionCommandsExtendFromTheCurrentSelection()
    {
        var f = Open();
        int[] After(string command)
        {
            f.C.Perform(command);
            return [.. f.C.SelectedRowIndexes];
        }
        Assert.Equal([4], After("select.extend_up"));
        Assert.Equal([3, 4], After("select.extend_up"));
        Assert.Equal([0], After("select.first"));
        Assert.Equal([0, 1], After("select.extend_down"));
        Assert.Equal([1, 2, 3, 4], Select(f, 1, "select.extend_bottom"));
        Assert.Equal([0, 1, 2, 3], Select(f, 3, "select.extend_top"));
        Assert.Equal([4], After("select.last"));
        Assert.Equal([0, 1, 2, 3, 4], After("select.all"));
    }

    private static int[] Select(Fixture f, int row, string command)
    {
        f.C.SelectRows([row]);
        f.C.Perform(command);
        return [.. f.C.SelectedRowIndexes];
    }
}
