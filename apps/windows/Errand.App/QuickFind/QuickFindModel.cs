// 快速查找的状态（ui-design.md §5.13）：查询、分组、选择和请求序号都在这里，控制器只负责发起异步搜索、把结果交回来。
// 移植自 apps/macos/Sources/ErrandQuickFind/QuickFindModel.swift。
//
// 数据来源：
// - 列表（系统视图）与快速跳转：平台层静态表，中英文名都参与匹配。
// - 领域、项目、分组标题、标签、任务：核心的搜索，由外面注入，按 `Kind` 分组。
using Errand.App.Commands;
using Errand.App.Lists;
using Errand.App.Store;

namespace Errand.App.QuickFind;

public enum QuickJump
{
    Tomorrow, Deadlines, Repeating, AllProjects, LoggedProjects, Notes,
    /// Jira／Teams／日历（N65）：外部源不在侧边栏放图标，搜索里各有单独一页。
    /// **只在启用时显示**（N73：集成关掉就不再展示它的页面），见 `SetHiddenJumps`。设置仍是最后一项。
    Jira, Teams, Calendar,
    Settings,
}

public static class QuickJumps
{
    extension(QuickJump jump)
    {
        public string ResourceKey => jump switch
        {
            QuickJump.Tomorrow => "jump.tomorrow",
            QuickJump.Deadlines => "jump.deadlines",
            QuickJump.Repeating => "jump.repeating",
            QuickJump.AllProjects => "jump.all_projects",
            QuickJump.LoggedProjects => "jump.logged_projects",
            QuickJump.Notes => "jump.notes",
            QuickJump.Jira => "jump.jira",
            QuickJump.Teams => "jump.teams",
            QuickJump.Calendar => "jump.calendar",
            QuickJump.Settings => "jump.settings",
        };

        /// 名字以外也能找到它的说法（N17）。和名字一样折叠后按包含匹配；
        /// 中英文名已经由各语言的资源参与匹配，这里只放两种名字都不含的。
        public IReadOnlyList<string> Aliases => jump switch
        {
            QuickJump.Deadlines => ["ddl"],
            QuickJump.Jira => ["工单", "issue"],
            QuickJump.Teams => ["会议", "meeting"],
            QuickJump.Calendar => ["事件", "event"],
            QuickJump.Tomorrow or QuickJump.Repeating or QuickJump.AllProjects or QuickJump.LoggedProjects or QuickJump.Notes
                or QuickJump.Settings => [],
        };
    }
}

public closed record QuickFindDestination
{
    public sealed record List(ListKind Kind) : QuickFindDestination;
    public sealed record Jump(QuickJump Target) : QuickFindDestination;
    /// 某一天的页（N34），`YYYY-MM-DD`。
    public sealed record Day(string Date) : QuickFindDestination;
    public sealed record Area(string Id) : QuickFindDestination;
    public sealed record Project(string Id) : QuickFindDestination;
    public sealed record Heading(string Id, string ProjectId) : QuickFindDestination;
    public sealed record Tag(string Id) : QuickFindDestination;
    public sealed record Todo(string Id) : QuickFindDestination;
    /// 扩大到备注、清单和日志，不含垃圾箱（核心的 Full 范围）。
    public sealed record ContinueSearch(string Query) : QuickFindDestination;
}

/// 输入的字是一个日期（N34）：今天、明天是它们自己的列表，再往后是那一天的页（`Title` 是它的标题）。
public closed record TypedDay
{
    public sealed record Today : TypedDay;
    public sealed record Tomorrow : TypedDay;
    public sealed record Page(string Date, string Title) : TypedDay;
}

public enum TaskHitKind { Area, Project, Heading, Tag, Todo, Note }

/// 核心搜索结果的平台层形状。
/// <param name="ProjectId">分组标题所在的项目（跳转用）。</param>
/// <param name="Container">所在的项目或领域的名字：任务、分组标题下面灰色的一行（N38，Things 一样）。</param>
public sealed record TaskHit(
    string Id, TaskHitKind Kind, string Title, bool IsOpen, bool InTitle, string? ProjectId = null, string? Container = null);

public enum QuickFindSectionKind { Lists, QuickJump, Headings, Tags, Todos, ContinueSearch }

/// <param name="Shortcut">键位提示（列表的 Ctrl+1…Ctrl+7），来自与菜单相同的键位表。</param>
/// <param name="Detail">标题下面灰色的一行：所在的项目或领域。</param>
/// <param name="IsNote">任务那一组里的笔记：图标不是复选框。</param>
public sealed record QuickFindItem(
    QuickFindDestination Destination, string Title, string? Shortcut = null, string? Detail = null, bool IsNote = false);

public sealed record QuickFindSection(QuickFindSectionKind Kind, ValueList<QuickFindItem> Items);

/// 一次对核心的搜索。`Sequence` 单调递增，只接受最新一次的结果。
public sealed record QuickFindRequest(ulong Sequence, string Query);

public sealed class QuickFindModel
{
    public const int MaxTodos = 8;

    private static readonly (ListKind Kind, string CommandId)[] SystemLists =
    [
        (ListKind.Inbox, "nav.inbox"), (ListKind.Today, "nav.today"), (ListKind.Upcoming, "nav.upcoming"), (ListKind.Anytime, "nav.anytime"),
        (ListKind.Someday, "nav.someday"), (ListKind.Logbook, "nav.logbook"), (ListKind.Trash, "nav.trash"),
    ];

    private readonly WindowsKeymap keymap;
    /// 名称匹配同时用这几种语言，所以中文界面输入 "Tomo" 也能找到明天（§5.13）。
    private readonly Localizer[] matchLocalizers;
    private ulong sequence;
    private IReadOnlyList<TaskHit> hits = [];
    private TypedDay? day;
    private HashSet<QuickJump> hiddenJumps = [];
    /// 用户用 ↑↓ 选过的项：结果刷新后仍选中它；查询文字变了就清掉，回到第一项。
    private QuickFindDestination? picked;

    public QuickFindModel(Localizer localizer, WindowsKeymap? keymap = null)
    {
        Localizer = localizer;
        this.keymap = keymap ?? WindowsKeymap.Standard;
        matchLocalizers = [localizer, new Localizer(["en"]), new Localizer(["zh-Hans"])];
        Rebuild();
    }

    public Localizer Localizer { get; }
    public string Query { get; private set; } = "";
    public IReadOnlyList<QuickFindSection> Sections { get; private set; } = [];
    public int SelectedIndex { get; private set; }
    /// 已发出、还没收到结果的最新请求。
    public QuickFindRequest? PendingSearch { get; private set; }

    public IReadOnlyList<QuickFindItem> Items => [.. Sections.SelectMany(s => s.Items)];
    public QuickFindItem? Selected => Items.ElementAtOrDefault(SelectedIndex);

    /// 现在不该出现的快速跳转（N73：关掉的集成）。启用态由控制器问外面，这里不认识任何服务。
    public void SetHiddenJumps(IEnumerable<QuickJump> hidden)
    {
        var next = hidden.ToHashSet();
        if (next.SetEquals(hiddenJumps)) return;
        hiddenJumps = next;
        Rebuild();
    }

    /// 查找框文字变化。组字期间不刷新结果、不发请求（§5.11）；返回需要发给核心的搜索。
    /// `day`：这些字是一个日期时，它的页。
    public QuickFindRequest? SetQuery(string text, bool composing, TypedDay? day = null)
    {
        if (composing) return null;
        if (text != Query) picked = null;
        Query = text;
        this.day = day;
        hits = [];
        sequence++;
        PendingSearch = string.IsNullOrWhiteSpace(text) ? null : new QuickFindRequest(sequence, text);
        Rebuild();
        return PendingSearch;
    }

    /// 核心返回结果。不是最新请求的结果直接丢弃：旧查询晚到不能覆盖新查询（UX21）。
    public void Receive(IReadOnlyList<TaskHit> hits, QuickFindRequest request)
    {
        if (request != PendingSearch) return;
        PendingSearch = null;
        this.hits = hits;
        Rebuild();
    }

    /// 搜索失败：保留本地分组和「继续搜索」。
    public void SearchFailed(QuickFindRequest request) => Receive([], request);

    public void MoveSelection(int delta)
    {
        var items = Items;
        if (items.Count == 0) return;
        SelectedIndex = Math.Clamp(SelectedIndex + delta, 0, items.Count - 1);
        picked = items[SelectedIndex].Destination;
    }

    /// Enter：组字期间用于选字，不跳转。
    public QuickFindDestination? Confirm(bool composing = false) => composing ? null : Selected?.Destination;

    private void Rebuild()
    {
        var needle = TextMatch.Fold(Query.Trim());
        QuickFindItem[] lists = [.. SystemLists.Select(list => new QuickFindItem(
            new QuickFindDestination.List(list.Kind), Localizer[$"command.{list.CommandId}"], keymap.Binding(list.CommandId)?.Chords[0].Display))];
        var jumps = Enum.GetValues<QuickJump>().Where(jump => !hiddenJumps.Contains(jump));

        List<QuickFindSection> sections = [];
        void Add(QuickFindSectionKind kind, IEnumerable<QuickFindItem> items)
        {
            if (items.ToValueList() is { Count: > 0 } list) sections.Add(new QuickFindSection(kind, list));
        }

        if (needle.Length == 0)
        {
            Add(QuickFindSectionKind.Lists, lists);
            Add(QuickFindSectionKind.QuickJump, jumps.Select(JumpItem));
        }
        else
        {
            bool NameMatches(string key) => matchLocalizers.Any(localizer => TextMatch.Matches(localizer[key], needle));
            var named = lists.Where((_, index) => NameMatches($"command.{SystemLists[index].CommandId}"))
                .Concat(jumps.Where(jump => NameMatches(jump.ResourceKey) || jump.Aliases.Any(alias => TextMatch.Matches(alias, needle))).Select(JumpItem));
            // 日期排在最前面，回车就去；今天、明天是那两个列表自己的行，名字也匹配时不重复。
            if (DayItem(lists) is { } dated) named = named.Where(item => item != dated).Prepend(dated);
            Add(QuickFindSectionKind.Lists,
            [
                .. named,
                .. Hits(TaskHitKind.Area).Select(h => new QuickFindItem(new QuickFindDestination.Area(h.Id), h.Title)),
                .. Hits(TaskHitKind.Project).Select(h => new QuickFindItem(new QuickFindDestination.Project(h.Id), h.Title)),
            ]);
            Add(QuickFindSectionKind.Headings, Hits(TaskHitKind.Heading).Select(h =>
                new QuickFindItem(new QuickFindDestination.Heading(h.Id, h.ProjectId ?? ""), h.Title, Detail: h.Container)));
            Add(QuickFindSectionKind.Tags, Hits(TaskHitKind.Tag).Select(h => new QuickFindItem(new QuickFindDestination.Tag(h.Id), h.Title)));
            Add(QuickFindSectionKind.Todos, hits.Where(h => h.Kind is TaskHitKind.Todo or TaskHitKind.Note).Take(MaxTodos).Select(h =>
                new QuickFindItem(new QuickFindDestination.Todo(h.Id), h.Title, Detail: h.Container, IsNote: h.Kind == TaskHitKind.Note)));
            Add(QuickFindSectionKind.ContinueSearch,
                [new QuickFindItem(new QuickFindDestination.ContinueSearch(Query), Localizer["quickfind.continue"])]);
        }
        Sections = sections;
        SelectedIndex = picked is null ? 0 : Math.Max(0, Items.ToList().FindIndex(item => item.Destination == picked));
    }

    private IEnumerable<TaskHit> Hits(TaskHitKind kind) => hits.Where(h => h.Kind == kind);

    private QuickFindItem JumpItem(QuickJump jump) => new(new QuickFindDestination.Jump(jump), Localizer[jump.ResourceKey]);

    private QuickFindItem? DayItem(QuickFindItem[] lists) => day switch
    {
        null => null,
        TypedDay.Today => lists[1],
        TypedDay.Tomorrow => JumpItem(QuickJump.Tomorrow),
        TypedDay.Page(var date, var title) => new QuickFindItem(
            new QuickFindDestination.Day(date), L10n.Fill(Localizer["quickfind.go_to_day"], title)),
    };
}
