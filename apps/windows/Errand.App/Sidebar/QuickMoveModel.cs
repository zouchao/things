// 移植自 apps/macos/Sources/ErrandSidebar/SidebarModel.swift 的 QuickMoveModel。
using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Sidebar;

/// 移动弹窗里的一个目标。
public sealed record QuickMoveTarget(MoveDestination Destination, string Title, int Depth);

/// 移动弹窗（ui-design.md §5.15）：输入过滤，↑↓ 选择，Enter 确认。
public sealed class QuickMoveModel
{
    public IReadOnlyList<QuickMoveTarget> Targets { get; }
    /// 要移动的任务数，用于标题「移动 2 项到…」。
    public int Count { get; }
    public string Query { get; private set; } = "";
    public IReadOnlyList<QuickMoveTarget> Visible { get; private set; }
    public int? HighlightedIndex { get; private set; }

    public QuickMoveModel(IReadOnlyList<QuickMoveTarget> targets, int count)
    {
        Targets = targets;
        Count = count;
        Visible = targets;
        HighlightedIndex = targets.Count == 0 ? null : 0;
    }

    /// 顺序与侧边栏一致：收件箱 → 无领域的项目 → 领域及其项目（缩进）。
    public QuickMoveModel(SidebarSnapshot snapshot, int count) : this(AllTargets(snapshot), count) { }

    private static List<QuickMoveTarget> AllTargets(SidebarSnapshot snapshot)
    {
        IEnumerable<QuickMoveTarget> Projects(string? area, int depth) => snapshot.Projects.Where(p => p.AreaId == area)
            .Select(p => new QuickMoveTarget(new MoveDestination.Project(p.Id), p.Title, depth));
        return
        [
            new(new MoveDestination.Inbox(), L10n.Text("view.inbox"), 0),
            .. Projects(null, 0),
            .. snapshot.Areas.SelectMany(a => Projects(a.Id, 1).Prepend(new(new MoveDestination.Area(a.Id), a.Title, 0))),
        ];
    }

    public string Heading => Count > 1 ? L10n.Format("move.heading_many", Count) : L10n.Text("command.todo.move");

    public QuickMoveTarget? Highlighted => HighlightedIndex is { } index ? Visible[index] : null;

    /// 输入变化。输入法组字期间不过滤（§5.11），组字结束再按最终文字过滤。
    public void SetQuery(string text, bool composing)
    {
        if (composing) return;
        Query = text;
        var needle = TextMatch.Fold(text.Trim());
        Visible = needle.Length == 0 ? Targets : [.. Targets.Where(t => TextMatch.Matches(t.Title, needle))];
        HighlightedIndex = Visible.Count == 0 ? null : 0;
    }

    public void MoveHighlight(int delta)
    {
        if (Visible.Count > 0) HighlightedIndex = Math.Clamp((HighlightedIndex ?? 0) + delta, 0, Visible.Count - 1);
    }

    public void Highlight(int index)
    {
        if (index >= 0 && index < Visible.Count) HighlightedIndex = index;
    }

    /// Enter：组字期间不响应。
    public MoveDestination? Confirm(bool composing) => composing ? null : Highlighted?.Destination;
}
