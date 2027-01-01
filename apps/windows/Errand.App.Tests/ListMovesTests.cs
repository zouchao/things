// 列表控制器里 Mac 放在应用层测试中的规则：跨窗口拖放（N3）、「已移出」（I2）、分组标题原地起名（N4）、多标签筛选（N44）、
// 列表不在了（N33）、行菜单、转换和拷贝。两个窗口就是两个控制器接同一个数据源。
// 译自 apps/macos/Tests/ErrandAppTests/ 的 CrossWindowDragTests、MoveMenuTests、InPlaceNamingTests（分组标题）、MultiTagFilterTests、
// MissingListTests、ListNotesTests、ConvertToProjectTests、CopyAsTests 中控制器的那部分；窗口、菜单、弹窗、焦点归 A2w。
using System.Reflection;
using System.Runtime.ExceptionServices;
using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class CrossWindowDragTests
{
    public CrossWindowDragTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    private ListHarness Open(ViewID view) => new(store, view);

    /// 把别的窗口里的 `ids` 放到 `b` 的第 `row` 行之前（`on`：正好在那一行上）：先问能不能放。
    private static bool Drop(ListHarness b, string[] ids, int row, bool on = false) =>
        b.C.ValidateDrop(ids, row, on) is { } target && b.C.AcceptDrop(ids, target);

    [Fact]
    public void AnInboxToDoDroppedBetweenTwoProjectRowsMovesThereAndLeavesTheInbox()
    {
        var p = store.CreateProject("搬家");
        var car = store.Create("订车", V.Project(p));
        var deposit = store.Create("退押金", V.Project(p), car);
        var tape = store.Create("买胶带", V.Inbox);
        ListHarness a = Open(V.Inbox), b = Open(V.Project(p));
        Assert.True(Drop(b, [tape], b.Row(deposit)));
        Assert.Equal(["订车", "买胶带", "退押金"], b.Titles);
        Assert.Equal((new Container.Project(p), new When.Anytime()), (store.Task(tape).Container, store.Task(tape).When));
        Assert.Empty(a.Titles);
    }

    /// 放在分组标题上 = 这个分组的最前面。
    [Fact]
    public void DroppingOnAHeadingPutsTheToDoUnderThatHeading()
    {
        var p = store.CreateProject("搬家");
        var h = store.CreateHeading("打包", p);
        store.Create("装箱", V.Heading(h));
        var tape = store.Create("买胶带", V.Inbox);
        var b = Open(V.Project(p));
        Assert.True(Drop(b, [tape], b.HeadingRow(h), on: true));
        Assert.Equal(h, store.Task(tape).HeadingId);
        Assert.Equal(["买胶带", "装箱"], store.Titles(V.Heading(h)));
    }

    [Fact]
    public void DroppingIntoTodaySetsTodayAndIntoThisEveningSetsThisEvening()
    {
        var walk = store.Create("遛狗", V.Today);
        var night = store.Create("看电影", V.Today);
        store.SetWhen([night], On(D, evening: true));
        string x = store.Create("买菜", V.Anytime), y = store.Create("读书", V.Someday);
        ListHarness a = Open(V.Anytime), s = Open(V.Someday), b = Open(V.Today);

        Assert.True(Drop(b, [x], b.Row(walk)));
        Assert.Equal(On(D), store.Task(x).When);
        Assert.Equal(["买菜", "遛狗", "看电影"], b.TaskTitles);
        Assert.True(a.Model.Rows[a.Row(x)].ShowsTodayStar);

        Assert.True(Drop(b, [y], b.Row(night) + 1));
        Assert.Equal(On(D, evening: true), store.Task(y).When);
        Assert.Equal(["买菜", "遛狗", "看电影", "读书"], b.TaskTitles);
        Assert.Empty(s.Titles);
    }

    /// 分组的今天内拖动（K4）只改日期不改归属，跨窗口一样。
    [Fact]
    public void InAGroupedTodayADropOnlyChangesTheDate()
    {
        var chores = store.Create("倒垃圾", V.Area(store.CreateArea("家")));
        store.SetWhen([chores], On(D));
        store.SetGroupToday(true);
        var x = store.Create("买菜", V.Inbox);
        var b = Open(V.Today);
        Assert.True(Drop(b, [x], b.Row(chores) + 1));
        Assert.Equal((On(D), new Container.None()), (store.Task(x).When, store.Task(x).Container));
        Assert.Contains("买菜", b.Titles);
    }

    [Fact]
    public void DroppingIntoSomedaySetsSomedayAtThatPlace()
    {
        var one = store.Create("学意大利语", V.Someday);
        var two = store.Create("学吉他", V.Someday, one);
        var x = store.Create("买菜", V.Today);
        ListHarness a = Open(V.Today), b = Open(V.Someday);
        Assert.True(Drop(b, [x], b.Row(two)));
        Assert.Equal(new When.Someday(), store.Task(x).When);
        Assert.Equal(["学意大利语", "买菜", "学吉他"], b.Titles);
        Assert.Empty(a.Titles);
    }

    [Fact]
    public void DroppingIntoAnAnytimeAreaGroupSetsAnytimeAndMovesItIntoTheArea()
    {
        var area = store.CreateArea("家");
        var fix = store.Create("修水管", V.Area(area));
        var x = store.Create("读书", V.Someday);
        var b = Open(V.Anytime);
        Assert.True(Drop(b, [x], b.Row(fix) + 1));
        Assert.Equal((new When.Anytime(), new Container.Area(area)), (store.Task(x).When, store.Task(x).Container));
    }

    [Fact]
    public void DroppingIntoAnUpcomingDayGivesItThatDay()
    {
        var later = store.Create("交房租", V.Anytime);
        store.SetWhen([later], On(D.AddingDays(3)));
        var x = store.Create("买菜", V.Inbox);
        ListHarness a = Open(V.Inbox), b = Open(V.Upcoming);
        Assert.True(Drop(b, [x], b.Row(later) + 1));
        Assert.Equal(On(D.AddingDays(3)), store.Task(x).When);
        Assert.Empty(a.Titles);
    }

    [Fact]
    public void DroppingIntoAnAreaMovesItIntoTheAreaWithNoProject()
    {
        var area = store.CreateArea("家");
        var fix = store.Create("修水管", V.Area(area));
        var p = store.CreateProject("搬家");
        var x = store.Create("订车", V.Project(p));
        ListHarness a = Open(V.Project(p)), b = Open(V.Area(area));
        Assert.True(Drop(b, [x], b.Row(fix)));
        Assert.Equal(new Container.Area(area), store.Task(x).Container);
        Assert.Equal(["订车", "修水管"], b.Titles);
        Assert.Empty(a.Titles);
    }

    [Fact]
    public void SeveralRowsGoInOneDropAndOneUndoRestoresThemAll()
    {
        var p = store.CreateProject("搬家");
        var car = store.Create("订车", V.Project(p));
        var x = store.Create("买胶带", V.Inbox);
        var y = store.Create("买纸箱", V.Inbox, x);
        store.Create("留着", V.Inbox, y);
        ListHarness a = Open(V.Inbox), b = Open(V.Project(p));
        Assert.True(Drop(b, [x, y], b.Row(car) + 1));
        Assert.Equal(["订车", "买胶带", "买纸箱"], b.Titles);
        Assert.Equal(["留着"], a.Titles);
        Assert.Equal([x, y], b.C.Selection);
        store.Undo();
        Assert.Equal(["买胶带", "买纸箱", "留着"], a.Titles);
        Assert.Equal(["订车"], b.Titles);
        Assert.Equal(new When.Inbox(), store.Task(x).When);
    }

    [Fact]
    public void LogbookTrashAndFilteredViewsRefuseTheDrop()
    {
        var done = store.Create("已完成", V.Anytime);
        store.SetStatus([done], ItemStatus.Completed);
        store.ArchiveCompleted();
        store.Delete([store.Create("删掉", V.Anytime)]);
        var tag = store.CreateTag("跑腿", [store.Create("取快递", V.Anytime)]);
        var x = store.Create("买菜", V.Inbox);
        foreach (var view in new[] { V.Logbook, V.Trash, new ViewID.Tag(tag), V.Repeating, V.Deadlines, V.AllProjects })
            Assert.False(Drop(Open(view), [x], 0), view.ToString());
        Assert.Equal(new When.Inbox(), store.Task(x).When);
    }

    [Fact]
    public void DraggingWithinOneListStillOnlyReorders()
    {
        var a = store.Create("一", V.Inbox);
        var b = store.Create("二", V.Inbox, a);
        store.Create("三", V.Inbox, b);
        var list = Open(V.Inbox);
        Assert.True(Drop(list, [a], list.Row(b) + 1));
        Assert.Equal(["二", "一", "三"], list.Titles);
        Assert.Equal(["二", "一", "三"], store.Titles(V.Inbox));
        Assert.Equal((new When.Inbox(), new Container.None()), (store.Task(a).When, store.Task(a).Container));
    }

    /// 项目行只能拖到侧边栏的领域上（K4）；列表里不收项目。
    [Fact]
    public void AProjectRowFromAnotherWindowIsNotDroppedIntoAList()
    {
        var p = store.CreateProject("搬家");
        store.SetWhen([p], new When.Someday());
        var item = store.Create("买菜", V.Inbox);
        var b = Open(V.Inbox);
        Assert.False(Drop(b, [p], b.Row(item)));
        Assert.False(b.C.AcceptDrop([p], 0));
        Assert.False(b.C.AcceptDrop(["没有这一项"], 0));
        Assert.Equal(new When.Someday(), store.Task(p).When);
    }

    /// 计划里拖到另一天，重复的要先问（N27）：先不播报，答了以后外层再播报。
    [Fact]
    public void ADropThatHasToAskDoesNotAnnounceYet()
    {
        string a = store.Create("a", V.Anytime), b = store.Create("b", V.Anytime);
        store.SetWhen([a], On(D.AddingDays(2)));
        store.SetWhen([b], On(D.AddingDays(4)));
        var list = Open(V.Upcoming);
        (string, RedateTarget)? asked = null;
        list.C.OnRedateDropped = (ids, target) =>
        {
            asked = (Assert.Single(ids), target);
            return false;
        };
        Assert.True(list.Drag([list.Row(a)], list.Row(b)));
        Assert.Equal((a, new RedateTarget.When(On(D.AddingDays(4)))), asked);
        Assert.Null(list.C.LastAnnouncement);
        Assert.Equal(On(D.AddingDays(2)), store.Task(a).When);
        list.C.ReloadPage();
        Assert.Equal(["#12月20日 周日", "a", "#12月22日 周二", "b"], list.Titles);
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class MovedOutTests
{
    public MovedOutTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    private ListHarness Open(ViewID view) => new(store, view);
    private string[] Inbox(params string[] titles) => [.. titles.Select(t => store.Create(t, V.Inbox))];

    [Fact]
    public void MovingSeveralLeavesALineWhereTheyWere()
    {
        var rome = store.CreateProject("罗马度假");
        var ids = Inbox("a", "b", "c");
        var list = Open(V.Inbox);
        list.C.SelectIds(ids[..2]);
        Assert.Null(list.C.Move(list.C.Selection, new MoveTarget.Project(rome)));
        Assert.Equal(ids[..2], store.Ids(V.Project(rome)));
        Assert.Equal(["!2 项已移出收件箱", "c"], list.Outline);
        Assert.Equal("已移动 2 项", list.C.LastAnnouncement);
        store.Undo();
        Assert.Equal(ids, store.Ids(V.Inbox));
    }

    /// 重载留着它；点「好」、下一个操作、过几秒、换列表都去掉。还在这个列表里的不出现。
    [Fact]
    public void TheLineStaysThroughAReloadAndGoesAwayOnOkOnTheNextActionAndByItself()
    {
        var p = store.CreateProject("树屋");
        var ids = Inbox("a", "b", "c", "d");
        var list = Open(V.Inbox);
        list.C.Move([ids[1]], new MoveTarget.Project(p));
        Assert.Equal("1 项已移出收件箱", list.C.MovedOutTitle);
        store.Edit(ids[0], "a2", null);
        Assert.Equal(["a2", "!1 项已移出收件箱", "c", "d"], list.Outline);
        list.C.DismissMovedOut();
        Assert.Equal(["a2", "c", "d"], list.Outline);

        list.C.Move([ids[2]], new MoveTarget.Project(p));
        list.C.SelectIds([ids[0]]);
        list.C.Perform("todo.move_down");
        Assert.Null(list.C.MovedOutTitle);

        list.C.Move([ids[0]], new MoveTarget.Project(p));
        list.Clock.Advance(3.9);
        Assert.NotNull(list.C.MovedOutTitle);
        list.Clock.Advance(0.1);
        Assert.Equal(["d"], list.Outline);

        list.C.Move([ids[3]], new MoveTarget.Project(p));
        list.C.Show(V.Project(p));
        Assert.Null(list.C.MovedOutTitle);
        list.C.Move([ids[0]], new MoveTarget.Heading(store.CreateHeading("准备", p), p));
        Assert.Null(list.C.MovedOutTitle);
    }

    [Fact]
    public void MovingIntoANewProjectReturnsIt()
    {
        var ids = Inbox("a");
        var list = Open(V.Inbox);
        var created = list.C.Move(ids, new MoveTarget.NewProject("Build a treehouse"));
        Assert.Equal("Build a treehouse", store.Sidebar().Projects.Single(p => p.Id == created).Title);
        Assert.Equal(ids, store.Ids(V.Project(created!)));
        Assert.Equal(V.Inbox, list.C.CurrentView);
        store.Undo();
        Assert.Empty(store.Sidebar().Projects);
        Assert.Equal(ids, store.Ids(V.Inbox));
    }

    /// 名字用列表自己的（领域「工作」）；计划日期留着。
    [Fact]
    public void RemovingFromAnAreaNamesTheAreaAndKeepsTheDate()
    {
        var work = store.CreateArea("工作");
        var b = store.Create("b", V.Area(work));
        store.SetWhen([b], On(D));
        var list = Open(V.Area(work));
        list.C.Move([b], new MoveTarget.NoProject());
        Assert.Equal((new Container.None(), On(D)), (store.Task(b).Container, store.Task(b).When));
        Assert.Equal("1 项已移出工作", list.C.MovedOutTitle);
    }

    /// 转换为项目：新项目从不在收件箱里，原来的位置上说一声；还看得见的就选中它们，不说。
    [Fact]
    public void ConvertingSeveralSaysWhereTheyWentOnlyWhenTheyLeave()
    {
        var ids = Inbox("a", "b", "c");
        var inbox = Open(V.Inbox);
        inbox.C.SelectIds(ids[1..]);
        inbox.C.Convert(ids[1..], () => store.ConvertToProjects(ids[1..]));
        Assert.Equal(["a", "!已将 2 个任务转换为项目"], inbox.Outline);
        Assert.Empty(inbox.C.Selection);

        var home = store.CreateArea("家");
        var d = store.Create("d", V.Area(home));
        var e = store.Create("e", V.Area(home), d);
        var area = Open(V.Area(home));
        area.C.Convert([d, e], () => store.ConvertToProjects([d, e]));
        Assert.Null(area.C.MovedOutTitle);
        AssertSet([d, e], area.C.Selection);
        Assert.Equal("已将 2 个任务转换为项目", area.C.LastAnnouncement);
    }

    /// 卡片开着时转换为笔记：清单写进了备注，开着的草稿还是旧备注。所以先存好、收起卡片。
    [Fact]
    public void ConvertingAnOpenCardKeepsWhatWasTypedAndTheChecklist()
    {
        var t = store.Create("合同", V.Anytime);
        store.AddChecklist(t, ["甲方"], null);
        var list = Open(V.Anytime);
        list.C.ExpandCard(t);
        list.Type(notes: "刚打的字");
        list.C.ConvertInPlace([t], "说一声", () => store.ConvertToNote([t]));
        Assert.Equal("刚打的字\n- [ ] 甲方", store.Task(t).Notes);
        Assert.Null(list.Model.ExpandedId);
        Assert.Equal([t], list.C.Selection);
        Assert.Equal("说一声", list.C.LastAnnouncement);
        // 转换的不是选中的那一项：转完选中它。
        var other = store.Create("别的", V.Anytime, t);
        list.C.SelectIds([t]);
        list.C.ConvertInPlace([other], "", () => store.ConvertToNote([other]));
        Assert.Equal([other], list.C.Selection);
    }

    /// 混着笔记的选择：完成跳过笔记（N31），笔记不离开、不算进播报。
    [Fact]
    public void CompletingAMixedSelectionLeavesTheNotes()
    {
        store.SetLogMode(LogMode.Immediate);
        var t = store.Create("t", V.Anytime);
        var n = store.CreateNote("n", "", V.Anytime, t);
        var list = Open(V.Anytime);
        list.C.SelectIds([t, n]);
        list.C.Perform("todo.complete");
        Assert.Equal((ItemStatus.Completed, ItemStatus.Open), (store.Task(t).Status, store.Task(n).Status));
        Assert.Equal([t], list.Model.Leaving.Select(r => r.Id));
        Assert.Equal("已完成 t", list.C.LastAnnouncement);
        list.C.ToggleStatus([n], cancel: false);
        Assert.Equal(ItemStatus.Open, store.Task(n).Status);
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class HeadingEditingTests
{
    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);
    private readonly string p;

    public HeadingEditingTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        p = store.CreateProject("罗马度假");
    }

    private ListHarness Open() => new(store, V.Project(p));

    private static void Finish(ListHarness list, string text, bool commit = true)
    {
        list.C.EditHeading(text);
        list.C.FinishHeadingEditing(commit);
        Assert.Null(list.C.HeadingEditing);
        Assert.Empty(list.Errors);
    }

    [Fact]
    public void NewHeadingIsInsertedUnderTheSelectedToDoAndNamedInTheRow()
    {
        var flights = store.Create("订机票", V.Project(p));
        store.Create("订酒店", V.Project(p), flights);
        store.Create("逛广场", V.Heading(store.CreateHeading("要做的", p)));
        var list = Open();
        list.C.SelectIds([flights]);
        var undo = store.History.UndoCommandId;
        list.C.BeginNewHeading();
        Assert.Equal(new HeadingEditing(TaskListModel.PendingHeadingId, null, ""), list.C.HeadingEditing);
        Assert.Equal(["订机票", "#", "订酒店", "#要做的", "逛广场"], list.Titles);
        Assert.Equal(1, list.Scrolled);
        Assert.Equal(undo, store.History.UndoCommandId);
        Assert.Empty(list.C.HeadingActions(TaskListModel.PendingHeadingId));

        // 起名期间别处的改动让列表重查：这一行和打到一半的字都还在。
        list.C.EditHeading("准");
        store.Edit(flights, "订机票了", null);
        Assert.Equal(["订机票了", "#", "订酒店", "#要做的", "逛广场"], list.Titles);
        Assert.Equal("准", list.C.HeadingEditing?.Text);

        Finish(list, " 准备\n");
        Assert.Equal(["订机票了", "#准备", "订酒店", "#要做的", "逛广场"], list.Titles);
        Assert.Equal("heading.create", store.History.UndoCommandId);
        store.Undo();
        Assert.Equal(["要做的"], store.Headings(p).Select(h => h.Title));
    }

    [Theory]
    [InlineData("  ", true)]
    [InlineData("准备", false)]
    public void ANewHeadingWithoutSelectionGoesAtTheEndAndEmptyOrEscRemovesIt(string text, bool commit)
    {
        store.Create("订机票", V.Project(p));
        var list = Open();
        var undo = store.History.UndoCommandId;
        list.C.BeginNewHeading();
        Assert.Equal(["订机票", "#"], list.Titles);
        Finish(list, text, commit);
        Assert.Equal(["订机票"], list.Titles);
        Assert.Empty(store.Headings(p));
        Assert.Equal(undo, store.History.UndoCommandId);
    }

    [Fact]
    public void NewHeadingWithSelectionMovesTheSelectedToDosUnderIt()
    {
        var a = store.Create("订机票", V.Project(p));
        var b = store.Create("订酒店", V.Project(p), a);
        var c = store.Create("换欧元", V.Project(p), b);
        var list = Open();
        list.C.BeginNewHeading(withSelection: true);
        Assert.Null(list.C.HeadingEditing);
        list.C.SelectIds([a, c]);
        list.C.BeginNewHeading(withSelection: true);
        Assert.Equal(["订酒店", "#", "订机票", "换欧元"], list.Titles);
        Finish(list, "出发前");
        Assert.Equal(["订酒店", "#出发前", "订机票", "换欧元"], list.Titles);
        var h = Assert.Single(store.Headings(p)).Id;
        Assert.Equal([h, h], new[] { a, c }.Select(id => store.Task(id).HeadingId));
        store.Undo();
        Assert.Null(store.Task(a).HeadingId);
    }

    /// 双击分组标题、··· 的「重命名」：空名字、Esc 保留原名，同名不写。
    [Fact]
    public void DoubleClickingAHeadingOrItsRenameMenuEditsItInPlace()
    {
        var h = store.CreateHeading("要做的", p);
        store.Create("逛广场", V.Heading(h));
        var list = Open();
        var undo = store.History.UndoCommandId;
        list.C.ToggleExpanded(list.HeadingRow(h));
        Assert.Equal(new HeadingEditing(h, "要做的", "要做的"), list.C.HeadingEditing);
        Finish(list, " ");
        foreach (var (text, commit) in new[] { ("别改", false), ("要做的", true) })
        {
            list.C.PerformHeadingAction("heading.rename", h);
            Finish(list, text, commit);
        }
        Assert.Equal(undo, store.History.UndoCommandId);
        Assert.Equal(["#要做的", "逛广场"], list.Titles);
        list.C.PerformHeadingAction("heading.rename", h);
        Finish(list, "在罗马");
        Assert.Equal(["#在罗马", "逛广场"], list.Titles);
    }

    /// 归档还有未关闭任务的分组先问；取消就什么都不做。转为项目、移动（交给窗口）。（C# 另加。）
    [Fact]
    public void ArchivingAsksAboutOpenToDosAndMovingIsLeftToTheWindow()
    {
        var h = store.CreateHeading("准备", p);
        var a = store.Create("a", V.Heading(h));
        var list = Open();
        RemainingChoice? answer = null;
        List<int> asked = [];
        list.C.OnConfirmRemaining = open =>
        {
            asked.Add(open);
            return answer;
        };
        list.C.PerformHeadingAction("heading.archive", h);
        Assert.Equal(["#准备", "a"], list.Titles);
        string? moving = null;
        list.C.OnMoveHeading = id => moving = id;
        list.C.PerformHeadingAction("heading.move", h);
        Assert.Equal(h, moving);
        answer = RemainingChoice.CancelAll;
        list.C.PerformHeadingAction("heading.archive", h);
        Assert.Equal([1, 1], asked);
        Assert.Equal(ItemStatus.Canceled, store.Task(a).Status);
        Assert.Single(list.C.Header.ArchivedHeadings);
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class ListFilterAndMenuTests
{
    public ListFilterAndMenuTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private readonly CoreTaskStore store = InMemory(D);

    private ListHarness Open(ViewID view) => new(store, view);

    // 多标签筛选（N44）

    /// 普通点按只按这一个筛；加选是交集，再点一次取消；「全部」清空。
    [Fact]
    public void PickingTagsAddsRemovesAndReplaces()
    {
        string both = store.Create("都有", V.Anytime), one = store.Create("只有甲", V.Anytime, both), two = store.Create("只有乙", V.Anytime, one);
        store.Create("都没有", V.Anytime, two);
        string a = store.CreateTag("甲", [both, one]), b = store.CreateTag("乙", [both, two]);
        var list = Open(V.Anytime);
        void Pick(string id, bool additive) => list.C.PickTagFilter(new TagFilterPick.Tag(id, additive));
        Pick(a, false);
        Assert.Equal(["都有", "只有甲"], list.Titles);
        Pick(b, true);
        Assert.Equal(["都有"], list.Titles);
        Assert.Equal([a, b], list.C.Header.SelectedTags);
        Pick(b, true);
        Assert.Equal(["都有", "只有甲"], list.Titles);
        Pick(b, false);
        Assert.Equal([b], list.C.Header.SelectedTags);
        list.C.PickTagFilter(new TagFilterPick.All());
        Assert.Equal(4, list.Titles.Count());
        Pick(a, false);
        list.C.Show(V.Inbox);
        list.C.Show(V.Anytime);
        Assert.Empty(list.C.Header.SelectedTags);
    }

    /// 筛选中的标签在筛过的页里不再出现时也留在条上（好让用户退出）；删掉的标签退出筛选。
    [Fact]
    public void ASelectedTagStaysOnTheBarAndADeletedOneLeavesTheFilter()
    {
        var x = store.Create("x", V.Anytime);
        string a = store.CreateTag("甲", [x]), b = store.CreateTag("乙");
        var list = Open(V.Anytime);
        list.C.SetTagFilters(a, b);
        Assert.Empty(list.Titles);
        Assert.Contains(b, list.C.Header.Tags.Select(t => t.Id));
        store.DeleteTag(b);
        Assert.Equal([a], list.C.Header.SelectedTags);
        Assert.Equal(["x"], list.Titles);
    }

    // 列表不在了（N33）

    /// 开着的时候没了：交给窗口离开，不报错。每个窗口各管各的，开着别的列表的不动。
    [Fact]
    public void AListThatGoesAwayWhileOpenIsLeftNotReported()
    {
        store.Create("别的", V.Anytime);
        var area = store.CreateArea("新领域");
        ListHarness[] windows = [Open(V.Area(area)), Open(V.Area(area)), Open(V.Inbox)];
        foreach (var list in windows) list.C.OnListGone = _ => list.C.Show(V.Anytime);
        store.Undo();
        Assert.Equal([V.Anytime, V.Anytime, V.Inbox], windows.Select(w => w.C.CurrentView));
        Assert.Equal(["别的"], windows[0].Titles);
        Assert.All(windows, w => Assert.Empty(w.Errors));
    }

    /// 打开一个不存在的列表仍然报错：那不是「它刚刚没了」。
    [Fact]
    public void OpeningAMissingListStillReportsIt()
    {
        var list = Open(V.Inbox);
        list.C.OnListGone = _ => Assert.Fail("not gone, never there");
        list.C.Show(V.Area("nope"));
        Assert.Equal(["not_found"], list.Errors);
    }

    // 行菜单（I2、N31）

    private static string[] Titles(ListHarness list) => [.. list.C.ContextMenuItems().Where(i => i.Title != "").Select(i => i.Title)];

    [Fact]
    public void TheRowMenuFollowsTheSelection()
    {
        var p = store.CreateProject("罗马度假");
        var a = store.Create("买面包", V.Project(p));
        var b = store.Create("交报告", V.Project(p), a);
        var n = store.CreateNote("笔记", "", V.Project(p), b);
        var list = Open(V.Project(p));
        Assert.True(list.C.SelectForMenu(list.Row(b)));
        Assert.Equal([b], list.C.Selection);
        Assert.Contains("从项目中移除", Titles(list));
        Assert.Contains("删除任务", Titles(list));
        list.C.SelectIds([a, b]);
        Assert.True(list.C.SelectForMenu(list.Row(b)));
        Assert.Equal([a, b], list.C.Selection);
        list.C.SelectIds([n]);
        Assert.Contains("转换为任务", Titles(list));
        list.C.SelectIds([a, n]);
        Assert.DoesNotContain(Titles(list), t => t.Contains("转换"));

        store.CreateHeading("标题", p);
        Assert.False(list.C.SelectForMenu(list.RowTitled("标题")));
        var c = store.Create("c", V.Inbox);
        list.C.Show(V.Inbox);
        Assert.True(list.C.SelectForMenu(list.Row(c)));
        Assert.DoesNotContain("从项目中移除", Titles(list));
        Assert.False(list.C.SelectForMenu(99));
    }

    // 悬停的日历（K2）

    /// 分组标题、日志、垃圾箱、还没入库的、正在拖动时都没有；点它先选中这一行，再发 Jump Start 的命令。
    [Fact]
    public void TheHoverCalendarSelectsTheRowAndAsksForJumpStart()
    {
        var a = store.Create("a", V.Anytime);
        var b = store.Create("b", V.Anytime, a);
        var list = Open(V.Anytime);
        List<string> commands = [];
        list.C.OnRequestCommand = commands.Add;
        list.C.SelectIds([b]);
        list.C.RequestWhen(a);
        Assert.Equal([a], list.C.Selection);
        Assert.Equal(["when.jump_start"], commands);
        Assert.False(list.C.CanShowHoverDate("没有这一项"));
        list.C.BeginDrag();
        Assert.False(list.C.CanShowHoverDate(a));
        list.C.EndDrag();
        Assert.True(list.C.CanShowHoverDate(a));
        list.C.CreateTask();
        Assert.False(list.C.CanShowHoverDate(list.Model.ExpandedId!));
        store.Delete([a]);
        list.C.Show(V.Trash);
        Assert.False(list.C.CanShowHoverDate(a));
    }

    // 分组的今天里点标题（K4、M2）

    [Fact]
    public void ClickingAContainerHeaderOpensItInGroupedTodayAndInANewWindowAnywhere()
    {
        var p = store.CreateProject("搬家");
        store.SetWhen([store.Create("打包", V.Project(p))], On(D));
        store.SetGroupToday(true);
        var list = Open(V.Today);
        List<ViewID> opened = [], windows = [];
        list.C.OnOpenList = opened.Add;
        list.C.OnOpenInNewWindow = windows.Add;
        list.C.OpenHeader(0);
        list.C.OpenHeader(1);
        Assert.Equal([V.Project(p)], opened);
        list.C.Show(V.Anytime);
        list.C.OpenHeader(0);
        list.C.OpenHeader(0, newWindow: true);
        Assert.Single(opened);
        Assert.Equal([V.Project(p)], windows);
    }

    // 拷贝、共享（N30、N37）

    /// 打开着的列表照它看得到的：标签筛选、藏起来的以后的项；只在这里展开的算看得到。项目是它自己。
    [Fact]
    public void ItemsOfAListAreWhatItShows()
    {
        var family = store.CreateArea("家庭");
        var a = store.Create("修水龙头", V.Area(family));
        var b = store.Create("交水费", V.Area(family), a);
        var later = store.Create("换窗帘", V.Area(family), b);
        store.SetWhen([later], new When.Someday());
        var tag = store.CreateTag("急", [b, later]);
        store.SetHideLater(true);
        var list = Open(V.Area(family));
        Assert.Equal([a, b], list.C.Items(V.Area(family)));
        list.C.SetTagFilters(tag);
        Assert.Equal([b], list.C.Items(V.Area(family)));
        list.C.SetTagFilters();
        list.C.ShowLaterHere();
        Assert.Equal([a, b, later], list.C.Items(V.Area(family)));
        list.C.Show(V.Inbox);
        Assert.Equal([a, b], list.C.Items(V.Area(family)));
        Assert.Equal(["p"], list.C.Items(V.Project("p")));
    }

    [Fact]
    public void ShareTextIsThePlainTextOfTheSelection()
    {
        var a = store.Create("买面包", "全麦", V.Anytime, null);
        store.SetDeadline([a], new(2026, 12, 25));
        var list = Open(V.Anytime);
        list.C.SelectIds([a]);
        Assert.Equal("买面包\n全麦\n截止日期：2026-12-25", list.C.ShareText);
    }

    // 附带的读取失败（C# 另加：Swift 里是 `try?`）

    public interface IFullStore : ITaskStore, IListOrganizing, ILogModeReading;

    /// 转给真正的数据源，名单里的读取一律报错。
    public class BrokenReads : DispatchProxy
    {
        private static readonly string[] Broken =
            [nameof(IListOrganizing.Tags), nameof(IListOrganizing.Headings), nameof(IListOrganizing.Checklist), nameof(IListOrganizing.HideLater),
                nameof(ILogModeReading.HasUnlogged), nameof(ILogModeReading.LogMode), nameof(ITaskStore.Sidebar)];
        private CoreTaskStore inner = null!;

        public static IFullStore Over(CoreTaskStore store)
        {
            var proxy = Create<IFullStore, BrokenReads>();
            ((BrokenReads)(object)proxy).inner = store;
            return proxy;
        }

        protected override object? Invoke(MethodInfo? method, object?[]? args)
        {
            if (Broken.Contains(method!.Name)) throw new StoreError("internal", "读不到");
            try
            {
                return method.Invoke(inner, args);
            }
            catch (TargetInvocationException error) when (error.InnerException is { } cause)
            {
                ExceptionDispatchInfo.Throw(cause);
                throw;
            }
        }
    }

    /// 标签、分组、清单、设置、侧边栏读不到时，列表照样显示、卡片照样打开，不报错也不崩。
    [Fact]
    public void AFailedSideReadLeavesTheListWorking()
    {
        var p = store.CreateProject("搬家");
        var a = store.Create("订车", V.Project(p));
        store.AddChecklist(a, ["问价"], null);
        var list = new ListHarness(BrokenReads.Over(store), V.Project(p));
        list.C.ExpandCard(a);
        Assert.Equal(a, list.Model.ExpandedId);
        Assert.Empty(list.C.CardChecklist);
        list.C.ToggleStatus([a], cancel: false);
        Assert.Equal(ItemStatus.Completed, store.Task(a).Status);
        store.SetStatus([a], ItemStatus.Open);
        foreach (var view in new[] { V.Anytime, V.Logbook, V.Inbox }) list.C.Show(view);
        list.C.Show(V.Anytime);
        Assert.Equal(["#搬家", "订车"], list.Titles);
        Assert.Empty(list.Errors);
    }
}
