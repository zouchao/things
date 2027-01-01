// 列表的控制器：把用户操作翻译成模型调用和数据源命令，收到变更通知后重查当前列表。
// 规则都在 TaskListModel 里；要控件做的事经 ITaskListView。不含界面，整个能接真实核心测。
// 移植自 apps/macos/Sources/ErrandList/TaskListView.swift 的 TaskListController；组织能力在 .Organize.cs，
// 分组标题的原地起名在 .HeadingEditing.cs，拖放和行菜单在 .Rows.cs。
using Errand.App.Store;

namespace Errand.App.Lists;

public sealed partial class TaskListController
{
    /// 日志一页显示多少项（N39）。没有来源写过 Things 一次显示几项；100 项大约是五六屏。
    public const int ItemsPerPage = 100;

    private readonly ITaskStore store;
    private ulong? token;
    private TaskListModel model = new([]);
    private Dictionary<string, TaskRow> tasks = [];
    /// 随时里点过「显示另外 N 项」的分组（`TaskSection.Id`），本次会话有效。
    private readonly HashSet<string> expandedGroups = [];
    /// 日志显示到第几页；换列表、换标签筛选时回到第一页。
    private int pages = 1;
    /// 日志里所有的项（加了标签筛选），按显示的顺序，包括还没显示的；别的列表是空的。
    private IReadOnlyList<string> pagedIds = [];
    private IDisposable? draftTimer;
    /// 组字期间到达、推迟了的重载（数据变更通知）：组字结束后补上。
    private bool reloadDeferred;
    /// 项目分组标题的进度（K3）：每次重查时从侧边栏和这一页里的项目行取，标题的饼图用。
    private Dictionary<string, ProjectProgress> headerProgress = [];
    /// 「1 项已移出收件箱 [好]」（I2）：文字和它在行里的位置（移走的第一行原来的下标）。重载后照样放回去；
    /// 点「好」、过几秒、下一个操作、换列表时去掉。
    private (string Title, int Index)? movedOut;
    private IDisposable? movedOutTimer;
    private IDisposable? leavingTimer;

    public TaskListController(ITaskStore store, ViewID view)
    {
        this.store = store;
        token = store.Subscribe(StoreDidChange);
        Show(view);
    }

    public TaskListModel Model => model;
    public LocalDay Today => store.Today;
    public ViewID? CurrentView { get; private set; }

    /// 画列表的控件。接上时它自己先画一遍。
    public ITaskListView? View { get; set; }

    /// 过一会儿做一件事，返回的东西 `Dispose` 就取消；测试换成自己拨的钟。
    public Func<TimeSpan, Action, IDisposable> Schedule { get; set; } = (delay, action) => new DelayedCall(delay, action);
    /// 停输多久后自动保存卡片里的修改（T03）。
    public TimeSpan DraftSaveDelay { get; set; } = TimeSpan.FromMilliseconds(300);
    /// 「已移出」自己消失前停留多久（Things 的视频里大约 4 秒）。
    public TimeSpan MovedOutDuration { get; set; } = TimeSpan.FromSeconds(4);
    /// 立即移入日志时，勾上的行停留多久再淡出收起（L4，Things 大约 1 秒）。
    public TimeSpan LogDelay { get; set; } = TimeSpan.FromSeconds(1);
    /// 系统设置里关了动画：到时间直接移走，不淡出、不收起。
    public Func<bool> ReduceMotion { get; set; } = () => false;

    public Action<StoreError>? OnError { get; set; }
    /// 移动命令或卡片上的移动按钮：由外层打开移动弹窗。
    public Action<IReadOnlyList<string>>? OnRequestMove { get; set; }
    /// 选中变化：窗口据此刷新工具栏按钮的可用状态。
    public Action? OnSelectionChange { get; set; }
    /// 卡片的图标、行菜单请求一条命令（when.jump_start、tags.edit、deadline.set）：窗口交给命令处理器。
    public Action<string>? OnRequestCommand { get; set; }
    /// 「所有项目」里回车、双击一个项目（K3），分组的今天里点了领域、项目标题（K4）：窗口打开这个列表。
    public Action<ViewID>? OnOpenList { get; set; }
    /// 同上但在新窗口（M2，Things）：Ctrl+点分组标题、Ctrl+双击项目行。
    public Action<ViewID>? OnOpenInNewWindow { get; set; }
    /// 打开着的项目、领域、标签或分组不在了（撤销新建、重做删除、在别处删掉；N12：撤销「转换为项目」，它变回任务）：
    /// 窗口换到别的列表（N33）。没有设置时照常报「找不到」。
    public Action<ViewID>? OnListGone { get; set; }
    /// 开着的是某一天的页，而那一天到了（N34，过了零点）：窗口换到今天。
    public Action? OnDayCame { get; set; }
    /// 副本卡片里点「打开模板」：窗口跳到模板所在的列表并选中它（C1）。
    public Action<string>? OnOpenTemplate { get; set; }
    /// 模板规则菜单的「显示上一份」：在所属列表里选中这份副本（I4）。
    public Action<string>? OnRevealCopy { get; set; }
    /// 改计划日期（N27）：应用层查是不是要先问「仅此一次 / 更新规则」，再发命令。没有设置时直接改。
    /// 返回是否已经改好；取消、出错是 false。
    public Func<IReadOnlyList<string>, RedateTarget, bool>? OnRedate { get; set; }
    /// 同上，拖放时用：要问的等放下结束再问，先返回 false。
    public Func<IReadOnlyList<string>, RedateTarget, bool>? OnRedateDropped { get; set; }
    /// 完成或取消选中项（requirements §2.3 末尾）：应用层查剩余子项、必要时询问，再发关闭命令。没有设置时直接改状态。
    public Action<IReadOnlyList<string>, ItemStatus>? OnConfirmClose { get; set; }

    /// 最近一次给读屏的播报。
    public string? LastAnnouncement { get; private set; }
    /// 「已移出」那一条的文字；没有时为 null。
    public string? MovedOutTitle => model.Notice?.Title;
    /// 选中的任务，按列表顺序（批量命令用）。
    public IReadOnlyList<string> Selection => model.OrderedSelection;
    /// 选中的行，数据是列表最近一次查到的。
    public IReadOnlyList<TaskRow> SelectedRows => [.. Selection.Select(Task).OfType<TaskRow>()];

    /// 列表最近一次查到的这一项；不在列表里是 null。
    public TaskRow? Task(string id) => tasks.GetValueOrDefault(id);

    /// 窗口关闭时取消订阅（design.md §2.1）。
    public void Detach()
    {
        CommitDraft();
        if (token is { } subscribed) store.Unsubscribe(subscribed);
        token = null;
        DetachSources();
    }

    /// 切换到另一个列表。切换前先提交卡片里的修改，提交到原任务（UX02）。
    public void Show(ViewID view)
    {
        CommitDraft();
        DismissMovedOut(reload: false);
        leavingTimer?.Dispose();
        model.FinishLeaving();
        Apply(model.Collapse());
        Apply(model.Select(new HashSet<string>()));
        SyncCardChecklist();
        if (CurrentView != view)
        {
            tagFilters = [];
            showsLaterHere = false;
            pages = 1;
            ExternalFilter = "";
        }
        CurrentView = view;
        OpenSources(view);
        Refresh(opening: true);
        View?.ScrollToRow(0);
    }

    /// `opening`：刚换到这个列表。打开一个不存在的列表要报错；开着的时候没了就离开它。
    private void Refresh(bool opening = false)
    {
        if (CurrentView is not { } view) return;
        reloadDeferred = false;
        if (!opening && view is ViewID.Day(var day) && day <= store.Today && OnDayCame is { } dayCame)
        {
            dayCame();
            return;
        }
        try
        {
            var (result, tagTitles) = LoadPage(view);
            var fresh = result.Rows.DistinctBy(r => r.Id).ToDictionary(r => r.Id);
            // 等着离开的行（L4）：重查结果里已经没有，留着它关闭后的样子（复选框、菜单照常读到它）。
            foreach (var row in model.Leaving)
            {
                if (!fresh.ContainsKey(row.Id) && Task(row.Id) is { } closed) fresh[row.Id] = closed with { Status = row.Status };
            }
            tasks = fresh;
            headerProgress = Progress(result);
            var isLogbook = view is ViewID.Logbook;
            pagedIds = isLogbook ? [.. result.Rows.Select(r => r.Id)] : [];
            // 选中的、打开着的行被新归档的项挤到下一页时，跟着多显示一页。
            pages = Math.Max(pages, PagesFor(model.SelectedIds));
            Apply(model.Replace(new TaskListModel(result, store.Today, tagTitles, expandedGroups,
                new LaterItems(Header.IsHidingLater, Header.LaterCount), isLogbook ? pages * ItemsPerPage : null, isLogbook && HasUnlogged,
                CalendarPresentation(view), JiraPresentation(view), TeamsPresentation(view), ExternalFilter)));
            if (movedOut is var (title, index)) model.InsertNotice(title, index);
            ReloadCardChecklist();
            View?.Reload();
        }
        catch (StoreError error)
        {
            if (!opening && error.Code == "not_found" && OnListGone is { } gone) gone(view);
            else OnError?.Invoke(error);
        }
    }

    /// 重查当前页：库里没有变更通知、但显示要还原时由应用层调用（改日期取消了）。
    public void ReloadPage() => Refresh();

    private void StoreDidChange(StoreChange change)
    {
        if (CurrentView is not { } view) return;
        // 标签视图、筛选后的列表：没有自己的变更视图键，任何提交都重查（标签可能刚打上）。
        // 「有截止日期」（N17）、某一天的页、「笔记」和「已归档项目」（N34）也是：改动的可能是一个还不在这页上的项；
        // 跨年时「已归档项目」的月份标题要补上年份。
        var affected = tagFilters.Count > 0
            || view is ViewID.Tag or ViewID.Deadlines or ViewID.Day or ViewID.Notes or ViewID.LoggedProjects
            || change.Views.Contains(view) || change.Ids.Any(tasks.ContainsKey)
            // 别的列表里完成、重开了一项：日志里的行没变，上面的按钮可能该出现或消失（N39）。
            || (view is ViewID.Logbook && HasUnlogged != model.Rows.Any(r => r.Kind == TaskListRowKind.LogNow));
        if (!affected) return;
        // 重载会重建正在编辑的单元格、把草稿写回输入框：组字期间这样做会打断输入法，没上屏的拼音变成字母留在框里。
        // 推迟到组字结束：上屏后的停输保存、收起、切列表都会经 CommitDraft 补上。
        if (View is { IsComposing: true }) reloadDeferred = true;
        else Refresh();
    }

    private void Run(Action command)
    {
        try
        {
            command();
        }
        catch (StoreError error)
        {
            // 失败时数据源没有改动；重查一次，撤回界面上的乐观移动
            OnError?.Invoke(error);
            Refresh();
        }
    }

    /// 模型收起、换选择之后都经这里：提交它交出来的修改，并让控件删掉收起时丢掉的那一行空白新任务
    /// （12-21 崩溃：控件多出一行，点击时越界）。只在控件确实比模型多一行时删，整个重画的路径不受影响。
    private void Apply(TaskEdit? edit)
    {
        if (model.DroppedRow is { } dropped)
        {
            model.DropDroppedRow();
            if (View is { } view && view.RowCount == model.Rows.Count + 1) view.RemoveRows([dropped], animated: false);
        }
        if (edit is not null) Submit(edit);
    }

    // 分组、分页

    /// 项目分组标题的饼图份额；别的分组 null。
    public double? ProjectFraction(TaskSectionKind section) =>
        ContainerOf(section) is ViewID.Project(var id) ? headerProgress.GetValueOrDefault(id, new ProjectProgress(0, 0)).Fraction : null;

    /// 侧边栏里的项目（随时的分组）加上这一页里的项目行（某天里休眠的项目）：同一个口径（不含已取消）。
    private Dictionary<string, ProjectProgress> Progress(ViewResult result)
    {
        Dictionary<string, ProjectProgress> progress = [];
        if (result.Sections.Any(s => ContainerOf(s.Kind) is ViewID.Project))
        {
            foreach (var project in Attempt(() => store.Sidebar())?.Projects ?? []) progress[project.Id] = project.Progress;
        }
        foreach (var row in result.Rows)
        {
            if (row.ProjectProgress is { } own) progress[row.Id] = own;
        }
        return progress;
    }

    /// 点了「显示另外 N 项」：这个分组在本次会话里一直展开（切走再回来也是）。
    public void ShowMore(TaskSectionKind section)
    {
        expandedGroups.Add(new TaskSection(section, []).Id);
        Refresh();
    }

    private bool HasUnlogged => Attempt(() => (store as ILogModeReading)?.HasUnlogged()) ?? false;

    /// 日志最下面的「显示更多」（N39）：再显示一页。选中的是那一行时，接着选中新出来的第一项。
    public void ShowMoreItems()
    {
        var next = model.SelectsMoreItems ? pagedIds.ElementAtOrDefault(pages * ItemsPerPage) : null;
        pages++;
        Refresh();
        if (next is not null) SelectIds([next]);
    }

    /// 要显示几页才看得到这些项；都不在这个列表里时是 0。
    private int PagesFor(IReadOnlySet<string> ids)
    {
        for (var i = pagedIds.Count - 1; i >= 0; i--)
        {
            if (ids.Contains(pagedIds[i])) return i / ItemsPerPage + 1;
        }
        return 0;
    }

    /// 这一项在还没显示的几页里时，把它显示出来（N39）。返回它现在在不在列表里；被标签筛掉了的不在。
    public bool BringIn(IReadOnlySet<string> ids)
    {
        var needed = PagesFor(ids);
        if (needed > pages)
        {
            pages = needed;
            Refresh();
        }
        return model.Rows.Any(r => ids.Contains(r.Id));
    }

    // 选择

    /// 这一行能不能选。项目分组标题也能（G2，Things 一样）：选中后新建就放在这个分组的最前面；「显示更多」也能（N39）：↓ 走到它，再按回车或空格。
    public bool CanSelect(int row) => model.Rows[row] is var r && (r.IsTask || r.HeadingId is not null || r.IsMoreItems);

    /// 控件里应该选中的行。
    public IReadOnlyList<int> SelectedRowIndexes =>
        [.. Enumerable.Range(0, model.Rows.Count).Where(i => model.Rows[i] is var r && (model.SelectedIds.Contains(r.Id)
            || (r.HeadingId is { } heading && heading == model.SelectedHeading) || (r.IsMoreItems && model.SelectsMoreItems)))];

    /// 用户在控件里改了选择。选中别的行或多选：收起卡片并提交修改（UX02）。
    public void SelectRows(IEnumerable<int> rows)
    {
        HashSet<string> ids = [.. rows.Where(i => i >= 0 && i < model.Rows.Count).Select(i => model.Rows[i].Id)];
        var expanded = model.ExpandedId;
        Apply(model.Select(ids));
        SyncCardChecklist();
        if (expanded is not null && model.ExpandedId is null) ReloadRows(expanded);
        // 多选划过「显示更多」（N39）：只留任务。
        if (ids.Count > 1 && model.Rows.Any(r => r.IsMoreItems && ids.Contains(r.Id))) View?.ApplySelection();
        OnSelectionChange?.Invoke();
    }

    /// 选中这些行（「在所属列表中显示」、快速查找跳到任务）。
    public void SelectIds(IEnumerable<string> ids)
    {
        HashSet<string> wanted = [.. ids];
        BringIn(wanted);
        Apply(model.Select(wanted));
        SyncCardChecklist();
        View?.ApplySelection();
        if (RowIndex(r => wanted.Contains(r.Id)) is { } first) View?.ScrollToRow(first);
    }

    /// 选中一个分组标题（读屏和 ··· 菜单的「新建任务」用）。
    public void SelectHeading(string id)
    {
        if (model.Rows.FirstOrDefault(r => r.HeadingId == id) is { } row) SelectIds([row.Id]);
    }

    /// 选第一项 / 最后一项；`extend`：从当前选中扩展到顶部 / 底部。
    private void SelectEdge(bool top, bool extend)
    {
        IReadOnlyList<string> ids = [.. model.TaskRows.Select(r => r.Id)];
        if (ids.Count == 0) return;
        var edge = top ? 0 : ids.Count - 1;
        var selection = Selection;
        var anchor = extend && selection.Count > 0 ? ids.Index().First(r => r.Item == (top ? selection[^1] : selection[0])).Index : edge;
        SelectIds(ids.Take(Math.Max(anchor, edge) + 1).Skip(Math.Min(anchor, edge)));
    }

    /// 向上 / 向下多选一行。
    private void ExtendSelection(int delta)
    {
        IReadOnlyList<string> ids = [.. model.TaskRows.Select(r => r.Id)];
        if (ids.Count == 0) return;
        int[] selected = [.. Enumerable.Range(0, ids.Count).Where(i => model.SelectedIds.Contains(ids[i]))];
        if (selected is [])
        {
            SelectIds([delta < 0 ? ids[^1] : ids[0]]);
            return;
        }
        var next = delta < 0 ? selected[0] - 1 : selected[^1] + 1;
        if (next >= 0 && next < ids.Count) SelectIds([.. Selection, ids[next]]);
    }

    private int? RowIndex(Func<TaskListRow, bool> matches)
    {
        for (var i = 0; i < model.Rows.Count; i++)
        {
            if (matches(model.Rows[i])) return i;
        }
        return null;
    }

    private void ReloadRows(params IEnumerable<string?> ids)
    {
        HashSet<string> wanted = [.. ids.OfType<string>()];
        int[] rows = [.. Enumerable.Range(0, model.Rows.Count).Where(i => wanted.Contains(model.Rows[i].Id))];
        if (rows.Length > 0) View?.ReloadRows(rows);
    }

    // 展开与收起

    /// 只列项目的列表（所有项目、已归档项目，K3）：回车、双击打开项目，不展开卡片。
    private bool ListsProjects => CurrentView is ViewID.AllProjects or ViewID.LoggedProjects;

    /// 双击第 `row` 行，或对着选中的那一行回车；再次触发时收起（ui-design.md §5.2）。`newWindow`：按着 Ctrl 双击（M2）。
    /// 双击的第一下可能已经把这一行移出了列表（勾选完成、删除、移动），第二下还带着原来的行号：越界的行号什么都不做。
    public void ToggleExpanded(int row, bool newWindow = false)
    {
        if (row < 0 || row >= model.Rows.Count) return;
        var target = model.Rows[row];
        // 双击分组标题（N4）：原地改名。
        if (target.HeadingId is { } heading) BeginRenamingHeading(heading);
        else if (target.IsMoreItems) ShowMoreItems();
        else if (!target.IsTask) return;
        else if (newWindow && Task(target.Id) is { IsProject: true } && OnOpenInNewWindow is { } open) open(new ViewID.Project(target.Id));
        else if (ListsProjects) OnOpenList?.Invoke(new ViewID.Project(target.Id));
        else if (model.ExpandedId == target.Id) CollapseCard();
        else ExpandCard(target.Id);
    }

    public void ExpandCard(string id)
    {
        if (ListsProjects || !model.Rows.Any(r => r.Id == id)) return;
        var previous = model.ExpandedId;
        Apply(model.Expand(id));
        ReloadCardChecklist();
        ReloadRows(previous, id);
        View?.ApplySelection();
        View?.FocusCardTitle();
    }

    public void CollapseCard()
    {
        if (model.ExpandedId is not { } previous) return;
        draftTimer?.Dispose();
        Apply(model.Collapse());
        SyncCardChecklist();
        // 新任务第一次入库就在这一步（回车、点到别处，没等到停输保存时）：`Submit` 把占位 ID 换成了真实 ID，
        // 按收起前的 ID 找不到这一行，它就不会被重画，停在卡片的样子——一行既没有标题也没有复选框。
        // 所以按当前的 ID 刷新：入库后它就是现在选中的那行。
        ReloadRows(model.Rows.Any(r => r.Id == previous) ? previous : model.SelectedIds.FirstOrDefault());
        View?.ApplySelection();
        // 焦点回到原行（§9）
        View?.FocusList();
    }

    /// 打开的卡片：选中整个标题（新建重复任务之后好直接改名）。
    public void SelectTitleInOpenCard()
    {
        if (model.ExpandedId is not null) View?.FocusCardTitle(selectAll: true);
    }

    // 卡片输入

    /// 卡片里打了字；没变的传 null。
    public void EditDraft(string id, string? title = null, string? notes = null)
    {
        if (model.Draft?.Id != id) return;
        model.UpdateDraft(title, notes);
        // 备注多了一行（或少了一行）：卡片跟着变高
        if (notes is not null && MeasureNotes()) ExpandedHeightChanged();
        // 停输一会儿自动保存（T03）；切列表、多选、收起会更早提交，之后这里取到的是空修改。
        draftTimer?.Dispose();
        draftTimer = Schedule(DraftSaveDelay, CommitDraft);
    }

    /// 立即提交卡片里未保存的修改。
    public void CommitDraft()
    {
        draftTimer?.Dispose();
        Apply(model.SaveDraft());
        // 组字已经结束、之前推迟了重载：现在补上。
        if (reloadDeferred && View is not { IsComposing: true }) Refresh();
    }

    private void Submit(TaskEdit edit)
    {
        if (CurrentView is not { } view) return;
        try
        {
            if (!edit.IsNew)
            {
                store.Edit(edit.Id, edit.Title, edit.Notes);
                return;
            }
            // 第一次有内容才入库（UX01：空白新建不存、不占撤销）。
            string title = edit.Title ?? "", notes = edit.Notes ?? "";
            var id = edit.IsNote && store is INoteCreating creator
                ? creator.CreateNote(title, notes, view, edit.After) : store.Create(title, notes, view, edit.After);
            // `Create` 会同步发出变更通知，重查可能已把真实行带进列表，同一任务就有占位行和真实行两行。
            // `Adopt` 保留用户正在编辑的占位行、删掉重复的真实行。只告诉控件删了那一行：
            // 不能整个重画——那会重建正在编辑的单元格，打断输入、把已输入的文字整段选中。
            // 行数变了又不告诉控件，控件会按旧行数排版，读到不存在的行就越界崩溃。
            if (model.Adopt(edit.Id, id) is { } removed) View?.RemoveRows([removed], animated: false);
        }
        catch (StoreError error)
        {
            OnError?.Invoke(error);
        }
    }

    /// 打开的那张卡片高度变了。模型刚换过行、控件还没重画时不说：行号对不上，随后的重画会重新量。
    private void ExpandedHeightChanged()
    {
        if (View?.RowCount == model.Rows.Count && RowIndex(r => r.Id == model.ExpandedId) is { } row) View?.HeightChanged(row);
    }

    /// 按展开卡片的备注（草稿）和现在的宽度重算备注框的高度；返回是否变了。
    private bool MeasureNotes()
    {
        double? height = model.Draft is { } draft ? View?.NotesHeight(draft.Notes) : null;
        if (model.ExpandedNotesHeight == height) return false;
        model.ExpandedNotesHeight = height;
        return true;
    }

    /// 列表的宽度变了，或者卡片里开始、结束编辑标签：备注和标签重新折行，卡片高度跟着变。
    public void CardLayoutChanged()
    {
        if (MeasureNotes()) ExpandedHeightChanged();
        UpdateCardRows();
    }

    /// 卡片里的行数（清单、日期、标签）可能变了：重算高度，不动画，打字时卡片立刻跟上。
    private void UpdateCardRows()
    {
        var row = model.Rows.FirstOrDefault(r => r.Id == model.ExpandedId);
        int? checklist = checklistItems.Count + (ChecklistPending is null ? 0 : 1) is > 0 and var n ? n : null;
        var dates = row is null ? 0 : DateRows(Task(row.Id));
        var tags = row is null ? 0 : View?.TagLines(row.TagTitles) ?? Math.Min(row.TagTitles.Count, 1);
        if ((model.ExpandedChecklistRows, model.ExpandedDateRows, model.ExpandedTagLines) == (checklist, dates, tags)) return;
        (model.ExpandedChecklistRows, model.ExpandedDateRows, model.ExpandedTagLines) = (checklist, dates, tags);
        ExpandedHeightChanged();
    }

    /// 卡片里有几行日期（计划、截止日）。移植自 TaskRowView.swift 的 `dateRows(for:)`。
    internal static int DateRows(TaskRow? task) =>
        (task?.When is When.On or When.Someday ? 1 : 0) + (task?.Deadline is null ? 0 : 1);

    /// 卡片上可以移除的那几样。
    public void ClearWhen(string id)
    {
        // 清除排期回随时（§2.2），不回收件箱
        When anytime = new When.Anytime();
        if (OnRedate is { } redate) redate([id], new RedateTarget.When(anytime));
        else Run(() => store.SetWhen([id], anytime));
    }

    public void ClearDeadline(string id) => Run(() => store.SetDeadline([id], null));
    public void ClearReminder(string id) => Run(() => (store as IReminderEditing)?.ClearReminder([id]));

    /// 卡片里的标签输入框（H3）：加一个已有的、新建并加上、去掉一个。
    public void ApplyTag(string id, string tag) => EditTags(editor => editor.EditTags([id], [tag], []));
    public void CreateTag(string id, string title) => EditTags(editor => editor.CreateTag(title, [id]));
    public void RemoveTag(string id, string tag) => EditTags(editor => editor.EditTags([id], [], [tag]));

    private void EditTags(Action<ITagEditing> command)
    {
        if (store is not ITagEditing editor) return;
        CommitDraft();
        Run(() => command(editor));
    }

    /// 副本卡片里点「打开模板」。
    public void OpenTemplate(string id)
    {
        if (Task(id)?.RepeatBadge?.TemplateId is { } template) OnOpenTemplate?.Invoke(template);
    }

    /// 卡片右下角的日期、标签、截止日图标和日期行：发和菜单同一条命令（窗口层处理）。
    public void RequestCardCommand(string id, string command)
    {
        if (model.ExpandedId != id) return;
        CommitDraft();
        OnRequestCommand?.Invoke(command);
    }

    // 命令

    /// 列表能执行的命令目录 ID（core/fixtures/commands/catalog.json）。按键由 CommandRouter 分派，以命令 ID 调 `Perform`。
    public static IReadOnlySet<string> CommandIds { get; } = new HashSet<string>
    {
        "todo.create", "todo.create_below", "note.create", "todo.open", "todo.save_close", "todo.complete", "todo.cancel",
        "todo.delete", "todo.move", "todo.move_up", "todo.move_down", "todo.move_top", "todo.move_bottom",
        "select.first", "select.last", "select.extend_up", "select.extend_down", "select.extend_top",
        "select.extend_bottom", "select.all",
    };

    /// 按命令 ID 执行。返回 false 表示这个列表不处理该命令。
    public bool Perform(string commandId)
    {
        DismissMovedOut();
        switch (commandId)
        {
            case "todo.create" or "todo.create_below": CreateTask(); break;
            case "note.create": if (store is INoteCreating) CreateTask(note: true); break;
            case "todo.open": ToggleExpanded(SelectedRowIndexes is [.., var last] ? last : -1); break;
            case "todo.save_close": CollapseCard(); break;
            case "todo.complete": ToggleStatus(Selection, cancel: false); break;
            case "todo.cancel": ToggleStatus(Selection, cancel: true); break;
            case "todo.delete": DeleteSelection(); break;
            case "todo.move": RequestMove(); break;
            case "todo.move_up": NudgeSelection(-1); break;
            case "todo.move_down": NudgeSelection(1); break;
            case "todo.move_top": MoveSelectionToEdge(top: true); break;
            case "todo.move_bottom": MoveSelectionToEdge(top: false); break;
            case "select.first": SelectEdge(top: true, extend: false); break;
            case "select.last": SelectEdge(top: false, extend: false); break;
            case "select.extend_up": ExtendSelection(-1); break;
            case "select.extend_down": ExtendSelection(1); break;
            case "select.extend_top": SelectEdge(top: true, extend: true); break;
            case "select.extend_bottom": SelectEdge(top: false, extend: true); break;
            case "select.all": SelectIds(model.TaskRows.Select(r => r.Id)); break;
            default: return false;
        }
        return true;
    }

    /// 选中项上移 / 下移一行（UI06、UX11）。
    public void NudgeSelection(int direction) => MoveSelection((probe, ids) => probe.Nudge(ids, direction));

    /// 选中项移到所在分组的顶部 / 底部。
    public void MoveSelectionToEdge(bool top) => MoveSelection((probe, ids) => probe.MoveToEdge(ids, top));

    private void MoveSelection(Func<TaskListModel, IReadOnlyList<string>, MoveResult?> move)
    {
        var ids = Selection;
        if (ids.Count == 0 || CurrentView is { AllowsManualOrder: false }) return;
        CommitDraft();
        var probe = model.Copy();
        if (move(probe, ids) is not { } moved || !AcceptsReorder(ids, moved.Section)) return;
        model = probe;
        FinishMove(moved);
    }

    /// 拖拽和键盘共用的收尾：写进数据源，选中原行，焦点不丢，播报新位置。
    private void FinishMove(MoveResult result)
    {
        if (CurrentView is not { } view) return;
        View?.Reload();
        if (RowIndex(r => r.Id == result.Ids[0]) is { } row) View?.ScrollToRow(row);
        if (view is ViewID.Upcoming && result.Section.PlannedDay(store.Today) is { } day && OnRedateDropped is { } redate)
        {
            // 要问的（N27）：答了以后再播报。
            if (!redate(result.Ids, new RedateTarget.When(new When.On(day)))) return;
        }
        else
        {
            Run(() => store.Move(result.Ids, view, result.Section, result.After, result.Before));
        }
        AnnounceMoved(result.Ids);
    }

    /// 播报移动后的位置。
    public void AnnounceMoved(IReadOnlyList<string> ids)
    {
        if (ids is not [var first, ..] || model.PositionDescription(first) is not { } text) return;
        Announce(ids.Count > 1 ? L10n.Format("announce.moved_many_at", ids.Count, text) : text);
    }

    public void Announce(string text)
    {
        LastAnnouncement = text;
        View?.Announce(text);
    }

    /// 完成选中项；全部已完成时重开。`cancel`：取消（T09 批量完成）。笔记没有完成状态，跳过（N31）。
    public void ToggleStatus(IReadOnlyList<string> selected, bool cancel)
    {
        IReadOnlyList<string> ids = [.. selected.Where(id => Task(id) is not { IsNote: true })];
        if (ids.Count == 0) return;
        CommitDraft();
        var target = cancel ? ItemStatus.Canceled : ItemStatus.Completed;
        var allDone = ids.All(id => Task(id)?.Status == target);
        // 命令提交后列表立刻重查，预测行会被副本替换：先记下第一行。
        var firstRow = Task(ids[0]);
        // 立即移入日志：勾上的行先留在原处（显示勾和划线），等一会儿再淡出收起（L4，Things）。
        // 等的时候再点一下（重开）：重查结果里又有它，就不再让它离开。
        if (!allDone && Attempt(() => (store as ILogModeReading)?.LogMode()) == LogMode.Immediate) model.BeginLeaving(ids, target);
        if (!allDone && OnConfirmClose is { } confirm)
        {
            var revision = (store as IRevisionReporting)?.Revision;
            confirm(ids, target);
            // 询问框里选了「取消操作」：什么都没写，也不播报，也不离开。
            if (revision is not null && revision == (store as IRevisionReporting)?.Revision)
            {
                model.FinishLeaving();
                return;
            }
        }
        else
        {
            Run(() => store.SetStatus(ids, allDone ? ItemStatus.Open : target));
        }
        if (model.Leaving.Count > 0)
        {
            // 再勾一行时从头计时，几行一起走（Things 连着勾几项也是一起收起）。
            leavingTimer?.Dispose();
            leavingTimer = Schedule(LogDelay, FinishLeaving);
        }
        if (firstRow is null) return;
        // 计划里勾选副本、预测行：提示提前完成了哪一期（§5.1），可撤销。
        var early = !allDone && !cancel && ids.Count == 1 && firstRow.RepeatBadge?.Occurrence is { } day && day > store.Today ? day : (LocalDay?)null;
        Announce(
            early is { } occurrence ? L10n.Format("repeat.completed_early", RowFormat.MonthDay(occurrence))
            : allDone ? L10n.Format("announce.reopened", firstRow.Title)
            : ids.Count > 1 ? L10n.Format(cancel ? "announce.canceled_many" : "announce.completed_many", ids.Count)
            : L10n.Format(cancel ? "announce.canceled" : "announce.completed", firstRow.Title));
    }

    /// 勾上后等够了时间：离开的行和跟着它们的分组标题一起移走。
    private void FinishLeaving()
    {
        var removed = model.FinishLeaving();
        if (removed.Count == 0) return;
        if (View is { } view)
        {
            if (view.RowCount == model.Rows.Count + removed.Count)
            {
                view.RemoveRows(removed, animated: !ReduceMotion());
                view.ApplySelection();
            }
            else
            {
                view.Reload();
            }
        }
        OnSelectionChange?.Invoke();
    }

    /// 删除选中项（移到垃圾箱），选中下一行。
    public void DeleteSelection()
    {
        var ids = Selection;
        if (CurrentView is ViewID.Trash || ids.Count == 0) return;
        CommitDraft();
        Apply(model.Collapse());
        IReadOnlyList<string> visible = [.. model.TaskRows.Select(r => r.Id)];
        var last = visible.Index().Last(r => ids.Contains(r.Item)).Index;
        var next = visible.Skip(last + 1).FirstOrDefault() ?? visible.Take(last).LastOrDefault(id => !ids.Contains(id));
        Apply(model.Select(next is null ? new HashSet<string>() : new HashSet<string> { next }));
        SyncCardChecklist();
        Run(() => store.Delete(ids));
        View?.ApplySelection();
        Announce(ids.Count > 1 ? L10n.Format("announce.deleted_many", ids.Count) : L10n.Text("announce.deleted"));
    }

    /// 新建任务，选中项存在时插在其下方，然后展开卡片编辑标题。`note`：新建笔记（N31）。
    public void CreateTask(bool note = false)
    {
        if (CurrentView is not { AllowsCreate: true }) return;
        CommitDraft();
        Apply(model.InsertPending(Selection.LastOrDefault(), model.SelectedHeading, note));
        SyncCardChecklist();
        // 新行还不在数据源里：整个重画，再把焦点放进卡片标题。
        View?.Reload();
        if (RowIndex(r => r.Id == model.ExpandedId) is { } row) View?.ScrollToRow(row);
        View?.FocusCardTitle();
    }

    // 移动到别的列表

    public void RequestMove()
    {
        var ids = Selection;
        if (ids.Count == 0) return;
        CommitDraft();
        OnRequestMove?.Invoke(ids);
    }

    /// 移动菜单（I2）选了一个目标：一个命令、一个撤销组。移出了当前列表的项原来的位置上出现「已移出」。
    /// 返回新建的项目 ID（「新建项目“…”」）。
    public string? Move(IReadOnlyList<string> ids, MoveTarget target)
    {
        if (store is not ITargetMoving mover || ids.Count == 0) return null;
        CommitDraft();
        DismissMovedOut(reload: false);
        var index = RowIndex(r => ids.Contains(r.Id));
        string? created = null;
        Run(() => created = mover.Move(ids, target));
        View?.FocusList();
        var gone = ids.Count(id => !model.Rows.Any(r => r.Id == id));
        if (index is { } at && gone > 0 && CurrentView is { } view)
        {
            var name = view is ViewID.Inbox ? L10n.Text("move.moved_out_inbox") : Title(view);
            var text = gone == 1 ? L10n.Format("move.moved_out_one", name) : L10n.Format("move.moved_out_many", gone, name);
            ShowNotice(text, at);
            Announce(text);
        }
        AnnounceMovedAway(ids.Count);
        return created;
    }

    /// 移动弹窗确认后调用：移到另一个列表，焦点回到列表。
    public void Move(IReadOnlyList<string> ids, MoveDestination destination)
    {
        CommitDraft();
        var moved = true;
        if (destination.PlannedWhen(store.Today) is { } when && OnRedate is { } redate) moved = redate(ids, new RedateTarget.When(when));
        else Run(() => store.Move(ids, destination));
        View?.FocusList();
        if (moved) AnnounceMovedAway(ids.Count);
    }

    private void AnnounceMovedAway(int count) => Announce(count > 1 ? L10n.Format("announce.moved_many", count) : L10n.Text("announce.moved"));

    /// 任务转换为笔记，或反过来（N31）：行留在原处、照旧选中。打开的卡片先存好收起：清单会接到备注后面，
    /// 卡片里的旧草稿再存一次就把它盖掉了。命令失败的异常照常抛给应用层。
    public void ConvertInPlace(IReadOnlyList<string> ids, string announcement, Action command)
    {
        CollapseCard();
        DismissMovedOut();
        command();
        SelectIds(ids);
        Announce(announcement);
    }

    /// 几个任务转换为项目（N33）：留在这个列表，看得见的新项目选中。有的不再属于这个列表（收件箱、项目里的任务）时，
    /// 原来的位置上说一声它们变成了什么，和移动一样。
    public void Convert(IReadOnlyList<string> ids, Action command)
    {
        CommitDraft();
        DismissMovedOut();
        var index = RowIndex(r => ids.Contains(r.Id));
        command();
        SelectIds(ids);
        var text = L10n.Format("announce.converted_many", ids.Count);
        if (index is { } at && !ids.All(id => model.Rows.Any(r => r.Id == id))) ShowNotice(text, at);
        Announce(text);
    }

    /// 列表里的一行「…… [好]」：过几秒、下一个操作、换列表时去掉。
    private void ShowNotice(string title, int index)
    {
        movedOut = (title, index);
        model.InsertNotice(title, index);
        View?.Reload();
        movedOutTimer?.Dispose();
        movedOutTimer = Schedule(MovedOutDuration, () => DismissMovedOut());
    }

    /// 「好」、过了几秒、下一个操作、换列表：去掉「已移出」。
    public void DismissMovedOut(bool reload = true)
    {
        movedOutTimer?.Dispose();
        if (movedOut is null) return;
        movedOut = null;
        model.RemoveNotice();
        if (reload) View?.Reload();
    }

    /// 列表的名字：大标题、读屏都念它。核心不认识的列表（外部页）用本地化的名字。
    public string Title(ViewID view)
    {
        return Attempt(() => store.Query(view).Title) is { Length: > 0 } title ? title : RowFormat.ListTitle(view, store.Today);
    }

    /// 读不到就当没有（Swift 的 `try?`）：附带的读取（标签、清单、设置）失败不该让整个列表报错。
    private static T? Attempt<T>(Func<T?> read)
    {
        try
        {
            return read();
        }
        catch (StoreError)
        {
            return default;
        }
    }
}
