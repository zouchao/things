using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;
using static Errand.App.Tests.StoreTesting;

namespace Errand.App.Tests;

/// I2：移动菜单（Things 文章 9651894）。行的顺序和打勾、长领域折起来、搜索（不分大小写、分组标题、
/// 跨项目和分组的多个词）、没有匹配时新建项目。
/// 译自 apps/macos/Tests/ErrandListTests/MoveMenuModelTests.swift。
[Collection(InterfaceLanguage.Name)]
public class MoveMenuModelTests
{
    private static readonly LocalDay D = new(2026, 12, 18);

    public MoveMenuModelTests() => L10n.Current = new Localizer(["zh-Hans"]);

    /// 侧边栏：一个不属于领域的项目；家庭（3 个项目，另有 2 个以后的）；工作（1 个项目）。
    private static readonly SidebarSnapshot Snapshot = SidebarSnapshot.Empty with
    {
        Projects =
        [
            new("faroe", "Travel to Faroe Islands", null, 0, 0),
            new("rome", "Vacation in Rome", "fam", 1, 3),
            new("bike", "Buy a New Bike", "fam", 0, 0),
            new("eve", "Throw Party for Eve", "fam", 0, 0),
            new("talk", "Prepare Presentation", "work", 0, 0),
        ],
        Areas = [new("fam", "Family"), new("work", "Work")],
        // L3：以后的项目（某天、开始日在以后）折在「显示另外 N 个以后的项目」后面，不是按个数折。
        LaterProjects = [new("roof", "Fix the roof", "fam", 0, 0), new("dog", "Adopt a dog", "fam", 0, 0, IsSomeday: true)],
    };

    private static readonly MoveMenuHeading[] Headings = [new("prep", "faroe", "Preparation"), new("buy", "rome", "Things to buy")];

    private static readonly MoveTarget Inbox = new MoveTarget.Inbox(), NoProject = new MoveTarget.NoProject();
    private static MoveTarget Project(string id) => new MoveTarget.Project(id);
    private static MoveTarget Area(string id) => new MoveTarget.Area(id);
    private static MoveTarget Heading(string id, string project) => new MoveTarget.Heading(id, project);
    private static MoveTarget NewProject(string title) => new MoveTarget.NewProject(title);

    private static IEnumerable<MoveTarget?> Targets(MoveMenuModel m) => m.Rows.Select(r => r.Target);

    [Fact]
    public void RowsComeInThingsOrderWithTheCurrentDestinationTicked()
    {
        MoveMenuModel m = new(Snapshot, Headings, current: Project("rome"));
        Assert.Equal(
            [
                "收件箱", "无项目", "", "Travel to Faroe Islands", "",
                "Family", "Vacation in Rome", "Buy a New Bike", "Throw Party for Eve", "显示另外 2 个以后的项目",
                "", "Work", "Prepare Presentation",
            ],
            m.Titles);
        Assert.Equal([Project("rome")], m.Rows.Where(r => r.IsCurrent).Select(r => r.Target));
        Assert.Equal(Project("rome"), m.Highlighted?.Target);
        Assert.Equal(1, m.Rows[6].Depth); // 项目缩进在领域下面
        Assert.Equal((0.75, null), (m.Rows[6].Progress, m.Rows[5].Progress));
        Assert.DoesNotContain("Preparation", m.Titles); // 分组标题要输入才出现
    }

    [Fact]
    public void ArrowsSkipSeparatorsAndShowMoreExpandsInPlace()
    {
        MoveMenuModel m = new(Snapshot, current: Inbox);
        Assert.Equal(Inbox, m.Highlighted?.Target);
        m.MoveHighlight(1);
        m.MoveHighlight(1);
        Assert.Equal(Project("faroe"), m.Highlighted?.Target); // 跳过分隔线
        for (var i = 0; i < m.Rows.Count && m.Highlighted?.Title != "显示另外 2 个以后的项目"; i++) m.MoveHighlight(1);
        Assert.Equal("显示另外 2 个以后的项目", m.Highlighted?.Title);
        Assert.Null(m.Confirm(composing: false)); // 展开，不移动
        Assert.Contains("Fix the roof", m.Titles);
        Assert.True(m.Rows.Single(r => r.Title == "Adopt a dog").IsSomeday);
        Assert.DoesNotContain(m.Titles, title => title.StartsWith("显示另外", StringComparison.Ordinal));
        Assert.Equal("Fix the roof", m.Highlighted?.Title); // 高亮落在第一个被折起来的项目上
        Assert.Equal(Project("roof"), m.Confirm(composing: false));
    }

    [Fact]
    public void SearchIsCaseInsensitiveAndShowsHeadingsAsProjectThenHeading()
    {
        MoveMenuModel m = new(Snapshot, Headings);
        m.SetQuery("ROME", composing: false);
        Assert.Equal([Project("rome"), NewProject("ROME")], Targets(m));
        Assert.Equal(Project("rome"), m.Highlighted?.Target);
        m.SetQuery("prep", composing: false);
        Assert.Equal([Project("talk"), Heading("prep", "faroe"), NewProject("prep")], Targets(m));
        Assert.Equal(("Preparation", "Travel to Faroe Islands"), (m.Rows[1].Title, m.Rows[1].Context));
        Assert.Equal("Work", m.Rows[0].Context); // 项目行后面是它的领域
    }

    [Fact]
    public void WordsMayMatchAcrossTheProjectAndTheHeading()
    {
        MoveMenuModel m = new(Snapshot, Headings);
        m.SetQuery("far prep", composing: false);
        Assert.Equal([Heading("prep", "faroe"), NewProject("far prep")], Targets(m));
        Assert.Equal(Heading("prep", "faroe"), m.Confirm(composing: false));
        m.SetQuery("faroe", composing: false);
        // 只有项目名匹配时，不把它下面的分组都列出来
        Assert.Equal([Project("faroe"), NewProject("faroe")], Targets(m));
    }

    [Fact]
    public void NoMatchOffersNewProjectAndAnExactNameDoesNot()
    {
        MoveMenuModel m = new(Snapshot);
        m.SetQuery("Build a tre", composing: false);
        Assert.Equal(["新建项目“Build a tre”"], m.Titles);
        Assert.Equal(NewProject("Build a tre"), m.Confirm(composing: false));
        m.SetQuery("vacation in rome", composing: false);
        Assert.Equal([Project("rome")], Targets(m));
    }

    [Fact]
    public void CompositionNeitherFiltersNorConfirms()
    {
        MoveMenuModel m = new(Snapshot);
        m.SetQuery("luoma", composing: true);
        Assert.Equal("", m.Query);
        Assert.Null(m.Confirm(composing: true));
    }

    [Fact]
    public void ProjectsMoveToNoAreaOrAnAreaAndHeadingsOnlyToProjects()
    {
        MoveMenuModel project = new(Snapshot, subject: MoveSubject.Project, current: Area("fam"));
        Assert.Equal(["无领域", "", "Family", "", "Work"], project.Titles);
        Assert.Equal(Area("fam"), project.Highlighted?.Target);
        MoveMenuModel heading = new(Snapshot, subject: MoveSubject.Heading, current: Project("faroe"));
        Assert.Equal(Project("faroe"), Targets(heading).First(t => t is not null));
        Assert.DoesNotContain(heading.Rows, r => r.Target == Inbox || r.Target == NoProject || r.Target == Area("fam"));
        heading.SetQuery("zzz", composing: false);
        Assert.Empty(heading.Rows); // 只有任务能在这里新建项目
        Assert.Null(heading.HighlightedIndex);
    }

    [Fact]
    public void CurrentDestinationOfARow()
    {
        using var store = InMemory(D);
        var p = store.CreateProject("搬家");
        var h = store.CreateHeading("打包", p);
        string a = store.Create("a", V.Inbox), b = store.Create("b", V.Anytime), c = store.Create("c", V.Project(p)), d = store.Create("d", V.Project(p));
        store.MoveToHeading([c], h);
        var area = store.CreateArea("家");
        var e = store.Create("e", V.Area(area));
        Assert.Equal([Inbox, NoProject, Heading(h, p), Project(p), Area(area)], new[] { a, b, c, d, e }.Select(id => MoveTarget.Of(store.Task(id))));
    }
}

/// 行的右键菜单有哪些项、标题怎么写；每一项都是目录里能用的命令。
/// 译自 apps/macos/Tests/ErrandAppTests 的 MoveMenuTests、ConvertToProjectTests、ListNotesTests 里菜单的部分；没有「共享」以外的系统项。
[Collection(InterfaceLanguage.Name)]
public class RowContextMenuTests
{
    public RowContextMenuTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static string[] Titles(IEnumerable<RowMenuItem> items) => [.. items.Select(i => i.IsSeparator ? "-" : i.Title)];
    private static string[] Titles(RowMenuSelection selection) => Titles(RowContextMenu.Items(selection));
    private static RowMenuItem Item(RowMenuSelection selection, string title) => RowContextMenu.Items(selection).Single(i => i.Title == title);

    [Fact]
    public void AToDoInItsProject()
    {
        RowMenuSelection s = new() { Container = ContainerKind.Project };
        Assert.Equal(
            [
                "计划…", "移动…", "标签…", "截止日期…", "完成", "快捷操作", "-", "重复…", "显示简介…", "复制任务",
                "转换为项目", "转换为笔记", "删除任务", "-", "从项目中移除", "-", "共享",
            ],
            Titles(s));
        Assert.Equal(["标为完成", "标为取消"], Titles(Item(s, "完成").Submenu));
        var commands = RowContextMenu.Items(s).SelectMany(i => i.Submenu.Prepend(i)).Select(i => i.Command).OfType<string>().ToList();
        Assert.Equal(26, commands.Count);
        Assert.All(commands, id => Assert.True(CommandCatalog.Shared[id] is { IsEnabled: true }, id));
        // 不在项目或领域里的没有「从项目中移除」。
        Assert.Equal(Titles(s)[..13].Concat(["-", "共享"]), Titles(new RowMenuSelection()));
    }

    [Fact]
    public void ConvertToProjectHasNoEllipsisLikeThings()
    {
        L10n.Current = new Localizer(["en"]);
        Assert.Equal("Convert to Project", RowContextMenu.Items(new()).Single(i => i.Command == "todo.convert").Title);
    }

    [Fact]
    public void ANoteHasOnlyWhatANoteHas()
    {
        RowMenuSelection note = new() { Notes = 1, Container = ContainerKind.Project };
        Assert.Equal(
            [
                "计划…", "移动…", "标签…", "快捷操作", "-", "显示简介…", "复制笔记", "转换为任务", "删除笔记", "-", "从项目中移除", "-", "共享",
            ],
            Titles(note));
        var shortcuts = Titles(Item(note, "快捷操作").Submenu);
        Assert.DoesNotContain(shortcuts, title => title.Contains("截止"));
        Assert.NotEqual("-", shortcuts[^1]);
        Assert.Equal(["复制 2 条笔记", "将 2 条笔记转换为任务", "删除 2 条笔记"],
            Titles(new RowMenuSelection { Count = 2, Notes = 2 }).Where(t => t.Contains("笔记") || t.Contains("转换")));
        // 任务和笔记混着选：两种转换都没有。
        Assert.Equal(["复制 2 项", "删除 2 项"], Titles(new RowMenuSelection { Count = 2, Notes = 1 }).Where(t => t.Contains("2 ") || t.Contains("转换")));
    }

    /// 其余的选中情况，Mac 上散在几个界面测试里。
    [Fact]
    public void ProjectsClosedRevealableAndTrashedSelections()
    {
        RowMenuSelection project = new() { Projects = 1, Container = ContainerKind.Area };
        Assert.Contains("删除项目", Titles(project));
        Assert.DoesNotContain(Titles(project), title => title.Contains("转换") || title.Contains("移除"));
        Assert.Contains("删除 2 个任务", Titles(new RowMenuSelection { Count = 2 }));
        Assert.Contains("将 2 个任务转换为项目", Titles(new RowMenuSelection { Count = 2 }));
        Assert.Contains("删除 2 个项目", Titles(new RowMenuSelection { Count = 2, Projects = 2 }));
        Assert.Equal(["标为未完成", "标为取消"], Titles(Item(new() { Closed = true }, "完成").Submenu));
        Assert.Equal(["从领域中移除", "在领域中显示", "-", "共享"], Titles(new RowMenuSelection { Container = ContainerKind.Area, Revealable = true })[^4..]);
        Assert.Equal(["从项目中移除", "在项目中显示", "-", "共享"], Titles(new RowMenuSelection { Container = ContainerKind.Project, Revealable = true })[^4..]);
        Assert.Equal(["放回原处", "-", "显示简介…", "-", "共享"], Titles(new RowMenuSelection { Trashed = true }));
        Assert.True(RowContextMenu.Items(new())[^1].IsShare);
    }
}
