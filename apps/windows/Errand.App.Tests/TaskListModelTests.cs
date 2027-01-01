// 列表交互规则：选择、拖拽排序、原地展开。控件只负责绘制，这些规则在模型里测。
// 译自 apps/macos/Tests/ErrandListTests/TaskListModelTests.swift。
using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Tests;

[Collection(InterfaceLanguage.Name)]
public sealed class TaskListModelTests
{
    public TaskListModelTests() => L10n.Current = new Localizer(["zh-Hans"]);

    private static TaskListModel Model(params string[] titles) => new(titles.Select((title, i) => new TaskListRow($"t{i}", title)));

    private static readonly TaskSectionKind Plain = new TaskSectionKind.Plain();

    private static void AssertTitles(TaskListModel m, params string[] titles) => Assert.Equal(titles, m.Rows.Select(r => r.Title));

    [Fact]
    public void MovingOneRowDownKeepsOthersInOrder()
    {
        var m = Model("A", "B", "C", "D");
        var moved = m.Move(["t0"], 3);
        AssertTitles(m, "B", "C", "A", "D");
        Assert.Equal(new MoveResult(["t0"], Before: "t3", After: "t2", Plain), moved);
    }

    /// 被移动的 ID 按列表顺序，不按点的顺序。
    [Fact]
    public void MovingNonContiguousSelectionKeepsTheirRelativeOrder()
    {
        var m = Model("A", "B", "C", "D", "E");
        var moved = m.Move(["t3", "t0"], 2);
        AssertTitles(m, "B", "A", "D", "C", "E");
        Assert.Equal(new MoveResult(["t0", "t3"], Before: "t2", After: "t1", Plain), moved);
    }

    [Fact]
    public void MovingToTheEndHasNoBeforeNeighbour()
    {
        var m = Model("A", "B", "C");
        var moved = m.Move(["t0"], 3);
        AssertTitles(m, "B", "C", "A");
        Assert.Null(moved.Before);
        Assert.Equal("t2", moved.After);
    }

    [Fact]
    public void ExpandingARowCollapsesThePreviousOne()
    {
        var m = Model("A", "B");
        m.Expand("t0");
        m.Expand("t1");
        Assert.Equal("t1", m.ExpandedId);
        Assert.Equal(TaskListModel.RowHeight, m.HeightOfRow(0));
        Assert.True(m.HeightOfRow(1) > TaskListModel.RowHeight);
    }

    [Fact]
    public void MovingTheExpandedRowKeepsItExpanded()
    {
        var m = Model("A", "B", "C");
        m.Expand("t0");
        m.Move(["t0"], 3);
        Assert.Equal("t0", m.ExpandedId);
        Assert.True(m.HeightOfRow(2) > TaskListModel.RowHeight);
    }

    /// C# 另加：Swift 的模型是值类型，这里靠 `Copy()` 各改各的（控制器先拿一份试移，再决定发不发命令）。
    [Fact]
    public void CopyDoesNotShareAnythingWithTheOriginal()
    {
        var m = Model("A", "B", "C");
        m.Select(new HashSet<string> { "t0" });
        m.BeginLeaving(["t2"]);
        var copy = m.Copy();
        copy.Move(["t0"], 3);
        copy.Select(new HashSet<string> { "t1" });
        copy.FinishLeaving();
        AssertTitles(m, "A", "B", "C");
        Assert.Equal(["t0"], m.OrderedSelection);
        Assert.Equal(["t2"], m.Leaving.Select(r => r.Id));
    }
}
