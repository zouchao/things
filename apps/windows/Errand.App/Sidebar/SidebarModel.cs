// 侧边栏的模型：七个系统视图 + 领域/项目树、计数、领域折叠（持久化）、拖放目标。
// 移植自 apps/macos/Sources/ErrandSidebar/SidebarModel.swift。
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.Sidebar;

/// <param name="View">打开哪个列表。</param>
/// <param name="Title">名字。</param>
/// <param name="Icon">彩色列表图标（I1）；项目行画进度饼图，不用它。</param>
public sealed record SidebarItem(ViewID View, string Title, ListIcon Icon)
{
    /// 侧边栏只给收件箱和今天显示数字（ui-design.md §3 草图）；其余为 null。
    /// 灰色的这个不含红色那个里的（N36，Things：今天 8 行，红 1、灰 7）。
    public int? Count { get; init; }
    public int Depth { get; init; }
    /// 项目进度（已完成 / 总数，不含已取消），用于进度环。
    public double? Progress { get; init; }
    public bool IsCollapsed { get; init; }
    /// 收件箱和今天：截止日期是今天或已过期的数，红色小块（H2、N36，Things）；其余为 null。
    public int? DueCount { get; init; }
    /// 项目的截止日（L3），右边的「今天」「还剩 4 天」「5/16」；没有截止日为 null。
    public RowFormat.Deadline? Deadline { get; init; }
    /// 项目已完成、还没入日志（L2）：灰色的勾代替进度饼。
    public bool IsClosed { get; init; }
}

/// 表格里的一行。
public closed record SidebarRow
{
    public sealed record Entry(SidebarItem Item) : SidebarRow;
    /// 组与组之间的空行（H2，Things 的分组间距）。
    public sealed record Gap : SidebarRow;
    /// 固定列表和自己的列表之间的横线（N22）。
    public sealed record Separator : SidebarRow;

    public SidebarItem? ItemOrNull => (this as Entry)?.Item;
}

/// 侧边栏里正在起名的新列表（N4）：名字提交前只是一行，不在库里。
public closed record SidebarDraft
{
    /// 新项目，放在这个领域（null 是不属于领域的项目）的最后。
    public sealed record Project(string? AreaId) : SidebarDraft;
    /// 新领域，放在最后。
    public sealed record Area : SidebarDraft;
}

/// 点折叠箭头时按着的键（K4）。
public enum ToggleScope
{
    /// 只翻转这一个领域（普通点击、← / →）。
    One,
    /// Ctrl + 点击：全部领域跟着这个领域一起翻转。
    All,
    /// Ctrl+Alt + 点击：只展开这一个，别的都折叠。
    Only,
}

/// 侧边栏里拖动排序（N6）：放下之后发哪条命令。`After` / `Before` 是同一组里放下处上下相邻的那两项。
public closed record SidebarInsertion
{
    public sealed record Area(string Id, string? After, string? Before) : SidebarInsertion;
    /// `AreaId` 为 null 是不属于领域的那一组。
    public sealed record Project(string Id, string? AreaId, string? After, string? Before) : SidebarInsertion;
}

public sealed class SidebarModel
{
    private SidebarSnapshot snapshot;
    private readonly SidebarCollapseState collapse;
    /// 项目截止日「还剩 N 天」从哪天算（L3）。
    private LocalDay today;

    public SidebarModel(SidebarSnapshot snapshot, SidebarCollapseState collapse, LocalDay? today = null)
    {
        this.snapshot = snapshot;
        this.collapse = collapse;
        this.today = today ?? LocalDay.Today();
        Rebuild();
    }

    /// 可以选中的项，按显示顺序（没有空行）。
    public IReadOnlyList<SidebarItem> Items { get; private set; } = [];

    /// 显示用的行：分组之间插入空行，自己的列表（项目、领域）前面是横线。
    public IReadOnlyList<SidebarRow> Rows { get; private set; } = [];

    /// 起名那一行的占位视图（不是真实的 ID）。
    public static ViewID DraftProject { get; } = new ViewID.Project("new:project");
    public static ViewID DraftArea { get; } = new ViewID.Area("new:area");

    public SidebarDraft? Draft
    {
        get;
        set
        {
            if (field == value) return;
            field = value;
            Rebuild();
        }
    }

    /// 窗口正打开的列表。垃圾箱空着时不显示（N16，Things）；正打开着的垃圾箱变空了也留着，切走才收起。
    public ViewID? Showing
    {
        get;
        set
        {
            if (field == value) return;
            field = value;
            Rebuild();
        }
    }

    public void Update(SidebarSnapshot snapshot, LocalDay? today = null)
    {
        this.snapshot = snapshot;
        this.today = today ?? this.today;
        Rebuild();
    }

    public void Toggle(string area, ToggleScope scope = ToggleScope.One)
    {
        var collapsed = !collapse.IsCollapsed(area);
        switch (scope)
        {
            case ToggleScope.One:
                collapse.Set(area, collapsed);
                break;
            case ToggleScope.All:
                foreach (var a in snapshot.Areas) collapse.Set(a.Id, collapsed);
                break;
            case ToggleScope.Only:
                foreach (var a in snapshot.Areas) collapse.Set(a.Id, a.Id != area);
                break;
        }
        Rebuild();
    }

    public static string SystemTitle(ViewID view) => L10n.Text($"view.{view}");

    /// Ctrl+1…Ctrl+7（ui-design.md §7）。
    public static ViewID? ViewForShortcut(string key) =>
        int.TryParse(key, out var n) && n >= 1 && n <= ViewID.System.Count ? ViewID.System[n - 1] : null;

    /// 拖到侧边栏某一项时的移动目标；不能放的项返回 null。
    public static MoveDestination? Destination(ViewID view) => MoveDestination.From(view);

    /// 把任务拖到侧边栏某一项上（T08）。返回是否接受。
    public static bool Drop(IReadOnlyList<string> ids, ViewID view, ITaskStore store)
    {
        if (ids.Count == 0 || Destination(view) is not { } destination) return false;
        store.Move(ids, destination);
        return true;
    }

    /// 把领域或项目 `dragged` 插在第 `row` 行前面（`row == Rows.Count` 是最后）时放到哪里；不能放的位置返回 null。
    /// - 领域：只能在领域和领域之间（某个领域行前面、它前面的空行、最后），项目跟着走。
    /// - 项目：在某个项目下面、展开的领域行下面（那个领域的第一个），或不属于领域的那一组里；
    ///   折叠的领域下面、系统列表之间不行。
    /// - 横线那一行算它下面的第一个位置（N22）。
    public SidebarInsertion? Insertion(ViewID dragged, int row)
    {
        if (row < 0 || row > Rows.Count) return null;
        if (row < Rows.Count && Rows[row] is SidebarRow.Separator) return Insertion(dragged, row + 1);
        return dragged switch
        {
            ViewID.Area(var id) => AreaInsertion(id, row),
            ViewID.Project(var id) => ProjectInsertion(id, row),
            _ => null,
        };
    }

    private SidebarInsertion? AreaInsertion(string id, int row)
    {
        string? before = null;
        if (row < Rows.Count)
        {
            // 空行算它下面那一组的。
            var next = Rows[row].ItemOrNull ?? (row + 1 < Rows.Count ? Rows[row + 1].ItemOrNull : null);
            if (next?.View is not ViewID.Area(var below) || next.View == DraftArea) return null;
            before = below;
        }
        else if (snapshot.Areas.Count == 0)
        {
            return null;
        }
        List<string> areas = [.. snapshot.Areas.Select(a => a.Id)];
        var line = before is not null && areas.IndexOf(before) is >= 0 and var at ? at : areas.Count;
        var (after, next2) = Neighbours(line, areas, id);
        return new SidebarInsertion.Area(id, after, next2);
    }

    private SidebarInsertion? ProjectInsertion(string id, int row)
    {
        var above = row > 0 ? Rows[row - 1].ItemOrNull : null;
        var below = row < Rows.Count ? Rows[row].ItemOrNull : null;
        string? group;
        int line;
        if (above is { View: ViewID.Project(var previous) } && above.View != DraftProject)
        {
            group = AreaOf(previous);
            line = Projects(group).IndexOf(previous) + 1;
        }
        else if (above is { View: ViewID.Area(var area), IsCollapsed: false } && above.View != DraftArea)
        {
            group = area;
            line = 0;
        }
        else if (below is { View: ViewID.Project(var following) } && below.View != DraftProject)
        {
            group = AreaOf(following);
            line = Projects(group).IndexOf(following);
        }
        // 横线下面紧接着领域：不属于领域的那一组还没有行，放在这里就是它的第一个。
        else if (row > 0 && Rows[row - 1] is SidebarRow.Separator && Projects(null).Count == 0)
        {
            group = null;
            line = 0;
        }
        else
        {
            return null;
        }
        var (after, before) = Neighbours(line, Projects(group), id);
        return new SidebarInsertion.Project(id, group, after, before);
    }

    /// 线在 `full`（显示顺序，可能含被拖的那一项）第 `line` 项前面：换成去掉被拖那一项之后的上下邻居。
    private static (string? After, string? Before) Neighbours(int line, List<string> full, string moving)
    {
        var rest = full.Where(id => id != moving).ToList();
        if (full.IndexOf(moving) is >= 0 and var from && from < line) line--;
        return (line > 0 ? rest[line - 1] : null, line < rest.Count ? rest[line] : null);
    }

    private string? AreaOf(string project) => snapshot.Projects.FirstOrDefault(p => p.Id == project)?.AreaId;

    private List<string> Projects(string? area) => [.. snapshot.Projects.Where(p => p.AreaId == area).Select(p => p.Id)];

    /// Things 的分组：[收件箱] · [今天、计划、随时、某天] · [日志、垃圾箱（有东西才有）] · 不属于领域的项目 ·
    /// 每个领域和它的项目各一组。组之间空一行，组里紧挨着。
    /// 前三组是固定的，后面是用户自己的：两部分之间不是空行，是一条横线（N22）；一项自己的都没有就没有线。
    private void Rebuild()
    {
        List<List<SidebarItem>> pinned =
        [
            [System(new ViewID.Inbox(), snapshot.InboxDue)],
            [System(new ViewID.Today(), snapshot.TodayDue), System(new ViewID.Upcoming()), System(new ViewID.Anytime()), System(new ViewID.Someday())],
            [System(new ViewID.Logbook())],
        ];
        if (snapshot.TrashCount > 0 || Showing is ViewID.Trash) pinned[^1].Add(System(new ViewID.Trash()));

        List<List<SidebarItem>> own = [];
        List<SidebarItem> loose = [.. ProjectItems(null, depth: 0)];
        if (loose.Count > 0) own.Add(loose);
        foreach (var area in snapshot.Areas)
        {
            // 在折叠的领域里新建项目：展开它，新的一行才看得见。
            var collapsed = collapse.IsCollapsed(area.Id) && Draft != new SidebarDraft.Project(area.Id);
            List<SidebarItem> group = [new(new ViewID.Area(area.Id), area.Title, ListIcon.Area) { IsCollapsed = collapsed }];
            if (!collapsed) group.AddRange(ProjectItems(area.Id, depth: 1));
            own.Add(group);
        }
        if (Draft is SidebarDraft.Area) own.Add([new(DraftArea, "", ListIcon.Area)]);

        Items = [.. pinned.Concat(own).SelectMany(group => group)];
        Rows = own.Count == 0 ? [.. Spaced(pinned)] : [.. Spaced(pinned), new SidebarRow.Separator(), .. Spaced(own)];
    }

    private SidebarItem System(ViewID view, int? due = null) => new(view, SystemTitle(view), ListIcons.For(view)!.Value)
    {
        Count = due is { } d ? snapshot.Counts.GetValueOrDefault(view) - d : null,
        DueCount = due,
    };

    private IEnumerable<SidebarItem> ProjectItems(string? area, int depth)
    {
        foreach (var p in snapshot.Projects.Where(p => p.AreaId == area))
            yield return new SidebarItem(new ViewID.Project(p.Id), p.Title, ListIcon.Project)
            {
                Depth = depth,
                Progress = p.Progress.Fraction,
                Deadline = p.Deadline is { } day ? RowFormat.SidebarDeadline(day, today) : null,
                IsClosed = p.IsClosed,
            };
        if (Draft == new SidebarDraft.Project(area))
            yield return new SidebarItem(DraftProject, "", ListIcon.Project) { Depth = depth, Progress = 0 };
    }

    private static IEnumerable<SidebarRow> Spaced(List<List<SidebarItem>> groups) => groups.SelectMany((group, index) =>
        group.Select(SidebarRow (item) => new SidebarRow.Entry(item)).Prepend(new SidebarRow.Gap()).Skip(index == 0 ? 1 : 0));
}
