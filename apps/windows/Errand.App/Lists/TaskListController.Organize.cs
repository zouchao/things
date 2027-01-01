// C3 的列表能力（T15、T16、T07、T26d、ui-design §5.16、§5.18、§5.19）：
// - 列表页：顶部标签筛选、隐藏以后的项的数量与开关、已归档的分组一栏；数据来自核心的 list_page；
// - 分组标题：整组拖动（只改分组顺序）、键盘上移下移、··· 菜单（重命名、归档、转为项目）、归档按钮；
// - 卡片里的清单：显示、勾选、新增、粘贴列表变成清单（一次撤销）。
// 规则都在核心里，这里只决定显示什么、把操作翻译成数据源命令。
// 移植自 apps/macos/Sources/ErrandList/TaskListOrganize.swift。
using Errand.App.Platform;
using Errand.App.Store;

namespace Errand.App.Lists;

public sealed partial class TaskListController
{
    private IListOrganizing? Organizer => store as IListOrganizing;

    /// 筛选中的标签（N44 可以有几个，交集）；空的是「全部」。
    private ValueList<string> tagFilters = [];
    /// 链接、快速查找定位到以后的项时，只在打开的这个列表里展开（N30）；全局的「隐藏以后的项」不动，换列表就收起。
    private bool showsLaterHere;
    private IReadOnlyList<HeadingInfo> headingInfo = [];
    private IReadOnlyList<ChecklistItem> checklistItems = [];
    /// `checklistItems` 是哪一行的清单；与 `ExpandedId` 不同就必须重读。
    private string? checklistOwner;

    /// 当前列表的头部状态（C3）。
    public ListHeader Header { get; private set; } = ListHeader.Empty;
    /// 库里的全部标签（按标签窗口的顺序），卡片里的标签输入框从这里挑（H3）。每次重查时更新。
    public IReadOnlyList<TagInfo> AllTags { get; private set; } = [];
    /// 头部变化（标签筛选条、以后的项、已归档的分组）：窗口据此重画头部。
    public Action<ListHeader>? OnHeaderChange { get; set; }
    /// 分组 ··· 菜单的「移动」（I2）：窗口打开只列项目的移动菜单，挂在这个分组的 ··· 按钮下面。
    public Action<string>? OnMoveHeading { get; set; }
    /// 归档还有未关闭任务的分组：给出数量，返回 null 取消（与关闭项目同一套询问）。
    public Func<int, RemainingChoice?>? OnConfirmRemaining { get; set; }

    /// 读当前列表这一页：有组织能力时走 list_page（筛选、隐藏以后的项、头部），否则照旧 `Query`。
    internal (ViewResult Result, IReadOnlyDictionary<string, string> TagTitles) LoadPage(ViewID view)
    {
        Dictionary<string, string> none = [];
        // 外部数据页（N51 的 Jira、N65 的 Teams／日历）：核心不服务这些视图键，查它只会报错。
        // 在碰核心之前短路，行由 TaskListModel 从外部数据给，标题走 RowFormat.ListTitle 的回退。
        if (view.IsExternalPage)
        {
            headingInfo = [];
            SetHeader(ListHeader.Empty);
            return (new ViewResult(view, "", []), none);
        }
        if (Organizer is not { } organizer)
        {
            Header = ListHeader.Empty;
            return (store.Query(view), none);
        }
        var hide = HidesLater(view);
        var all = Attempt(organizer.Tags) ?? [];
        // 删掉的标签退出筛选（N44）：留着它交集就永远命中不了，条上也没有它可点。
        tagFilters = tagFilters.Where(id => all.Any(t => t.Id == id)).ToValueList();
        var page = organizer.Page(view, new ListFilter { Tags = tagFilters, HideLater = hide });
        headingInfo = view is ViewID.Project(var project) ? Attempt(() => organizer.Headings(project)) ?? [] : [];
        AllTags = all;
        SetHeader(new ListHeader
        {
            // 筛选中的标签即使在过滤后的页里不再出现，也留在筛选条上，好让用户退出。
            Tags = [.. all.Where(t => page.Tags.Contains(t.Id)),
                .. tagFilters.Where(id => !page.Tags.Contains(id)).Select(id => all.First(t => t.Id == id))],
            SelectedTags = tagFilters,
            IsHidingLater = hide,
            LaterCount = view.HasLaterItems ? page.HiddenLater : 0,
            ArchivedHeadings = headingInfo.Where(h => h.IsArchived)
                .Select(h => new ArchivedHeading(h.Id, L10n.Format("heading.archived_count", h.Title, h.Total))).ToValueList(),
        });
        return (page.Result, all.ToDictionary(t => t.Id, t => t.Title));
    }

    private void SetHeader(ListHeader header)
    {
        Header = header;
        OnHeaderChange?.Invoke(header);
    }

    private bool HidesLater(ViewID view) => view.HasLaterItems && !showsLaterHere && (Attempt(() => Organizer?.HideLater()) ?? false);

    /// 共享一个列表时里面有哪些项（N37），按显示的顺序：打开着的列表照它的标签筛选；「隐藏以后的项」藏起来的不在里面，
    /// 别的收起的组在。项目是它自己（拷贝出来带着分组和任务）。
    public IReadOnlyList<string> Items(ViewID view)
    {
        if (view is ViewID.Project(var project)) return [project];
        var isOpen = view == CurrentView;
        var filter = new ListFilter
        {
            Tags = isOpen ? tagFilters : [],
            HideLater = isOpen ? HidesLater(view) : view.HasLaterItems && (Attempt(() => Organizer?.HideLater()) ?? false),
        };
        return [.. Organizer?.Page(view, filter).Result.Rows.Select(r => r.Id) ?? []];
    }

    /// 列表里的「显示 / 隐藏…」一行（L3）：以后的项改全局偏好（和 `view.toggle_later` 同一个），别的只记在这次会话里。
    public void Toggle(TaskListRow row)
    {
        switch (row.Toggle)
        {
            case ListToggle.Later:
                ToggleLater();
                break;
            case ListToggle.Logged or ListToggle.ActiveProjects:
                var key = row.Toggle.Value.Key;
                if (!expandedGroups.Remove(key)) expandedGroups.Add(key);
                Refresh();
                break;
        }
    }

    /// 看得见以后的项就隐藏，看不见就显示。链接只在这个列表里展开的（N30），收起时设置本来就是隐藏。
    public void ToggleLater()
    {
        if (Organizer is not { } organizer) return;
        Run(() =>
        {
            var hidden = organizer.HideLater() && !showsLaterHere;
            showsLaterHere = false;
            organizer.SetHideLater(!hidden);
        });
        Refresh();
    }

    /// 只在这个列表里展开以后的项（N30）。
    public void ShowLaterHere()
    {
        showsLaterHere = true;
        Refresh();
    }

    /// 顶部标签筛选（N44）：几个标签是交集，空的退出筛选（Esc）。
    public void SetTagFilters(params IEnumerable<string> tags)
    {
        var next = tags.Distinct().ToValueList();
        if (next == tagFilters) return;
        tagFilters = next;
        pages = 1;
        Refresh();
    }

    /// 筛选条上的一次点按（N44，Things：普通点按只按这一个，Ctrl+点按加选 / 取消这一个）。
    public void PickTagFilter(TagFilterPick pick) => SetTagFilters(pick switch
    {
        TagFilterPick.All => [],
        TagFilterPick.Tag(var id, Additive: false) => [id],
        TagFilterPick.Tag(var id, _) => tagFilters.Contains(id) ? tagFilters.Where(t => t != id) : [.. tagFilters, id],
    });

    // 分组标题

    private IReadOnlyList<(string Id, int Row)> HeadingRows() =>
        [.. model.Rows.Index().Where(r => r.Item.HeadingId is not null).Select(r => (r.Item.HeadingId!, r.Index))];

    /// 整组拖动：放在 `row` 处（放下位置下面那一行的下标）。目标落在哪个分组里，就放到那个分组之后；
    /// 落在第一个分组之前则放到最前。组内任务的顺序不变（design.md §4.9、UI20）。
    public bool DropHeading(string id, int row)
    {
        HighlightDropSection(null);
        if (Organizer is not { } organizer) return false;
        var headings = HeadingRows();
        if (!headings.Any(h => h.Id == id)) return false;
        IReadOnlyList<string> rest = [.. headings.Where(h => h.Id != id).Select(h => h.Id)];
        // 放置位置之前有几个别的分组标题，就放在第几个后面。
        var at = headings.Count(h => h.Id != id && h.Row < row);
        if (at != headings.Index().First(h => h.Item.Id == id).Index) MoveHeading(organizer, id, rest, at);
        return true;
    }

    /// 键盘等价：分组标题上移 / 下移一组（ui-design §9 第 3 条）。
    public void NudgeHeading(string id, int direction)
    {
        if (Organizer is not { } organizer) return;
        List<string> order = [.. HeadingRows().Select(h => h.Id)];
        var from = order.IndexOf(id);
        var at = from + direction;
        if (from < 0 || at < 0 || at >= order.Count) return;
        order.Remove(id);
        MoveHeading(organizer, id, order, at);
    }

    /// 放到其余分组（`rest`）的第 `at` 个位置。
    private void MoveHeading(IListOrganizing organizer, string id, IReadOnlyList<string> rest, int at) =>
        Run(() => organizer.MoveHeading(id, after: rest.ElementAtOrDefault(at - 1), before: rest.ElementAtOrDefault(at)));

    /// ··· 菜单：在这个分组最前面新建任务（G2，Things 一样）、重命名、移动到别的项目（I2）、归档分组及其任务、
    /// 转换为项目（ui-design §5.16）。还没入库的新分组没有菜单。
    public IReadOnlyList<HeadingAction> HeadingActions(string id) => Organizer is null || id == TaskListModel.PendingHeadingId
        ? []
        : [.. new[] { "todo.create", "heading.rename", "heading.move", "heading.archive", "heading.convert" }
            .Select(action => new HeadingAction(action, L10n.Text($"command.{action}")))];

    /// 组内任务全部完成或取消后，标题右侧常驻「归档」按钮。
    public bool HeadingShowsArchiveButton(string id) => headingInfo.FirstOrDefault(h => h.Id == id) is { Open: 0, Total: > 0 };

    /// 执行 ··· 菜单的一项。重命名在那一行里原地改（N4）；归档还有未关闭任务时要问剩余项怎么处理，
    /// 由应用层的回调提供（返回 null 即取消）。
    public void PerformHeadingAction(string action, string id)
    {
        if (Organizer is not { } organizer) return;
        switch (action)
        {
            case "todo.create":
                SelectHeading(id);
                CreateTask();
                break;
            case "heading.rename":
                BeginRenamingHeading(id);
                break;
            case "heading.archive":
                RemainingChoice? remaining = null;
                if (headingInfo.FirstOrDefault(h => h.Id == id) is { Open: > 0 and var open })
                {
                    remaining = OnConfirmRemaining?.Invoke(open);
                    if (remaining is null) return;
                }
                Run(() => organizer.ArchiveHeading(id, remaining));
                break;
            case "heading.convert":
                Run(() => organizer.ConvertHeading(id));
                break;
            case "heading.move":
                OnMoveHeading?.Invoke(id);
                break;
        }
    }

    /// 快速查找跳到分组标题：滚到它所在的位置。
    public void ScrollToHeading(string id)
    {
        if (RowIndex(r => r.HeadingId == id) is { } row) View?.ScrollToRow(row);
    }

    public void RestoreArchivedHeading(string id)
    {
        if (Organizer is { } organizer) Run(() => organizer.RestoreHeading(id));
    }

    // 清单

    /// 展开的卡片里的清单项。总是属于当前展开的那一行（审查发现过：收起后新建，新卡片沿用了上一张卡片的清单）。
    public IReadOnlyList<ChecklistItem> CardChecklist
    {
        get
        {
            SyncCardChecklist();
            return checklistItems;
        }
    }

    /// 展开的卡片里正在新建的清单项；null 是没有在新建。重载后卡片按它还原，换卡片时清掉。
    public PendingChecklistItem? ChecklistPending
    {
        get;
        set
        {
            field = value;
            UpdateCardRows();
        }
    }

    /// 展开的行变了（展开、收起、新建、选中别的行、重查后收起）就重读清单；没变不读库。
    private void SyncCardChecklist()
    {
        if (model.ExpandedId != checklistOwner) ReloadCardChecklist();
    }

    /// 无条件重读当前展开行的清单（数据变了时，`Refresh` 调用）。
    private void ReloadCardChecklist()
    {
        var expanded = model.ExpandedId;
        var switched = expanded != checklistOwner;
        checklistOwner = expanded;
        // 新建（还没入库）的卡片没有清单。
        checklistItems = Organizer is { } organizer && expanded is not null && !TaskListModel.IsPendingId(expanded)
            ? Attempt(() => organizer.Checklist(expanded)) ?? [] : [];
        // 备注框的高度也跟着展开的那一行（和它的草稿）走
        MeasureNotes();
        // 换了一张卡（或收起）：正在新建的清单项不带过去。
        if (switched) ChecklistPending = null;
        else UpdateCardRows();
    }

    /// 打开的卡片能不能有清单：笔记（N31）没有。
    public bool CardHasChecklist =>
        Organizer is not null && model.Rows.FirstOrDefault(r => r.Id == model.ExpandedId) is { IsNote: false };

    public void ToggleChecklistItem(string id) => Run(() => Organizer?.ToggleChecklist(id));
    public void DeleteChecklistItem(string id) => Run(() => Organizer?.DeleteChecklist(id));
    public void MoveChecklistItem(string id, string? after, string? before) => Run(() => Organizer?.MoveChecklist(id, after, before));

    /// 改名；改成空的就是删掉它。
    public void RenameChecklistItem(string id, string title)
    {
        if (title.Trimmed().Length == 0) DeleteChecklistItem(id);
        else Run(() => Organizer?.RenameChecklist(id, title));
    }

    /// 新建清单项；`after` 为 null 放到最后。返回第一项的 ID。
    public string? AddChecklist(IReadOnlyList<string> titles, string? after = null)
    {
        if (Organizer is not { } organizer || model.ExpandedId is not { } id || TaskListModel.IsPendingId(id)) return null;
        CommitDraft();
        string? created = null;
        Run(() => created = organizer.AddChecklist(id, titles, after));
        return created;
    }

    /// 粘贴（ui-design §5.19）：清单里多行每行一项；备注里只有带列表符号的多行才转成清单项；笔记没有清单，照常粘贴。
    /// 返回 false 表示照常粘贴文本。一次粘贴一个撤销组。
    public bool Paste(string text, PasteTarget target)
    {
        if (!CardHasChecklist || Organizer?.ChecklistLines(text, target) is not { } lines) return false;
        AddChecklist(lines);
        return true;
    }
}
