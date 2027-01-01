using Errand.App.Commands;
using Errand.App.CoreStore;
using Errand.App.Lists;
using Errand.App.Sidebar;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// `L10n.Current` 是全局的：改它、依赖它的测试都在这一组里，不和别的并行。
[CollectionDefinition(Name, DisableParallelization = true)]
public class InterfaceLanguage
{
    public const string Name = "interface language";
}

/// 侧边栏（T02、UI02）的规则。
/// 译自 apps/macos/Tests/ErrandSidebarTests/SidebarModelTests.swift 的 SidebarModelTests。
[Collection(InterfaceLanguage.Name)]
public class SidebarModelTests
{
    private static readonly LocalDay D = new(2026, 12, 18);
    private static readonly SidebarRow Gap = new SidebarRow.Gap(), Separator = new SidebarRow.Separator();

    // 断言里的标题文案是中文：固定界面语言。
    public SidebarModelTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static (RecordingTaskStore Store, string Work, string P1, string P2, string Loose) Library()
    {
        var store = Recording(D);
        var loose = store.CreateProject("读书");
        var work = store.CreateArea("工作");
        var p1 = store.CreateProject("发布 1.0", work);
        var p2 = store.CreateProject("搬家", work);
        store.Create("a", V.Inbox);
        store.Create("b", V.Today);
        store.Create("c", V.Project(p1));
        return (store, work, p1, p2, loose);
    }

    internal static SidebarModel Model(ITaskStore store, IStringListPreferences? preferences = null) =>
        new(store.Sidebar(), new SidebarCollapseState(preferences ?? new InMemoryStringListPreferences()), D);

    /// 每一行是哪个列表；空行和横线是它们自己。
    private static object[] Shapes(SidebarModel model) => [.. model.Rows.Select(row => row.ItemOrNull?.View ?? (object)row)];
    private static IEnumerable<ViewID> Views(SidebarModel model) => model.Items.Select(i => i.View);
    private static SidebarItem Item(SidebarModel model, ViewID view) => model.Items.Single(i => i.View == view);

    [Fact]
    public void ItemsFollowTheSidebarOrderWithCounts()
    {
        var (store, work, p1, p2, loose) = Library();
        var model = Model(store);
        // 垃圾箱空着，没有它那一行（N16）。
        Assert.Equal(
            [
                V.Inbox, V.Today, V.Upcoming, V.Anytime, V.Someday, V.Logbook,
                V.Project(loose), V.Area(work), V.Project(p1), V.Project(p2),
            ],
            Views(model));
        Assert.Equal([1, 1, null], model.Items.Take(3).Select(i => i.Count)); // 只有收件箱和今天有数字
        Assert.Equal(1, Item(model, V.Project(p1)).Depth);
        Assert.Equal(0, Item(model, V.Project(loose)).Depth);
        Assert.Equal(0, Item(model, V.Project(p1)).Progress);
        Assert.Equal(["收件箱", "今天", "计划"], model.Items.Take(3).Select(i => i.Title));
        Assert.Equal([ListIcon.Logbook, ListIcon.Project, ListIcon.Area], model.Items.Skip(5).Take(3).Select(i => i.Icon));
    }

    [Fact]
    public void CollapsingAnAreaHidesItsProjectsAndPersists()
    {
        var (store, work, p1, _, _) = Library();
        var preferences = new InMemoryStringListPreferences();
        var model = Model(store, preferences);
        model.Toggle(work);
        Assert.DoesNotContain(V.Project(p1), Views(model));
        Assert.True(Item(model, V.Area(work)).IsCollapsed);

        // 重新启动：从同一份偏好读回
        Assert.DoesNotContain(V.Project(p1), Views(Model(store, preferences)));

        model.Toggle(work);
        Assert.Contains(V.Project(p1), Views(model));
        Assert.False(new SidebarCollapseState(preferences).IsCollapsed(work));
    }

    /// K4，Things 的快捷键表（⌘ 换成 Ctrl）：Ctrl + 点击折叠箭头 = 全部领域一起折叠或展开（跟着被点的那个领域翻转），
    /// Ctrl+Alt + 点击 = 只展开这一个，别的都折叠。
    [Fact]
    public void CommandClickTogglesAllAreasAndOptionCommandClickExpandsOnlyOne()
    {
        var (store, work, p1, _, _) = Library();
        var home = store.CreateArea("家");
        var p3 = store.CreateProject("修水管", home);
        var preferences = new InMemoryStringListPreferences();
        var model = Model(store, preferences);
        (bool, bool) Collapsed() => (Item(model, V.Area(work)).IsCollapsed, Item(model, V.Area(home)).IsCollapsed);

        model.Toggle(work, ToggleScope.All);
        Assert.Equal((true, true), Collapsed());
        Assert.Empty(Views(model).Intersect([V.Project(p1), V.Project(p3)]));

        model.Toggle(home, ToggleScope.All);
        Assert.Equal((false, false), Collapsed());

        model.Toggle(home, ToggleScope.Only);
        Assert.Equal((true, false), Collapsed());
        Assert.True(new SidebarCollapseState(preferences).IsCollapsed(work)); // 存下来了

        model.Toggle(work, ToggleScope.Only);
        Assert.Equal((false, true), Collapsed());
    }

    [Fact]
    public void DropTargetsAreListsThatAcceptTasks()
    {
        Assert.Equal(new MoveDestination.Today(), SidebarModel.Destination(V.Today));
        Assert.Equal(new MoveDestination.Project("p"), SidebarModel.Destination(V.Project("p")));
        Assert.Equal(new MoveDestination.Area("a"), SidebarModel.Destination(V.Area("a")));
        Assert.Null(SidebarModel.Destination(V.Upcoming)); // 拖到计划要有日期，不是移动到列表
        Assert.Null(SidebarModel.Destination(V.Logbook));
    }

    [Fact]
    public void DraggingTasksOntoASidebarProjectMovesThem()
    {
        var (store, _, p1, _, _) = Library();
        string[] inbox = [.. store.Ids(V.Inbox)];
        var model = Model(store);
        Assert.True(SidebarModel.Drop(inbox, V.Project(p1), store));
        Assert.Empty(store.Query(V.Inbox).Rows);
        Assert.Equal(2, store.Query(V.Project(p1)).Rows.Count());
        model.Update(store.Sidebar());
        Assert.Equal(0, Item(model, V.Inbox).Count);
        Assert.False(SidebarModel.Drop(inbox, V.Upcoming, store));
        Assert.False(SidebarModel.Drop([], V.Today, store));
    }

    /// H2：Things 的分组：[收件箱] · [今天…某天] · [日志、垃圾箱] · 不属于领域的项目 · 每个领域一组，组间空一行。
    [Fact]
    public void RowsAreGroupedLikeThingsWithGapsBetweenGroups()
    {
        var (store, work, p1, p2, loose) = Library();
        var home = store.CreateArea("家庭");
        var trip = store.CreateProject("罗马度假", home);
        var model = Model(store);
        Assert.Equal<object>(
            [
                V.Inbox, Gap,
                V.Today, V.Upcoming, V.Anytime, V.Someday, Gap,
                V.Logbook, Separator,
                V.Project(loose), Gap,
                V.Area(work), V.Project(p1), V.Project(p2), Gap,
                V.Area(home), V.Project(trip),
            ],
            Shapes(model));
        Assert.Equal(12, model.Items.Count); // 可选中的行，没有空行
    }

    [Fact]
    public void NoTrailingOrDoubleGapsWithoutProjectsOrAreas()
    {
        var store = Recording(D);
        var work = store.CreateArea("工作");
        Assert.Equal<object>([V.Logbook, Separator, V.Area(work)], Shapes(Model(store)).TakeLast(3));
    }

    /// N22：固定的列表和用户自己的列表（项目、领域）之间一条横线，代替那里的空行；一项自己的都没有就没有线，也不留空。
    [Fact]
    public void TheSeparatorIsThereOnlyWithUserLists()
    {
        var store = Recording(D);
        var model = Model(store);
        object[] Now()
        {
            model.Update(store.Sidebar());
            return Shapes(model);
        }
        void NoLine()
        {
            var shapes = Now();
            Assert.DoesNotContain(Separator, shapes);
            Assert.Equal(shapes.Contains(V.Trash) ? V.Trash : V.Logbook, shapes[^1]); // 也不留空行
        }
        void OneLine(ViewID first)
        {
            var shapes = Now();
            var line = Array.IndexOf(shapes, Separator);
            Assert.Equal(line, Array.LastIndexOf(shapes, Separator));
            Assert.Equal(first, shapes[line + 1]);
            Assert.NotEqual(Gap, shapes[line - 1]); // 横线代替空行
        }
        NoLine();

        // 第一个是不属于领域的项目；删掉、撤销、重做。
        var p = store.CreateProject("读书");
        OneLine(V.Project(p));
        store.Inner.Undo();
        NoLine();
        store.Inner.Redo();
        OneLine(V.Project(p));
        store.Delete([p]);
        NoLine(); // 垃圾箱里的项目不算
        store.Inner.Undo();
        OneLine(V.Project(p));

        // 完成并入日志的项目也不算。
        store.SetStatus([p], ItemStatus.Completed);
        store.Inner.ArchiveCompleted();
        NoLine();

        // 第一个是领域。
        var work = store.CreateArea("工作");
        OneLine(V.Area(work));
        model.Toggle(work);
        OneLine(V.Area(work));
        store.Inner.DeleteArea(work);
        NoLine();
    }

    /// N22：第一个项目、领域正在起名（N4 的占位行）时线已经在；放弃起名线也收起。线不是可选中的项。
    [Fact]
    public void TheSeparatorComesWithTheDraftRowAndIsNotAnItem()
    {
        var model = Model(Recording(D));
        var pinned = model.Items.Count;
        foreach (var draft in new SidebarDraft[] { new SidebarDraft.Project(null), new SidebarDraft.Area() })
        {
            model.Draft = draft;
            Assert.Null(Assert.Single(model.Rows, row => row == Separator).ItemOrNull);
            Assert.Equal(pinned + 1, model.Items.Count); // 只多了正在起名的那一项
            Assert.Equal(draft is SidebarDraft.Area ? SidebarModel.DraftArea : SidebarModel.DraftProject, model.Items[^1].View);
            model.Draft = null;
            Assert.DoesNotContain(Separator, model.Rows);
        }
    }

    /// N4：在折叠的领域里新建项目，领域先展开，占位行在它的项目后面；放弃后照旧折叠。Mac 上由侧边栏新建的测试覆盖。
    [Fact]
    public void ADraftProjectOpensItsCollapsedAreaWhileItIsBeingNamed()
    {
        var (store, work, p1, p2, _) = Library();
        var model = Model(store);
        model.Toggle(work);
        model.Draft = new SidebarDraft.Project(work);
        Assert.Equal<object>([V.Area(work), V.Project(p1), V.Project(p2), SidebarModel.DraftProject], Shapes(model).TakeLast(4));
        Assert.Equal(1, Item(model, SidebarModel.DraftProject).Depth);
        Assert.False(Item(model, V.Area(work)).IsCollapsed);
        model.Draft = null;
        Assert.True(Item(model, V.Area(work)).IsCollapsed);
    }

    /// Things 今天旁边：红色小块是今天到期或已过期的数，后面灰色的是其余的（N36，list-today.jpg：8 行，红 1 灰 7）。
    [Fact]
    public void TodayCarriesTheDueCountAndTheRest()
    {
        var store = Library().Store;
        store.SetDeadline([store.Create("交税", V.Today)], D);
        var model = Model(store);
        Assert.Equal((1, 1), (Item(model, V.Today).Count, Item(model, V.Today).DueCount)); // 灰色的不含红色的
        Assert.Equal(0, Item(model, V.Inbox).DueCount);
        Assert.Null(Item(model, V.Anytime).DueCount); // 只有收件箱和今天有数字
    }

    /// N36：收件箱也有红色数字；没到期的截止日不算。
    [Fact]
    public void TheInboxCarriesItsOwnDueCount()
    {
        var store = Recording(D);
        var due = store.Create("交税", V.Inbox);
        var later = store.Create("续签", V.Inbox);
        store.Create("买牛奶", V.Inbox);
        store.SetDeadline([due], D);
        store.SetDeadline([later], D.AddingDays(1));
        (int?, int?) Numbers()
        {
            var inbox = Item(Model(store), V.Inbox);
            return (inbox.DueCount, inbox.Count);
        }
        Assert.Equal((1, 2), Numbers());
        store.SetStatus([due], ItemStatus.Completed);
        Assert.Equal((0, 2), Numbers());
    }

    [Fact]
    public void ProjectProgressIsTheDoneShareForThePie()
    {
        var (store, _, p1, _, _) = Library();
        var a = store.Create("x", V.Project(p1));
        store.Create("y", V.Project(p1));
        store.Create("z", V.Project(p1));
        store.SetStatus([a], ItemStatus.Completed);
        Assert.Equal(0.25, Item(Model(store), V.Project(p1)).Progress);
    }

    /// L2、L3：已完成未入日志的项目；项目的截止日按传进来的那一天算，换日后跟着变。
    [Fact]
    public void AProjectCarriesItsDeadlineAndClosedState()
    {
        var (store, _, p1, p2, _) = Library();
        store.SetDeadline([p1], D.AddingDays(4));
        store.SetStatus([p2], ItemStatus.Completed);
        var model = Model(store);
        Assert.Equal(new RowFormat.Deadline("还剩 4 天", false), Item(model, V.Project(p1)).Deadline);
        Assert.Null(Item(model, V.Project(p2)).Deadline);
        Assert.Equal((false, true), (Item(model, V.Project(p1)).IsClosed, Item(model, V.Project(p2)).IsClosed));
        model.Update(store.Sidebar(), D.AddingDays(4));
        Assert.Equal(new RowFormat.Deadline("今天", true), Item(model, V.Project(p1)).Deadline);
        model.Update(store.Sidebar()); // 没给日子就还是上次的
        Assert.Equal(new RowFormat.Deadline("今天", true), Item(model, V.Project(p1)).Deadline);
    }

    /// N16：垃圾箱空着时侧边栏不显示它。有东西就出现；清空、恢复最后一项、撤销重做到 0 又消失。
    [Fact]
    public void TrashRowOnlyShowsWhenTheTrashHoldsSomething()
    {
        var (store, _, p1, _, _) = Library();
        var model = Model(store);
        bool Shown()
        {
            model.Update(store.Sidebar());
            return Views(model).Contains(V.Trash);
        }
        Assert.False(Shown());
        Assert.Equal<object>([V.Inbox, Gap, V.Today, V.Upcoming, V.Anytime, V.Someday, Gap, V.Logbook, Separator], Shapes(model).Take(9));

        var done = store.Create("旧事", V.Anytime);
        store.SetStatus([done], ItemStatus.Completed);
        store.Delete([done]);
        Assert.True(Shown()); // 已完成的任务也算
        store.Inner.Undo();
        Assert.False(Shown());
        store.Inner.Redo();
        Assert.True(Shown());
        store.Inner.Restore([done], null);
        Assert.False(Shown());

        store.Delete([p1]);
        Assert.True(Shown()); // 项目也算
        store.Inner.EmptyTrash();
        Assert.False(Shown());
        store.Inner.Undo();
        Assert.True(Shown());
    }

    /// N16：垃圾箱正打开着时变空，那一行留着（选中不跳），切到别处才收起。
    [Fact]
    public void AnEmptyTrashStaysWhileItIsTheOpenList()
    {
        var store = Library().Store;
        store.Delete([store.Create("x", V.Inbox)]);
        var model = Model(store);
        model.Showing = V.Trash;
        store.Inner.EmptyTrash();
        model.Update(store.Sidebar());
        Assert.Contains(V.Trash, Views(model));
        model.Showing = V.Inbox;
        Assert.DoesNotContain(V.Trash, Views(model));
        // Ctrl+7 打开空的垃圾箱：这一行跟着出现，选中有地方落。
        model.Showing = V.Trash;
        Assert.Contains(V.Trash, Views(model));
    }

    [Fact]
    public void CommandNumberShortcutsGoToTheSevenViews()
    {
        Assert.Equal(V.Inbox, SidebarModel.ViewForShortcut("1"));
        Assert.Equal(V.Trash, SidebarModel.ViewForShortcut("7"));
        Assert.Null(SidebarModel.ViewForShortcut("8"));
    }
}

/// N65：**外部源不在侧边栏放图标**。侧边栏只由核心快照驱动，没有应用层的开关输入。
/// 译自 apps/macos/Tests/ErrandSidebarTests/SidebarJiraTests.swift 里只用模型的那几条。
[Collection(InterfaceLanguage.Name)]
public class SidebarJiraTests
{
    private static readonly ViewID[] ExternalPages = [V.Jira, V.Teams, V.Calendar];
    private readonly CoreTaskStore store = InMemory(new LocalDay(2026, 12, 29));
    private readonly string area, project, inbox;

    public SidebarJiraTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        area = store.CreateArea("工作");
        project = store.CreateProject("发布 1.0", area);
        inbox = store.Create("买牛奶", V.Inbox);
    }

    /// Jira 既没有项也没有行；Teams、日历也一样。
    [Fact]
    public void JiraHasNeitherItemNorRow()
    {
        var model = SidebarModelTests.Model(store);
        Assert.DoesNotContain(model.Items, i => i.Title == "Jira" || i.Icon is ListIcon.Jira or ListIcon.Teams or ListIcon.Calendar);
        TheOtherExternalPagesHaveNoRowsEither();
    }

    [Fact]
    public void TheOtherExternalPagesHaveNoRowsEither()
    {
        var model = SidebarModelTests.Model(store);
        Assert.Empty(model.Items.Select(i => i.View).Intersect(ExternalPages));
        Assert.Empty(model.Rows.Select(r => r.ItemOrNull?.View).Intersect(ExternalPages));
    }

    /// 固定的那部分就是七个系统视图，没有第四组（垃圾箱有东西时才出现，N16）。
    [Fact]
    public void TheFixedGroupsAreOnlyTheSystemViews()
    {
        var loose = store.CreateProject("杂事");
        store.Delete([inbox]);
        Assert.Equal(1, store.Sidebar().TrashCount);
        Assert.Equal([.. ViewID.System, V.Project(loose), V.Area(area), V.Project(project)],
            SidebarModelTests.Model(store).Items.Select(i => i.View));
    }

    /// 自己的列表紧接在横线后面：没有 Jira 那一组，也没有它前后的空行。
    [Fact]
    public void OwnListsComeRightAfterTheSeparator()
    {
        var rows = SidebarModelTests.Model(store).Rows;
        var separator = rows.ToList().IndexOf(new SidebarRow.Separator());
        Assert.Equal(V.Logbook, rows[separator - 1].ItemOrNull?.View);
        Assert.Equal(V.Area(area), rows[separator + 1].ItemOrNull?.View);
        Assert.Equal(6 + 2 + 1 + 2, rows.Count); // 六个系统行 ＋ 两个组间空行 ＋ 横线 ＋ 领域和项目
    }

    /// 三个外部页都不是拖放目标：任务拖不到它们上面（只读）。
    [Fact]
    public void JiraIsNotADropTarget()
    {
        Assert.All(ExternalPages, view => Assert.Null(SidebarModel.Destination(view)));
        // 系统列表之间放不下项目。
        var model = SidebarModelTests.Model(store);
        Assert.Null(model.Insertion(V.Project(project), 0));
        Assert.Null(model.Insertion(V.Area(area), 1));
    }

    /// Ctrl+1…Ctrl+7 还是那七个（外部页没有快捷键）。
    [Fact]
    public void TheShortcutsStillCoverOnlyTheSevenSystemViews()
    {
        Assert.Equal(ViewID.System, Enumerable.Range(1, 7).Select(n => SidebarModel.ViewForShortcut($"{n}")!));
        Assert.Null(SidebarModel.ViewForShortcut("8"));
        Assert.Null(SidebarModel.ViewForShortcut("0"));
        Assert.Null(SidebarModel.ViewForShortcut("x"));
    }
}

/// N6：在侧边栏里拖动排序领域和项目。Mac 的测试经表格的拖放回调；这里直接问模型放在哪，再交给真实核心，
/// 表格和拖放板那一半随外壳（A2w）。
/// 译自 apps/macos/Tests/ErrandSidebarTests/SidebarReorderTests.swift。
[Collection(InterfaceLanguage.Name)]
public class SidebarReorderTests
{
    private readonly RecordingTaskStore store = Recording(new LocalDay(2026, 12, 18));
    private readonly SidebarModel model;
    private readonly string work, home, hobby, report, onboard, renovation, loose1, loose2;

    /// 侧边栏：搬家、旅行（不属于领域）· 工作（周报、入职）· 家（装修）· 爱好。
    public SidebarReorderTests()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        work = store.CreateArea("工作");
        home = store.CreateArea("家");
        hobby = store.CreateArea("爱好");
        report = store.CreateProject("周报", work);
        onboard = store.CreateProject("入职", work);
        renovation = store.CreateProject("装修", home);
        loose1 = store.CreateProject("搬家");
        loose2 = store.CreateProject("旅行");
        model = SidebarModelTests.Model(store);
    }

    private static int Row(SidebarModel model, ViewID view) => model.Rows.ToList().FindIndex(r => r.ItemOrNull?.View == view);
    private int Row(ViewID view) => Row(model, view);

    /// 把 `dragged` 放在第 `row` 行前面；不能放返回 false。界面收到核心的通知后照样重建。
    private static bool Drop(RecordingTaskStore store, SidebarModel model, ViewID dragged, int row)
    {
        switch (model.Insertion(dragged, row))
        {
            case null:
                return false;
            case SidebarInsertion.Area(var id, var after, var before):
                store.ReorderArea(id, after, before);
                break;
            case SidebarInsertion.Project(var id, var area, var after, var before):
                store.ReorderProject(id, area, after, before);
                break;
        }
        model.Update(store.Sidebar());
        return true;
    }

    private bool Drop(ViewID dragged, int row) => Drop(store, model, dragged, row);
    private static IEnumerable<string> Areas(RecordingTaskStore store) => store.Sidebar().Areas.Select(a => a.Title);
    private static IEnumerable<string> Projects(RecordingTaskStore store, string? area) =>
        store.Sidebar().Projects.Where(p => p.AreaId == area).Select(p => p.Title);

    [Fact]
    public void AnAreaDraggedBetweenAreasMovesWithItsProjects()
    {
        // 爱好 拖到 工作 前面（领域行本身就是那一组的开头）。
        Assert.True(Drop(V.Area(hobby), Row(V.Area(work))));
        Assert.Equal(["爱好", "工作", "家"], Areas(store));
        Assert.Equal(["周报", "入职"], Projects(store, work)); // 项目跟着领域走
        Assert.Equal("area.reorder", store.Inner.History.UndoCommandId);
        // 工作 拖到最后。
        Assert.True(Drop(V.Area(work), model.Rows.Count));
        Assert.Equal(["爱好", "家", "工作"], Areas(store));
        // 组之间的空行也算下一组的开头：家 拖到 爱好 前面的空行 = 家 在 爱好 前面。
        var gap = Row(V.Area(hobby)) - 1;
        Assert.IsType<SidebarRow.Gap>(model.Rows[gap]);
        Assert.True(Drop(V.Area(home), gap));
        Assert.Equal(["家", "爱好", "工作"], Areas(store));
        store.Inner.Undo();
        Assert.Equal(["爱好", "家", "工作"], Areas(store)); // 放一次是一步撤销
    }

    [Fact]
    public void AProjectDraggedWithinItsAreaReorders()
    {
        // 入职 拖到 周报 前面。
        Assert.True(Drop(V.Project(onboard), Row(V.Project(report))));
        Assert.Equal(["入职", "周报"], Projects(store, work));
        // 不属于领域的项目之间：旅行 拖到 搬家 前面。
        Assert.True(Drop(V.Project(loose2), Row(V.Project(loose1))));
        Assert.Equal(["旅行", "搬家"], Projects(store, null));
        Assert.Equal("project.reorder", store.Inner.History.UndoCommandId);
        // 往下拖：旅行 又到 搬家 下面。
        Assert.True(Drop(V.Project(loose2), Row(V.Project(loose1)) + 1));
        Assert.Equal(["搬家", "旅行"], Projects(store, null));
    }

    [Fact]
    public void AProjectDraggedBetweenAnotherAreasProjectsMovesThereInOneUndoStep()
    {
        // 周报 拖到 家 和 装修 之间（领域行下面第一个位置）。
        Assert.True(Drop(V.Project(report), Row(V.Project(renovation))));
        Assert.Equal(["周报", "装修"], Projects(store, home));
        Assert.Equal(["入职"], Projects(store, work));
        // 入职 拖到 装修 下面（家 这一组的最后，下一行是空行）。
        Assert.True(Drop(V.Project(onboard), Row(V.Project(renovation)) + 1));
        Assert.Equal(["周报", "装修", "入职"], Projects(store, home));
        // 拖进不属于领域的那一组的末尾（旅行 下面）。
        Assert.True(Drop(V.Project(renovation), Row(V.Project(loose2)) + 1));
        Assert.Equal(["搬家", "旅行", "装修"], Projects(store, null));
        store.Inner.Undo();
        Assert.Equal(["周报", "装修", "入职"], Projects(store, home)); // 放一次是一步撤销
        Assert.Equal(["搬家", "旅行"], Projects(store, null));
    }

    [Fact]
    public void AProjectDroppedOnAnAreaRowStillMovesItToTheEnd()
    {
        Assert.True(SidebarModel.Drop([loose1], V.Area(work), store));
        Assert.Equal(["周报", "入职", "搬家"], Projects(store, work));
    }

    [Fact]
    public void RefusedDropsReturnNoOperationAndShowNoLine()
    {
        // 垃圾箱有东西才显示（N16）：放一件进去，下面也查它周围。
        store.Delete([store.Create("垃圾", V.Inbox)]);
        model.Update(store.Sidebar());
        // 领域不进别的领域的项目之间，也不进不属于领域的项目之间。
        foreach (var project in new[] { onboard, renovation, loose2 }) Assert.Null(model.Insertion(V.Area(hobby), Row(V.Project(project))));
        // 系统列表、日志、垃圾箱之间：领域、项目都不行。
        foreach (var view in ViewID.System)
        {
            Assert.Null(model.Insertion(V.Area(hobby), Row(view)));
            Assert.Null(model.Insertion(V.Project(report), Row(view)));
            Assert.Null(model.Insertion(V.Area(hobby), Row(view) + 1));
        }
        // 项目拖到折叠领域的下面（领域行和空行之间）：不知道放哪，不放。
        model.Toggle(home);
        Assert.Null(model.Insertion(V.Project(report), Row(V.Area(home)) + 1));
        // 表格之外、不是领域和项目的东西。
        Assert.Null(model.Insertion(V.Project(report), -1));
        Assert.Null(model.Insertion(V.Project(report), model.Rows.Count + 1));
        Assert.Null(model.Insertion(V.Today, Row(V.Project(loose2))));
    }

    /// 正在起名的占位行（N4）旁边：占位的那一项不在库里，不能当邻居。
    [Fact]
    public void DraftRowsAreNotNeighbours()
    {
        model.Draft = new SidebarDraft.Area();
        Assert.Null(model.Insertion(V.Area(work), Row(SidebarModel.DraftArea)));
        Assert.Null(model.Insertion(V.Project(report), Row(SidebarModel.DraftArea) + 1));
        model.Draft = new SidebarDraft.Project(hobby);
        Assert.Null(model.Insertion(V.Project(report), Row(SidebarModel.DraftProject) + 1));
        Assert.Equal(new SidebarInsertion.Project(report, hobby, null, null), model.Insertion(V.Project(report), Row(SidebarModel.DraftProject)));
    }

    [Fact]
    public void ATodoDroppedOnTheSidebarStillMovesAndNeverInserts()
    {
        var a = store.Create("a", V.Inbox);
        Assert.True(SidebarModel.Drop([a], V.Project(renovation), store));
        Assert.Equal([a], store.Ids(V.Project(renovation)));
        Assert.Equal(["装修"], Projects(store, home)); // 侧边栏的顺序没变
        Assert.False(SidebarModel.Drop([a], V.Logbook, store)); // 日志不接任务
    }

    /// 没有不属于领域的项目时，那一组的位置在日志那一组下面：垃圾箱有东西时是垃圾箱，空着时是日志（N16）。
    /// 项目放在那里就拿出领域。
    private static void TakesLooseProjectsUnder(ViewID last)
    {
        var store = Recording(new LocalDay(2026, 12, 18));
        var work = store.CreateArea("工作");
        var report = store.CreateProject("周报", work);
        if (last == V.Trash) store.Delete([store.Create("垃圾", V.Inbox)]);
        var model = SidebarModelTests.Model(store);
        Assert.Equal(last == V.Trash, Row(model, V.Trash) >= 0);
        Assert.True(Drop(store, model, V.Project(report), Row(model, last) + 1));
        Assert.Equal(["周报"], Projects(store, null));
        Assert.Empty(Projects(store, work));
        // 有了不属于领域的项目之后，下面（横线）是那一组的第一个（N22）。
        var other = store.CreateProject("年会", work);
        model.Update(store.Sidebar());
        Assert.Null(model.Insertion(V.Project(other), Row(model, last))); // 系统列表之间照旧不行
        Assert.True(Drop(store, model, V.Project(other), Row(model, last) + 1));
        Assert.Equal(["年会", "周报"], Projects(store, null));
    }

    [Fact]
    public void WithNoLooseProjectsAProjectDroppedUnderTrashLeavesItsArea() => TakesLooseProjectsUnder(V.Trash);

    [Fact]
    public void WithAnEmptyTrashTheGapUnderLogbookTakesLooseProjects() => TakesLooseProjectsUnder(V.Logbook);

    /// N22：横线下面第一个位置能放：插在横线前面、第一项前面都算这里。
    [Theory]
    [InlineData(0)]
    [InlineData(1)]
    public void TheFirstSlotUnderTheSeparatorTakesAreasAndProjects(int offset)
    {
        var store = Recording(new LocalDay(2026, 12, 18));
        var work = store.CreateArea("工作");
        var home = store.CreateArea("家");
        var report = store.CreateProject("周报", work);
        var model = SidebarModelTests.Model(store);
        int Slot() => model.Rows.ToList().IndexOf(new SidebarRow.Separator()) + offset;
        Assert.True(Drop(store, model, V.Area(home), Slot()));
        Assert.Equal(["家", "工作"], Areas(store));
        // 没有不属于领域的项目：项目放在这里就拿出领域，成为第一项。
        Assert.True(Drop(store, model, V.Project(report), Slot()));
        Assert.Equal(["周报"], Projects(store, null));
        // 有了：别的项目放在这里排在它前面；领域不进项目那一组。
        var other = store.CreateProject("年会", work);
        model.Update(store.Sidebar());
        Assert.True(Drop(store, model, V.Project(other), Slot()));
        Assert.Equal(["年会", "周报"], Projects(store, null));
        Assert.Null(model.Insertion(V.Area(home), Slot()));
    }
}

/// 移动弹窗（T26b、UI19）。
/// 译自 apps/macos/Tests/ErrandSidebarTests/SidebarModelTests.swift 的 QuickMoveModelTests。
[Collection(InterfaceLanguage.Name)]
public class QuickMoveModelTests
{
    public QuickMoveModelTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static QuickMoveModel Model(int count = 1) => new(
        [
            new(new MoveDestination.Inbox(), "收件箱", 0),
            new(new MoveDestination.Project("r"), "读书", 0),
            new(new MoveDestination.Area("w"), "工作", 0),
            new(new MoveDestination.Project("m"), "搬家", 1),
            new(new MoveDestination.Project("s"), "Ship 1.0", 1),
        ], count);

    private static IEnumerable<string> Titles(QuickMoveModel model) => model.Visible.Select(t => t.Title);

    [Fact]
    public void EmptyQueryListsEverythingAndHighlightsTheFirst()
    {
        var m = Model(count: 2);
        Assert.Equal(["收件箱", "读书", "工作", "搬家", "Ship 1.0"], Titles(m));
        Assert.Equal("收件箱", m.Highlighted?.Title);
        Assert.Equal("移动 2 项到…", m.Heading);
    }

    [Fact]
    public void TypingFiltersBySubstringCaseInsensitively()
    {
        var m = Model();
        m.SetQuery("搬", composing: false);
        Assert.Equal(["搬家"], Titles(m));
        m.SetQuery("SHIP", composing: false);
        Assert.Equal(["Ship 1.0"], Titles(m));
        Assert.Equal("移动到…", m.Heading);
    }

    [Fact]
    public void CompositionDoesNotFilterOrConfirm()
    {
        var m = Model();
        m.SetQuery("ban", composing: true);
        Assert.Equal(5, m.Visible.Count); // 组字期间不过滤（ui-design §5.11）
        Assert.Null(m.Confirm(composing: true)); // 回车选的是候选字
        m.SetQuery("搬", composing: false);
        Assert.Equal(new MoveDestination.Project("m"), m.Confirm(composing: false));
    }

    [Fact]
    public void ArrowsMoveTheHighlightAndClamp()
    {
        var m = Model();
        m.MoveHighlight(-1);
        Assert.Equal("收件箱", m.Highlighted?.Title);
        m.MoveHighlight(1);
        m.MoveHighlight(1);
        Assert.Equal("工作", m.Highlighted?.Title);
        for (var i = 0; i < 10; i++) m.MoveHighlight(1);
        Assert.Equal("Ship 1.0", m.Highlighted?.Title);
        Assert.Equal(new MoveDestination.Project("s"), m.Confirm(composing: false));
        m.Highlight(1); // 鼠标悬停
        m.Highlight(9);
        Assert.Equal("读书", m.Highlighted?.Title);
    }

    [Fact]
    public void FilterResetsTheHighlightAndNoMatchConfirmsNothing()
    {
        var m = Model();
        m.MoveHighlight(3);
        m.SetQuery("读", composing: false);
        Assert.Equal("读书", m.Highlighted?.Title);
        m.SetQuery("zzz", composing: false);
        m.MoveHighlight(1);
        Assert.Null(m.Highlighted);
        Assert.Null(m.Confirm(composing: false));
    }

    [Fact]
    public void TargetsComeFromTheSidebarInTheSameOrder()
    {
        using var store = Recording(new LocalDay(2026, 12, 18));
        var loose = store.CreateProject("读书");
        var work = store.CreateArea("工作");
        var p = store.CreateProject("搬家", work);
        var m = new QuickMoveModel(store.Sidebar(), 1);
        Assert.Equal<MoveDestination>(
            [new MoveDestination.Inbox(), new MoveDestination.Project(loose), new MoveDestination.Area(work), new MoveDestination.Project(p)],
            m.Visible.Select(t => t.Destination));
        Assert.Equal([0, 0, 0, 1], m.Visible.Select(t => t.Depth));
        Assert.Equal("收件箱", m.Visible[0].Title);
    }
}

/// 侧边栏上的文字：项目的截止日（SidebarControllerTests.testTheTextFollowsThings）、新建列表菜单（NewListMenuTests 的文案）。
[Collection(InterfaceLanguage.Name)]
public class SidebarTextTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    [Theory]
    [InlineData("zh-Hans", "2026-12-18", "今天", true)]
    [InlineData("zh-Hans", "2026-12-16", "已过 2 天", true)]
    [InlineData("zh-Hans", "2026-12-22", "还剩 4 天", false)]
    [InlineData("zh-Hans", "2026-12-25", "还剩 7 天", false)]
    [InlineData("zh-Hans", "2026-12-26", "12月26日", false)]
    [InlineData("en", "2026-12-18", "today", true)]
    [InlineData("en", "2026-12-22", "4d left", false)]
    [InlineData("en", "2026-12-17", "1d ago", true)]
    [InlineData("en", "2027-05-16", "5/16", false)]
    public void TheTextFollowsThings(string language, string day, string text, bool isDue)
    {
        L10n.Current = new Localizer([language]);
        Assert.Equal(new RowFormat.Deadline(text, isDue), RowFormat.SidebarDeadline(LocalDay.Parse(day)!.Value, D));
    }

    [Fact]
    public void RowsHaveTheSidebarIconsBoldTitlesAndDescriptionsWithoutShortcuts()
    {
        L10n.Current = new Localizer(["zh-Hans"]);
        Assert.Equal(
            [
                new("project.create", ListIcon.Project, "新建项目", "确定一个目标，然后一项一项地完成它。"),
                new("area.create", ListIcon.Area, "新建领域", "按不同的职责（如家庭或工作）把项目和待办分组。"),
            ],
            NewListMenuRow.Standard);
    }

    [Fact]
    public void EnglishStringsFollowThings()
    {
        L10n.Current = new Localizer(["en"]);
        Assert.Equal(["New Project", "New Area"], NewListMenuRow.Standard.Select(r => r.Title));
        Assert.Equal(
            [
                "Define a goal, then work towards it one to-do at a time.",
                "Group your projects and to-dos based on different responsibilities, such as Family or Work.",
            ],
            NewListMenuRow.Standard.Select(r => r.Detail));
    }
}

/// 文案的占位符是 Mac 的写法，C# 这边自己填（Mac 上是 String(format:)）。
public class L10nFillTests
{
    [Theory]
    [InlineData("移动 %d 项到…", "移动 2 项到…")]
    [InlineData("%d月%d日", "2月5日")]
    [InlineData("%02d:%02d", "02:05")]
    [InlineData("%2$d/%1$d", "5/2")]
    [InlineData("%d%% of %d", "2% of 5")]
    [InlineData("100%", "100%")]
    public void PlaceholdersFollowTheMacFormat(string template, string expected) => Assert.Equal(expected, L10n.Fill(template, 2, 5));

    [Fact]
    public void TextIsPutInAsIs() => Assert.Equal("前往 %d", L10n.Fill("前往 %@", "%d"));

    /// 两种语言里每一条文案的占位符都认得：填完不剩百分号（单独写的 `%` 除外）。
    [Fact]
    public void EveryPlaceholderInTheResourcesIsUnderstood() => Assert.All(
        Localizer.BundledTables.Values.SelectMany(table => table),
        entry => Assert.DoesNotMatch("%[^%\\s]", L10n.Fill(entry.Value, 1, 2, 3, 4, 5, 6, 7, 8, 9)));
}
