// B3 新增的列表模型规则：分组、键盘移动与拖拽等价、编辑草稿只提交一次、多选收起卡片。
// 译自 apps/macos/Tests/ErrandListTests/TaskListModelSectionTests.swift。
using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

internal static class ModelTesting
{
    public static TaskListModel Model(ViewID view, LocalDay today, params ValueList<TaskSection> sections) => new(new ViewResult(view, "", sections), today);

    public static TaskSection Section(TaskSectionKind kind, params string[] ids) => new(kind, ids.Select(id => new TaskRow(id, id)).ToValueList());

    public static void AssertIds(TaskListModel m, params string[] ids) => Assert.Equal(ids, m.Rows.Select(r => r.Id));

    public static IReadOnlySet<string> Set(params string[] ids) => new HashSet<string>(ids);
}

[Collection(InterfaceLanguage.Name)]
public sealed class TaskListModelSectionTests
{
    public TaskListModelSectionTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18);
    private static readonly TaskSectionKind Plain = new TaskSectionKind.Plain();
    private static readonly TaskSectionKind Evening = new TaskSectionKind.Evening();

    private static TaskListModel Model(ViewID view, params ValueList<TaskSection> sections) => ModelTesting.Model(view, D, sections);
    private static TaskSection Section(TaskSectionKind kind, params string[] ids) => ModelTesting.Section(kind, ids);
    private static void AssertIds(TaskListModel m, params string[] ids) => ModelTesting.AssertIds(m, ids);
    private static IReadOnlySet<string> Set(params string[] ids) => ModelTesting.Set(ids);

    /// 今天视图：A、B 在普通组，E 在今晚。
    private static TaskListModel TodayModel() => Model(V.Today, Section(Plain, "A", "B"), Section(Evening, "E"));

    [Fact]
    public void SectionsBecomeHeaderRowsExceptThePlainOne()
    {
        var m = TodayModel();
        AssertIds(m, "A", "B", "header:evening", "E");
        Assert.Equal(TaskListRowKind.Header, m.Rows[2].Kind);
        Assert.Equal("今晚", m.Rows[2].Title);
        Assert.Equal(Evening, m.Rows[3].Section);
        Assert.Equal(TaskListModel.HeaderHeight + TaskListModel.EveningGap, m.HeightOfRow(2));
    }

    [Fact]
    public void DroppingBelowTheEveningHeaderMovesIntoEvening()
    {
        var m = TodayModel();
        var result = m.Move(["A"], 3);
        AssertIds(m, "B", "header:evening", "A", "E");
        Assert.Equal(new MoveResult(["A"], Before: "E", After: null, Evening), result);
    }

    [Fact]
    public void DroppingAboveTheEveningHeaderMovesToTheEndOfThePlainGroup()
    {
        var m = TodayModel();
        var result = m.Move(["E"], 2);
        AssertIds(m, "A", "B", "E", "header:evening");
        Assert.Equal(new MoveResult(["E"], Before: null, After: "B", Plain), result);
    }

    [Fact]
    public void HeadersAreNeverMoved()
    {
        var m = TodayModel();
        var result = m.Move(["header:evening", "B"], 0);
        Assert.Equal(["B"], result.Ids);
        AssertIds(m, "B", "A", "header:evening", "E");
    }

    [Fact]
    public void DropAboveTheFirstHeaderLandsInTheFirstSection()
    {
        var m = Model(V.Upcoming,
            Section(new TaskSectionKind.Day(D.AddingDays(1)), "A"), Section(new TaskSectionKind.Day(D.AddingDays(2)), "B"));
        var result = m.Move(["B"], 0);
        Assert.Equal(new TaskSectionKind.Day(D.AddingDays(1)), result.Section);
        Assert.Equal(TaskListRowKind.Header, m.Rows[0].Kind);
    }

    // 键盘移动 = 拖拽（UI06、UX11）

    [Fact]
    public void CommandUpIsTheSameAsDraggingAboveTheRowAbove()
    {
        TaskListModel dragged = TodayModel(), keyed = TodayModel();
        var drag = dragged.Move(["B"], 0);
        Assert.Equal(drag, keyed.Nudge(["B"], -1));
        Assert.Equal(dragged.Rows, keyed.Rows);
    }

    [Fact]
    public void CommandDownCrossesIntoTheNextSectionLikeADrop()
    {
        TaskListModel dragged = TodayModel(), keyed = TodayModel();
        var key = keyed.Nudge(["B"], 1);
        Assert.Equal(dragged.Move(["B"], 3), key);
        Assert.Equal(Evening, key?.Section);
        AssertIds(keyed, "A", "header:evening", "B", "E");
    }

    [Fact]
    public void CommandUpCrossesBackAboveTheHeader() =>
        Assert.Equal(new MoveResult(["E"], Before: null, After: "B", Plain), TodayModel().Nudge(["E"], -1));

    [Fact]
    public void NudgeAtTheEdgesDoesNothing()
    {
        var m = TodayModel();
        Assert.Null(m.Nudge(["A"], -1));
        Assert.Null(m.Nudge(["E"], 1));
        AssertIds(m, "A", "B", "header:evening", "E");
    }

    [Fact]
    public void MoveToTopAndBottomStayInTheSection()
    {
        var m = new TaskListModel(new[] { "A", "B", "C" }.Select(id => new TaskListRow(id, id)));
        Assert.Equal(new MoveResult(["C"], Before: "A", After: null, Plain), m.MoveToEdge(["C"], top: true));
        AssertIds(m, "C", "A", "B");
        Assert.Equal(new MoveResult(["C"], Before: null, After: "B", Plain), m.MoveToEdge(["C"], top: false));
        AssertIds(m, "A", "B", "C");

        // 是普通组的底部，不是整个列表的底部
        var t = TodayModel();
        Assert.Equal(Plain, t.MoveToEdge(["A"], top: false)?.Section);
        AssertIds(t, "B", "A", "header:evening", "E");
    }

    [Fact]
    public void PositionDescriptionNamesTheGroupAndPlace()
    {
        var m = TodayModel();
        m.Nudge(["B"], 1);
        Assert.Equal("B，今晚第 1 项，共 2 项", m.PositionDescription("B"));
        Assert.Equal("A，第 1 项，共 1 项", m.PositionDescription("A"));
    }

    // 编辑草稿（UX02）

    [Fact]
    public void DraftCommitsOnceAndOnlyWhenChanged()
    {
        var m = TodayModel();
        m.Expand("A");
        Assert.Null(m.SaveDraft()); // 还没输入
        m.UpdateDraft("A2", null);
        Assert.Equal(new TaskEdit("A", "A2", null), m.SaveDraft());
        Assert.Null(m.SaveDraft()); // 同样的内容存第二次什么也不做
        Assert.Null(m.Collapse());
        Assert.Null(m.Draft);
    }

    [Fact]
    public void ExpandingAnotherRowFinishesThePreviousDraft()
    {
        var m = TodayModel();
        m.Expand("A");
        m.UpdateDraft(null, "备注");
        Assert.Equal(new TaskEdit("A", null, "备注"), m.Expand("B"));
        Assert.Equal("B", m.Draft?.Id);
    }

    [Fact]
    public void SelectingSeveralRowsCollapsesTheCardAndCommits()
    {
        var m = TodayModel();
        m.Select(Set("A"));
        m.Expand("A");
        m.UpdateDraft("A2", null);
        Assert.Null(m.Select(Set("A"))); // 再选一次打开着的行，接着编辑
        Assert.Equal(new TaskEdit("A", "A2", null), m.Select(Set("A", "B")));
        Assert.Null(m.ExpandedId);
        Assert.True(m.SelectedIds.SetEquals(["A", "B"]));
    }

    [Fact]
    public void RefreshFromStoreKeepsTheDraftAndSelection()
    {
        var m = TodayModel();
        m.Select(Set("B"));
        m.Expand("B");
        m.UpdateDraft("B2", null);
        m.Replace(Model(V.Today, Section(Plain, "B", "C")));
        AssertIds(m, "B", "C");
        Assert.Equal("B", m.ExpandedId);
        Assert.Equal("B2", m.Draft?.Title);
        Assert.Equal(["B"], m.SelectedIds);
        Assert.Equal(new TaskEdit("B", "B2", null), m.Collapse());
    }

    [Fact]
    public void RefreshDropsSelectionOfRowsThatLeftTheList()
    {
        var m = TodayModel();
        m.Select(Set("A", "B"));
        m.Replace(Model(V.Today, Section(Plain, "B")));
        Assert.Equal(["B"], m.SelectedIds);
    }

    [Fact]
    public void HeadersCannotBeExpanded()
    {
        var m = TodayModel();
        m.Expand("header:evening");
        Assert.Null(m.ExpandedId);
    }
}

[Collection(InterfaceLanguage.Name)]
public sealed class RowFormatTests
{
    public RowFormatTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static readonly LocalDay D = new(2026, 12, 18); // 周五

    private static string Title(TaskSectionKind kind) => RowFormat.Title(kind, D);

    /// 同一条规则换成英文资源：文案来自 Localizer，不是写死的中文（B3 §7 第 6 条）。
    [Fact]
    public void TextComesFromTheLocalizer()
    {
        L10n.Current = new Localizer(["en"]);
        Assert.Equal("Due today", RowFormat.DeadlineText(D, D).Text);
        Assert.Equal("This Evening", Title(new TaskSectionKind.Evening()));
        Assert.Equal("Tomorrow", Title(new TaskSectionKind.Day(D.AddingDays(1))));
    }

    [Theory]
    [InlineData("en")]
    [InlineData("zh-Hans")]
    public void EveryListAndSidebarKeyIsInBothLanguages(string language)
    {
        foreach (var key in (string[])["row.untitled", "status.open", "status.completed", "status.canceled", "list.position",
            "section.evening", "deadline.today", "deadline.overdue", "sidebar.count", "announce.moved",
            "view.inbox", "view.trash", "move.placeholder", "date.weekday.1", "date.weekday.7"])
            Assert.True(Localizer.BundledTables[language].ContainsKey(key), $"{language} is missing {key}");
    }

    [Fact]
    public void DeadlineTextSaysOverdueInWordsNotOnlyColour()
    {
        Assert.Equal(new RowFormat.Deadline("已过期 12月17日", true), RowFormat.DeadlineText(D.AddingDays(-1), D));
        Assert.Equal(new RowFormat.Deadline("今天到期", true), RowFormat.DeadlineText(D, D));
        Assert.Equal(new RowFormat.Deadline("周一", false), RowFormat.DeadlineText(D.AddingDays(3), D));
        Assert.Equal(new RowFormat.Deadline("1月17日", false), RowFormat.DeadlineText(D.AddingDays(30), D));
    }

    [Fact]
    public void SectionTitles()
    {
        Assert.Equal("今晚", Title(new TaskSectionKind.Evening()));
        Assert.Equal("明天", Title(new TaskSectionKind.Day(D.AddingDays(1))));
        Assert.Equal("12月20日 周日", Title(new TaskSectionKind.Day(D.AddingDays(2))));
        Assert.Equal("2027年1月", Title(new TaskSectionKind.Month(new LocalDay(2027, 1, 1))));
        Assert.Equal("12月", Title(new TaskSectionKind.Month(new LocalDay(2026, 12, 1))));
    }

    /// 随时、某天按项目分组（F1）：分组标题就是项目名，行里不重复。
    [Fact]
    public void StarOnlyOutsideTodayAndProjectNameOnlyInAggregateViews()
    {
        var row = new TaskRow("a", "a") { Container = new Container.Project("p"), ContainerTitle = "搬家", IsInToday = true };
        var inAnytime = TaskListRow.From(row, V.Anytime, D);
        Assert.True(inAnytime.ShowsTodayStar);
        Assert.Null(inAnytime.ContainerTitle);
        Assert.Equal("搬家", TaskListRow.From(row, V.Inbox, D).ContainerTitle);
        Assert.False(TaskListRow.From(row, V.Today, D).ShowsTodayStar);
        Assert.Null(TaskListRow.From(row, V.Project("p"), D).ContainerTitle);
    }
}

/// 新任务入库时，核心的变更通知可能已经把真实行带进列表，于是同一个任务有占位行和真实行两行。
/// 用户正在编辑的是占位行：要保留它（换成真实 ID），删掉重复的真实行；否则编辑中的单元格被删，
/// 输入被打断，新任务也会排到别处、对不齐。
public sealed class AdoptPendingTests
{
    private static TaskListModel Model() => new([new TaskListRow("a", "读苏轼传")]);

    [Fact]
    public void WhenTheRealRowAlreadyArrivedTheEditedRowIsKeptAndTheDuplicateRemoved()
    {
        var m = Model();
        m.InsertPending("a");
        var pending = m.ExpandedId!;
        m.UpdateDraft("买牛奶", null);
        // 变更通知已经把真实行带进来（排在别处）
        m.Replace(new TaskListModel([new TaskListRow("real", "买牛奶"), new TaskListRow("a", "读苏轼传")]));
        ModelTesting.AssertIds(m, "real", "a", pending);

        Assert.Equal(0, m.Adopt(pending, "real")); // 删的是重复的真实行

        ModelTesting.AssertIds(m, "a", "real"); // 一个任务一行，在用户正编辑的位置
        Assert.Equal("real", m.ExpandedId);
        Assert.Equal("买牛奶", m.Draft?.Title); // 草稿接着用
    }

    [Fact]
    public void WhenTheRealRowHasNotArrivedThePendingRowIsRenamedInPlace()
    {
        var m = Model();
        m.InsertPending("a");
        Assert.Null(m.Adopt(m.ExpandedId!, "real")); // 没有删掉什么
        ModelTesting.AssertIds(m, "a", "real");
    }
}
