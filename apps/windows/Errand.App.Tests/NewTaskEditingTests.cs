// 新建条目时的几次用户报告：停顿后接着打字不能打断输入、收起后行要画出来、行数和控件永远一致（12-20、12-21、12-22 三次崩溃）、
// 组字期间不重载。控件每一步都核对行数（ListHarness）。
// 译自 apps/macos/Tests/ErrandListTests/ 的 NewTaskEditingTests、DoubleClickCrashTests、EntryCrashReproTests，和 ImeTypingTests 里控制器的规则。
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class NewTaskEditingTests
{
    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly RecordingTaskStore store = Recording(D);
    private readonly string first;

    public NewTaskEditingTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        first = store.Create("读苏轼传", V.Today);
    }

    private ListHarness Open() => new(store, V.Today);

    /// 第一次自动保存：新建的任务入库。这一行的 ID 不换成重画，草稿接着用，焦点不动。
    [Fact]
    public void PausingAfterTypingKeepsEditingTheSameDraft()
    {
        var list = Open();
        list.C.Perform("todo.create");
        list.Type(title: "买牛");
        list.Clock.Advance(0.3);
        var id = list.Model.ExpandedId!;
        Assert.False(TaskListModel.IsPendingId(id));
        Assert.Equal("买牛", list.Model.Draft?.Title);
        Assert.Equal(1, list.TitleFocused);
        list.Type(title: "买牛奶");
        list.Clock.Advance(0.3);
        Assert.Equal("买牛奶", store.Task(id).Title);
        Assert.Equal(["买牛奶", "读苏轼传"], list.Titles.Order());
        Assert.Equal(list.Model.Rows.Count, list.RowCount);
    }

    /// 停顿后收起、或打完直接收起（收起和第一次入库是同一步，占位 ID 换成了真实 ID）：那一行要重画成普通的行。
    [Theory]
    [InlineData(true)]
    [InlineData(false)]
    public void ANewTaskIsDrawnAsARowAfterEditingEnds(bool pause)
    {
        var list = Open();
        list.C.Perform("todo.create");
        list.Type(title: "学习英语");
        if (pause) list.Clock.Advance(0.3);
        list.Redrawn.Clear();
        list.C.CollapseCard();
        Assert.Contains(list.RowTitled("学习英语"), list.Redrawn);
        Assert.Null(list.Model.ExpandedId);
        Assert.Equal(1, list.ListFocused);
    }

    /// 核心的变更通知不一定在 Create 返回前到达（不在主线程时异步投递）：没有重查替这一行重画，只能按入库后的新 ID 刷新。
    [Fact]
    public void ANewTaskIsDrawnAsARowWhenTheChangeNoticeArrivesLater()
    {
        var late = new LateNoticeStore(store);
        var list = new ListHarness(late, V.Today);
        list.C.Perform("todo.create");
        list.Type(title: "学习英语");
        list.Redrawn.Clear();
        list.C.CollapseCard();
        var row = list.RowTitled("学习英语");
        Assert.Contains(row, list.Redrawn);
        Assert.False(TaskListModel.IsPendingId(list.Model.Rows[row].Id));
        Assert.Equal(2, list.RowCount);
        late.Deliver();
        Assert.Equal(["学习英语", "读苏轼传"], list.Titles.Order());
    }

    /// 双击的第一下让这一行离开了列表，第二下还带着原来的行号：什么都不做，不越界。
    [Fact]
    public void ADoubleClickOnARowThatJustLeftTheListDoesNotCrash()
    {
        var b = store.Create("B", V.Today, first);
        var list = Open();
        var row = list.Row(b);
        store.Delete([b]);
        Assert.Equal(row, list.Model.Rows.Count);
        list.C.ToggleExpanded(row);
        list.C.ToggleExpanded(-1);
        Assert.Null(list.Model.ExpandedId);
    }

    /// 什么都没输就收起（回车、Esc、点别处）、点别的行、在列表里点：控件也删掉那一行。
    [Fact]
    public void LeavingAnEmptyNewTaskTellsTheList()
    {
        var list = Open();
        foreach (var leave in new Action[] { list.C.CollapseCard, () => list.C.SelectIds([first]), () => list.C.SelectRows([list.Row(first)]) })
        {
            list.Removals.Clear();
            list.C.CreateTask();
            Assert.Equal(2, list.RowCount);
            leave();
            Assert.Equal(1, list.RowCount);
            Assert.Single(list.Model.Rows);
            Assert.False(Assert.Single(list.Removals).Animated);
        }
        Assert.Single(store.Titles(V.Today));
    }

    [Fact]
    public void TypingSeveralNewTasksKeepsListAndModelInStep()
    {
        var list = new ListHarness(store, V.Inbox);
        foreach (var title in new[] { "第一条", "第二条", "第三条", "第四条" })
        {
            list.C.Perform("todo.create");
            Assert.Equal(list.Model.Rows.Count, list.RowCount);
            list.Type(title: title);
            list.C.CollapseCard();
            Assert.Equal(list.Model.Rows.Count, list.RowCount);
        }
        Assert.Equal(["第一条", "第二条", "第三条", "第四条"], store.Titles(V.Inbox));
    }

    /// 组字期间别处来了一次数据变更：不重画正在组字的单元格；组字结束、下一次保存时补上。
    [Fact]
    public void AStoreChangeWhileComposingIsDeferredUntilTheNextSave()
    {
        var list = Open();
        list.C.ExpandCard(first);
        var reloads = list.Reloads;
        list.IsComposing = true;
        store.Create("别处新建", V.Today);
        list.C.CommitDraft();
        Assert.Equal(reloads, list.Reloads);
        Assert.DoesNotContain("别处新建", list.Titles);

        list.IsComposing = false;
        list.Type(title: "读苏轼传你");
        list.Clock.Advance(0.3);
        Assert.Contains("别处新建", list.Titles);
        Assert.Equal("读苏轼传你", store.Task(first).Title);
        Assert.Equal(first, list.Model.ExpandedId);
    }

    /// 组完字什么也没改：没有东西要存，推迟的那次重查也要补上。（C# 另加。）
    [Fact]
    public void ADeferredReloadHappensEvenWhenThereIsNothingToSave()
    {
        var list = Open();
        list.C.ExpandCard(first);
        list.IsComposing = true;
        store.Create("别处新建", V.Today);
        list.IsComposing = false;
        list.C.CommitDraft();
        Assert.Contains("别处新建", list.Titles);
    }

    /// 笔记（N31）：新建笔记，第一次有内容时按笔记入库。（C# 另加：Mac 在应用层测试里。）
    [Fact]
    public void ANewNoteIsStoredAsANote()
    {
        var list = Open();
        list.C.Perform("note.create");
        Assert.True(list.Model.Rows[list.Row(list.Model.ExpandedId!)].IsNote);
        Assert.False(list.C.CardHasChecklist);
        list.Type(notes: "想法");
        list.C.CollapseCard();
        Assert.True(store.Task(list.C.Selection[0]).IsNote);
    }

    /// 备注多了一行，卡片跟着变高；标签、日期、清单行也算进去。（C# 另加：Mac 用真的排版量，见 NotesHeightTests。）
    [Fact]
    public void TheCardHeightFollowsItsContents()
    {
        var list = Open();
        list.C.ExpandCard(first);
        var row = list.Row(first);
        var height = list.Model.HeightOfRow(row);
        list.Resized.Clear();
        list.Type(notes: "一\n二\n三");
        Assert.Equal([row], list.Resized);
        Assert.Equal(height + 2 * TaskListModel.NotesLineHeight, list.Model.HeightOfRow(row));
        list.C.AddChecklist(["甲", "乙"]);
        Assert.Equal(2, list.Model.ExpandedChecklistRows);
        Assert.Equal(height + 2 * TaskListModel.NotesLineHeight + 2 * TaskListModel.ChecklistRowHeight, list.Model.HeightOfRow(row));
        list.C.ChecklistPending = new PendingChecklistItem(null);
        Assert.Equal(3, list.Model.ExpandedChecklistRows);
        store.SetDeadline([first], D);
        Assert.Equal(2, list.Model.ExpandedDateRows);
        list.C.CreateTag(first, "急");
        Assert.Equal(1, list.Model.ExpandedTagLines);
        list.C.CollapseCard();
        Assert.Null(list.C.ChecklistPending);
        Assert.Equal(TaskListModel.RowHeight, list.Model.HeightOfRow(row));
    }

    /// 重查换了行、还没重画时，不能按新的行号告诉控件高度变了（ListHarness 会当场失败）。（C# 另加。）
    [Fact]
    public void AReloadThatAlsoChangesTheCardNeverReportsAStaleRow()
    {
        store.SetDeadline([first], D);
        var list = Open();
        list.C.ExpandCard(first);
        list.C.CreateTask();
        list.C.CollapseCard();
        list.C.ExpandCard(first);
        store.Inner.ConvertToProjects([first]);
        Assert.Equal(list.Model.Rows.Count, list.RowCount);
    }

    /// 把变更通知攒着，等测试来投递。其余调用原样转给核心。
    private sealed class LateNoticeStore(RecordingTaskStore inner) : ITaskStore
    {
        private readonly List<Action> pending = [];

        public void Deliver()
        {
            foreach (var notice in pending.ToArray()) notice();
            pending.Clear();
        }

        public LocalDay Today => inner.Today;
        public ViewResult Query(ViewID view) => inner.Query(view);
        public SidebarSnapshot Sidebar() => inner.Sidebar();
        public string Create(string title, string notes, ViewID view, string? after) => inner.Create(title, notes, view, after);
        public void Edit(string id, string? title, string? notes) => inner.Edit(id, title, notes);
        public void SetStatus(IReadOnlyList<string> ids, ItemStatus status) => inner.SetStatus(ids, status);
        public void SetWhen(IReadOnlyList<string> ids, When when) => inner.SetWhen(ids, when);
        public void SetDeadline(IReadOnlyList<string> ids, LocalDay? deadline) => inner.SetDeadline(ids, deadline);
        public void Move(IReadOnlyList<string> ids, ViewID view, TaskSectionKind section, string? after, string? before) =>
            inner.Move(ids, view, section, after, before);
        public void Move(IReadOnlyList<string> ids, MoveDestination destination) => inner.Move(ids, destination);
        public void ArchiveCompleted() => inner.ArchiveCompleted();
        public ulong Subscribe(Action<StoreChange> listener) => inner.Subscribe(change => pending.Add(() => listener(change)));
        public bool Unsubscribe(ulong token) => inner.Unsubscribe(token);
    }
}
