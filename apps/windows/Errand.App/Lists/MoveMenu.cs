// I2：Things 的移动菜单（文章 9651894）。移动命令、→ 工具栏按钮、卡片的移动按钮、
// 行的右键菜单、项目和分组的 ··· 菜单、快速添加的目标按钮都打开它。
// 不含界面：行的顺序、当前目标打勾、长领域折起、搜索（含分组标题和跨词匹配）、「新建项目“…”」。
// 移植自 apps/macos/Sources/ErrandList/MoveMenu.swift。
using Errand.App.Commands;
using Errand.App.Platform;
using Errand.App.Store;

namespace Errand.App.Lists;

/// 菜单里要移动的是什么：任务、项目（只能去领域或无领域）、分组标题（只能去项目）、快速添加的草稿。
public enum MoveSubject
{
    Todos, Project, Heading,
    /// 快速添加：只选目标，存的时候才放进去；不能新建项目。「无项目」存成随时（J3，Things 的 Move → No Project）。
    QuickEntry,
}

public closed record MoveMenuRowKind
{
    public sealed record Target(MoveTarget Value) : MoveMenuRowKind;
    /// 「显示另外 N 个以后的项目」：点了在原地展开这个领域。
    public sealed record ShowMore(string Area, int Hidden) : MoveMenuRowKind;
    public sealed record Separator : MoveMenuRowKind;
}

public sealed record MoveMenuRow(MoveMenuRowKind Kind, string Title)
{
    /// 分组标题行的项目名（灰字「项目 › 分组」的前半段）。
    public string? Context { get; init; }
    public int Depth { get; init; }
    public bool IsCurrent { get; init; }
    /// 项目行的进度饼份额（K3：移动菜单里是蓝色的真实进度）；别的行 null。
    public double? Progress { get; init; }
    /// 某天的项目（L3）：饼画虚线。
    public bool IsSomeday { get; init; }

    public MoveTarget? Target => Kind is MoveMenuRowKind.Target(var target) ? target : null;
    public bool IsSelectable => Kind is not MoveMenuRowKind.Separator;
}

/// 菜单能搜到的一个分组标题。
public sealed record MoveMenuHeading(string Id, string ProjectId, string Title);

public sealed class MoveMenuModel
{
    private readonly SidebarSnapshot snapshot;
    private readonly IReadOnlyList<MoveMenuHeading> headings;
    private readonly HashSet<string> expandedAreas = [];

    public MoveSubject Subject { get; }
    /// 当前所在的地方：这一行打勾。
    public MoveTarget? Current { get; }
    public string Query { get; private set; } = "";
    public IReadOnlyList<MoveMenuRow> Rows { get; private set; } = [];
    public int? HighlightedIndex { get; private set; }

    public MoveMenuModel(SidebarSnapshot snapshot, IReadOnlyList<MoveMenuHeading>? headings = null,
        MoveSubject subject = MoveSubject.Todos, MoveTarget? current = null)
    {
        this.snapshot = snapshot;
        this.headings = headings ?? [];
        Subject = subject;
        Current = current;
        Rebuild();
    }

    public MoveMenuRow? Highlighted => HighlightedIndex is { } index ? Rows[index] : null;
    public IEnumerable<string> Titles => Rows.Select(r => r.Title);

    /// 输入变化。输入法组字期间不过滤（§5.11），组字结束再按最终文字过滤。
    public void SetQuery(string text, bool composing)
    {
        if (composing) return;
        Query = text;
        Rebuild();
    }

    public void MoveHighlight(int delta)
    {
        if (HighlightedIndex is not { } index) return;
        do
        {
            index += delta;
            if (index < 0 || index >= Rows.Count) return;
        } while (!Rows[index].IsSelectable);
        HighlightedIndex = index;
    }

    public void Highlight(int index)
    {
        if (index >= 0 && index < Rows.Count && Rows[index].IsSelectable) HighlightedIndex = index;
    }

    /// Enter 或点了一行：返回目标；点了「显示另外 N 个项目」就地展开、返回 null。组字期间不响应。
    public MoveTarget? Confirm(bool composing)
    {
        if (composing || Highlighted is not { } row) return null;
        if (row.Kind is MoveMenuRowKind.ShowMore(var area, _))
        {
            expandedAreas.Add(area);
            var at = HighlightedIndex;
            Rebuild();
            // 展开后高亮停在原位置：就是第一个被折起来的项目。
            if (at < Rows.Count) HighlightedIndex = at;
        }
        return row.Target;
    }

    // 行

    /// 现在的和以后的项目（L3）：搜索、进度都看全部。
    private IEnumerable<ProjectSummary> AllProjects => snapshot.Projects.Concat(snapshot.LaterProjects);

    private bool TakesInbox => Subject is MoveSubject.Todos or MoveSubject.QuickEntry;
    private bool TakesNoProject => Subject != MoveSubject.Heading;
    private bool TakesAreas => Subject != MoveSubject.Heading;
    private bool TakesProjects => Subject != MoveSubject.Project;

    private static readonly MoveMenuRow Separator = new(new MoveMenuRowKind.Separator(), "");

    private MoveMenuRow Row(MoveTarget target, string title, int depth = 0, string? context = null)
    {
        var project = target is MoveTarget.Project(var id) ? AllProjects.FirstOrDefault(p => p.Id == id) : null;
        return new(new MoveMenuRowKind.Target(target), title)
        {
            Context = context, Depth = depth, IsCurrent = target == Current,
            Progress = project?.Progress.Fraction, IsSomeday = project?.IsSomeday ?? false,
        };
    }

    private void Rebuild()
    {
        var needle = Query.TrimmedWithNewlines();
        var rows = needle.Length == 0 ? BrowseRows() : SearchRows(needle);
        Rows = rows;
        var current = needle.Length == 0 ? rows.FindIndex(r => r.IsCurrent) : -1;
        if (current < 0) current = rows.FindIndex(r => r.IsSelectable);
        HighlightedIndex = current < 0 ? null : current;
    }

    private string NoProjectTitle => L10n.Text(Subject == MoveSubject.Project ? "move.no_area" : "move.no_project");

    /// 没有输入：收件箱、✕ 无项目，分隔线，不属于领域的项目，每个领域和它缩进的项目（领域之间一条分隔线）。
    private List<MoveMenuRow> BrowseRows()
    {
        List<MoveMenuRow> rows = [];
        void Separate()
        {
            if (rows.Count > 0) rows.Add(Separator);
        }

        if (TakesInbox) rows.Add(Row(new MoveTarget.Inbox(), L10n.Text("view.inbox")));
        if (TakesNoProject) rows.Add(Row(new MoveTarget.NoProject(), NoProjectTitle));
        if (TakesProjects && snapshot.Projects.Where(p => p.AreaId is null).ToList() is { Count: > 0 } loose)
        {
            Separate();
            rows.AddRange(loose.Select(p => Row(new MoveTarget.Project(p.Id), p.Title)));
        }
        foreach (var area in snapshot.Areas)
        {
            List<ProjectSummary> Of(IEnumerable<ProjectSummary> projects) => TakesProjects ? [.. projects.Where(p => p.AreaId == area.Id)] : [];
            List<ProjectSummary> projects = Of(snapshot.Projects), later = Of(snapshot.LaterProjects);
            if (!TakesAreas && projects.Count == 0 && later.Count == 0) continue;
            Separate();
            // 移动分组标题时只能去项目：不列领域行，项目不缩进。
            if (TakesAreas) rows.Add(Row(new MoveTarget.Area(area.Id), area.Title));
            var depth = TakesAreas ? 1 : 0;
            // Things：现在的项目都在；以后的（某天、开始日在以后，L3）折在「显示另外 N 个以后的项目」后面，点了就地展开。
            var expanded = expandedAreas.Contains(area.Id);
            rows.AddRange((expanded ? projects.Concat(later) : projects).Select(p => Row(new MoveTarget.Project(p.Id), p.Title, depth)));
            if (!expanded && later.Count > 0)
                rows.Add(new(new MoveMenuRowKind.ShowMore(area.Id, later.Count), L10n.Format("list.show_later_projects", later.Count)) { Depth = depth });
        }
        return rows;
    }

    /// 有输入：不分大小写的包含匹配，每个词都要出现。分组标题只在搜索时出现，写成「项目 › 分组」，
    /// 词可以一部分落在项目名、一部分落在分组名（「far prep」→ Travel to Faroe Islands › Preparation）。
    /// 没有同名的目标时，最后一行是「新建项目“…”」。
    private List<MoveMenuRow> SearchRows(string needle)
    {
        string[] words = [.. needle.Split((char[]?)null, StringSplitOptions.RemoveEmptyEntries).Select(TextMatch.Fold)];
        var folded = TextMatch.Fold(needle);
        bool Matches(string text) => words.All(word => TextMatch.Matches(text, word));
        bool Same(string title) => TextMatch.Fold(title) == folded;

        List<MoveMenuRow> rows = [];
        if (TakesInbox && Matches(L10n.Text("view.inbox"))) rows.Add(Row(new MoveTarget.Inbox(), L10n.Text("view.inbox")));
        if (TakesNoProject && Matches(NoProjectTitle)) rows.Add(Row(new MoveTarget.NoProject(), NoProjectTitle));
        var exact = false;
        if (TakesAreas)
        {
            foreach (var area in snapshot.Areas.Where(a => Matches(a.Title)))
            {
                rows.Add(Row(new MoveTarget.Area(area.Id), area.Title));
                exact |= Same(area.Title);
            }
        }
        if (TakesProjects)
        {
            // 按侧边栏的顺序：先不属于领域的，再按领域。
            var ordered = AllProjects.Where(p => p.AreaId is null)
                .Concat(snapshot.Areas.SelectMany(a => AllProjects.Where(p => p.AreaId == a.Id)));
            foreach (var project in ordered.Where(p => Matches(p.Title)))
            {
                var area = snapshot.Areas.FirstOrDefault(a => a.Id == project.AreaId);
                rows.Add(Row(new MoveTarget.Project(project.Id), project.Title, context: area?.Title));
                exact |= Same(project.Title);
            }
            foreach (var heading in headings)
            {
                if (AllProjects.FirstOrDefault(p => p.Id == heading.ProjectId) is not { Title: var project }) continue;
                // 至少一个词要落在分组名上，否则项目名匹配的项目下面会把每个分组都列出来。
                if (Matches($"{project} {heading.Title}") && words.Any(word => TextMatch.Matches(heading.Title, word)))
                    rows.Add(Row(new MoveTarget.Heading(heading.Id, heading.ProjectId), heading.Title, context: project));
            }
        }
        if (Subject == MoveSubject.Todos && !exact)
            rows.Add(new(new MoveMenuRowKind.Target(new MoveTarget.NewProject(needle)), L10n.Format("move.new_project", needle)));
        return rows;
    }
}

public static class MoveTargets
{
    extension(MoveTarget)
    {
        /// 一行任务现在在哪里：所属项目的分组、项目、领域，或收件箱；都不是就是「无项目」。
        public static MoveTarget Of(TaskRow row) => row.Container switch
        {
            Container.Project(var project) => row.HeadingId is { } heading ? new MoveTarget.Heading(heading, project) : new MoveTarget.Project(project),
            Container.Area(var area) => new MoveTarget.Area(area),
            Container.None => row.When is When.Inbox ? new MoveTarget.Inbox() : new MoveTarget.NoProject(),
        };
    }
}

/// 右键菜单的一项。`Command` 是 null 的是分隔线、有子菜单的项或「共享」。
public sealed record RowMenuItem(string Title, string? Command)
{
    public ValueList<RowMenuItem> Submenu { get; init; } = [];
    /// 共享：不是命令，由外壳交给系统的共享面板。
    public bool IsShare { get; init; }

    public static RowMenuItem Separator { get; } = new("", null);
    public bool IsSeparator => Command is null && Submenu.Count == 0 && !IsShare;
}

/// 选中的是什么，菜单据此变：标题里的「任务 / 项目 / N 个任务」，垃圾箱里只有「放回原处」。
public sealed record RowMenuSelection
{
    public int Count { get; init; } = 1;
    /// 其中有几个是项目行（项目不能再转换为项目，也不从项目中移除）。
    public int Projects { get; init; }
    /// 其中有几条是笔记（N31）。
    public int Notes { get; init; }
    /// 选中的任务有属于项目（优先）或领域的：才有「从项目 / 领域中移除」。
    public ContainerKind? Container { get; init; }
    /// 有任务不在它所属的项目或领域里显示着：才有「在项目 / 领域中显示」（截图里在项目自己里面，没有这一项）。
    public bool Revealable { get; init; }
    /// 全部已完成或取消（完成 › 里变成「标为未完成」）。
    public bool Closed { get; init; }
    public bool Trashed { get; init; }
}

/// 行的右键菜单（I2；N18 照 Things 补齐）：每一项是一条已有的命令。
/// 右边的快捷键由列表按菜单栏同一张键位表填上。笔记（N31）的菜单里没有截止日期、完成、重复、转换为项目，有「转换为任务」。
public static class RowContextMenu
{
    /// 快捷操作 ›：Things 快捷键文章「Edit dates」里不弹窗、直接改的那些，按文章的顺序。
    public static IReadOnlyList<IReadOnlyList<string>> ShortcutGroups { get; } =
    [
        ["when.today", "when.evening", "when.anytime", "when.someday"],
        ["when.next_day", "when.prev_day", "when.next_week", "when.prev_week"],
        ["deadline.next_day", "deadline.prev_day", "deadline.next_week", "deadline.prev_week", "deadline.clear"],
    ];

    /// 转换为项目（N12 的命令）：命令目录里有了才亮，这里只放在 Things 的位置上。
    public const string ConvertCommand = "todo.convert";
    /// 和 Things 一样在「转换为项目」下面（N31）。
    public const string ConvertToNoteCommand = "todo.convert_to_note";
    public const string ConvertToTodoCommand = "note.convert_to_todo";

    public static IReadOnlyList<RowMenuItem> Items(RowMenuSelection s)
    {
        static RowMenuItem Item(string key, string command) => new(L10n.Text(key), command);
        static RowMenuItem Group(string key, IEnumerable<RowMenuItem> items) => new(L10n.Text(key), null) { Submenu = items.ToValueList() };
        static RowMenuItem Named(string command) => Item($"command.{command}", command);

        var info = Named("todo.get_info");
        var share = new RowMenuItem(L10n.Text("menu.row.share"), null) { IsShare = true };
        if (s.Trashed) return [Named("todo.restore"), RowMenuItem.Separator, info, RowMenuItem.Separator, share];

        RowMenuItem[] complete =
        [
            s.Closed ? Item("menu.row.complete.reopen", "todo.reopen") : Item("menu.row.complete.done", "todo.complete"),
            Item("menu.row.complete.cancel", "todo.cancel"),
        ];
        var onlyNotes = s.Notes == s.Count;
        List<RowMenuItem> shortcuts = [];
        foreach (var group in ShortcutGroups.Where(g => !(onlyNotes && g.Contains("deadline.clear"))))
        {
            if (shortcuts.Count > 0) shortcuts.Add(RowMenuItem.Separator);
            shortcuts.AddRange(group.Select(Named));
        }
        List<RowMenuItem> items =
            [Item("menu.row.when", "when.jump_start"), Item("menu.row.move", "todo.move"), Item("menu.row.tags", "tags.edit")];
        if (!onlyNotes) items.AddRange([Item("menu.row.deadline", "deadline.set"), Group("menu.row.complete", complete)]);
        items.AddRange([Group("menu.row.shortcuts", shortcuts), RowMenuItem.Separator]);
        if (!onlyNotes) items.Add(Item("menu.row.repeat", "repeat.set"));
        items.AddRange([info, new(Title("duplicate", s), "todo.duplicate")]);
        if (onlyNotes)
            items.Add(new(ConvertTitle("menu.row.convert_to_todo", s), ConvertToTodoCommand));
        else if (s is { Projects: 0, Notes: 0 })
            items.AddRange([new(ConvertTitle("menu.row.convert_to_project", s), ConvertCommand), new(ConvertTitle("menu.row.convert_to_note", s), ConvertToNoteCommand)]);
        items.Add(new(Title("delete", s), "todo.delete"));
        if (s is { Projects: 0, Container: { } container })
        {
            var area = container == ContainerKind.Area;
            items.AddRange([RowMenuItem.Separator, Item(area ? "menu.row.remove_from_area" : "command.todo.remove_from_project", "todo.remove_from_project")]);
            if (s.Revealable) items.Add(Item(area ? "menu.row.show_in_area" : "menu.row.show_in_project", "nav.reveal"));
        }
        return [.. items, RowMenuItem.Separator, share];
    }

    /// 「复制任务」「删除项目」「删除 2 个任务」「删除 3 项」：Things 的标题跟着选中项。
    private static string Title(string verb, RowMenuSelection s)
    {
        if (s.Count == 1) return L10n.Text($"menu.row.{verb}{(s.Projects == 1 ? "_project" : s.Notes == 1 ? "_note" : "")}");
        var noun = s.Projects == s.Count ? "projects" : s.Notes == s.Count ? "notes" : s.Projects + s.Notes == 0 ? "todos" : "items";
        return L10n.Format($"menu.row.{verb}_{noun}", s.Count);
    }

    /// 「转换为笔记」「将 2 个任务转换为笔记」：几个一起时 `key` 加 `s`（N33 的写法）。
    private static string ConvertTitle(string key, RowMenuSelection s) => s.Count == 1 ? L10n.Text(key) : L10n.Format($"{key}s", s.Count);
}
