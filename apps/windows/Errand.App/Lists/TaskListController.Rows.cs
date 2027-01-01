// 行上的操作：打开分组标题的列表、拖放排序（包括别的窗口拖来的，N3）、行的右键菜单（I2）和模板的规则菜单（I4）。
// 移植自 apps/macos/Sources/ErrandList/TaskListView.swift 和 TaskListOrganize.swift。
using Errand.App.Store;

namespace Errand.App.Lists;

/// 规则菜单的一项；`Run` 为 null 的是分隔线。
public sealed record RuleMenuItem(string Title, Action? Run, bool Enabled = true);

public sealed partial class TaskListController
{
    // 打开列表

    /// 分组的今天里一个领域、项目标题打开哪个列表；别的标题为 null（随时、某天的分组标题照旧不能点）。
    internal static ViewID? ListOpening(TaskSectionKind section, ViewID? view) => view is ViewID.Today ? ContainerOf(section) : null;

    /// 领域、项目分组标题对应的列表（任何视图里）。
    internal static ViewID? ContainerOf(TaskSectionKind section) => section switch
    {
        TaskSectionKind.Container(var kind, var id, _) => ListOf(kind, id),
        TaskSectionKind.EveningGroup(var kind, var id, _) => ListOf(kind, id),
        _ => null,
    };

    private static ViewID ListOf(ContainerKind kind, string id) => kind == ContainerKind.Area ? new ViewID.Area(id) : new ViewID.Project(id);

    /// 打开第 `row` 行标题对应的列表；`newWindow`（按着 Ctrl）时在新窗口打开，随时、某天里的领域、项目标题也能（M2，Things）。
    public void OpenHeader(int row, bool newWindow = false)
    {
        if (model.Rows.ElementAtOrDefault(row) is not { IsHeader: true, Section: var section }) return;
        if (newWindow && ContainerOf(section) is { } container) OnOpenInNewWindow?.Invoke(container);
        else if (ListOpening(section, CurrentView) is { } list) OnOpenList?.Invoke(list);
    }

    /// 选中的那一行是项目时，它的项目视图（在新窗口打开，M2）。
    public ViewID? SelectedProject => SelectedRows is [{ IsProject: true, Id: var id }] ? new ViewID.Project(id) : null;

    // 悬停的日历（K2）

    /// 正在拖动行：悬停的日历不出现。
    public bool IsDragging { get; private set; }

    public bool CanShowHoverDate(string id) =>
        !IsDragging && CurrentView is not (ViewID.Logbook or ViewID.Trash) && !TaskListModel.IsPendingId(id) && model.TaskRows.Any(r => r.Id == id);

    /// 选中这一行（点的不在已选中的多行里时），发 Jump Start 同一条命令；面板挂在这一行下面。
    public void RequestWhen(string id)
    {
        if (!CanShowHoverDate(id)) return;
        if (Selection is not [var only] || only != id) SelectIds([id]);
        OnRequestCommand?.Invoke("when.jump_start");
    }

    // 拖放

    /// 拖动时要高亮的目标分组（计划视图拖拽改期、拖入今晚）。
    public TaskSectionKind? DropSection { get; private set; }

    /// 这一行能不能拖：任务、项目分组标题能，日历事件、工单、开关不能。
    public bool CanDrag(int row) => model.Rows.ElementAtOrDefault(row) is { } r && (r.IsTask || (Organizer is not null && r.HeadingId is not null));

    public void BeginDrag()
    {
        CommitDraft();
        IsDragging = true;
    }

    public void EndDrag()
    {
        IsDragging = false;
        HighlightDropSection(null);
    }

    /// 领域页的「计划」「某天」组（N8）：Things 的计划按日子排，拖进去不会设日期，所以不接受；
    /// 组里的行也不能拖出来变成现在的项（改日期用 When）。别的分组照旧。
    private bool AcceptsReorder(IReadOnlyCollection<string> ids, TaskSectionKind section) =>
        !TaskListModel.IsLaterSection(section)
        // 重复的下一期没有对应的任务，在一天里没有顺序可排（N34）；改日子在计划里拖，或用 When。
        && (CurrentView?.PlannedDay(store.Today) is null || !ids.Any(id => Task(id)?.RepeatBadge is RepeatBadge.Forecast))
        && !model.Rows.Any(r => r.IsTask && ids.Contains(r.Id) && TaskListModel.IsLaterSection(r.Section));

    /// 拖到 `row`（放下位置下面那一行的下标，可以等于行数）接不接受。
    internal bool AcceptsReorder(IReadOnlyCollection<string> ids, int row) => AcceptsReorder(ids, model.SectionForDrop(row));

    /// 拖着 `ids` 经过第 `row` 行之前（`on`：正好在这一行上）。返回会放在哪一行之前；null 是不接。
    /// 只允许插在行与行之间；放到分组标题上等于放进这个分组的顶部。
    public int? ValidateDrop(IReadOnlyCollection<string> ids, int row, bool on = false)
    {
        if (CurrentView is { AllowsManualOrder: false } and not ViewID.Upcoming || !AcceptsForeign(ids)) return null;
        var target = on && model.Rows.ElementAtOrDefault(row) is { IsHeader: true } ? row + 1 : row;
        var accepts = model.Rows.Count == 0 || AcceptsReorder(ids, target);
        HighlightDropSection(accepts && model.Rows.Count > 0 ? model.SectionForDrop(target) : null);
        return accepts ? target : null;
    }

    /// 放下。别的窗口拖来的任务（N3）先作为行插到放下的位置，再和列表内拖动一样交给数据源：
    /// 核心的排序命令把它们收进这个列表（移动菜单、日期命令的效果），一次放下一个撤销组。
    public bool AcceptDrop(IReadOnlyCollection<string> ids, int row)
    {
        HighlightDropSection(null);
        if (!AcceptsForeign(ids) || !AcceptsReorder(ids, row)) return false;
        model.InsertRows(ForeignRows(ids), row);
        HashSet<string> movable = [.. model.TaskRows.Select(r => r.Id).Intersect(ids)];
        if (movable.Count == 0) return false;
        Apply(model.Select(movable));
        SyncCardChecklist();
        FinishMove(model.Move(movable, row));
        return true;
    }

    private void HighlightDropSection(TaskSectionKind? section)
    {
        var next = section is not null && model.Rows.Any(r => r.IsHeader && r.Section == section) ? section : null;
        if (next == DropSection) return;
        int[] changed = [.. model.Rows.Index().Where(r => r.Item.IsHeader && (r.Item.Section == DropSection || r.Item.Section == next)).Select(r => r.Index)];
        DropSection = next;
        if (changed.Length > 0) View?.ReloadRows(changed);
    }

    /// 不在这个列表里的任务（别的窗口拖来的）。
    private IEnumerable<string> ForeignIds(IEnumerable<string> ids) => ids.Except(model.TaskRows.Select(r => r.Id));

    /// 别的窗口拖来的都是还在的任务、不是项目（项目只能拖到侧边栏的领域上，K4），这个列表才接。
    private bool AcceptsForeign(IEnumerable<string> ids) => ForeignIds(ids).All(id => ReadTask(id) is { IsProject: false });

    /// 别的窗口拖来的任务的当前值和它们在这个列表里的行。
    private IReadOnlyList<TaskListRow> ForeignRows(IEnumerable<string> ids)
    {
        if (CurrentView is not { } view) return [];
        TaskRow[] foreign = [.. ForeignIds(ids).Select(ReadTask).OfType<TaskRow>()];
        foreach (var task in foreign) tasks[task.Id] = task;
        return [.. foreign.Select(task => TaskListRow.From(task, view, store.Today))];
    }

    private TaskRow? ReadTask(string id) => Attempt(() => (store as ITaskReading)?.Task(id));

    // 行菜单

    /// 右键一行：不在已选中的多行里就先选中它。返回 false 是这一行没有任务菜单
    /// （分组标题的菜单是 `HeadingActions`，Things 的分组标题右键也是）。
    public bool SelectForMenu(int row)
    {
        if (model.Rows.ElementAtOrDefault(row) is not { IsTask: true, Id: var id } || TaskListModel.IsPendingId(id)) return false;
        if (!model.SelectedIds.Contains(id)) SelectIds([id]);
        return true;
    }

    /// 选中项的行菜单项：每一项发一条命令（`OnRequestCommand`），和菜单栏、快捷键是同一条路。
    public IReadOnlyList<RowMenuItem> ContextMenuItems()
    {
        var rows = SelectedRows;
        TaskRow[] todos = [.. rows.Where(r => !r.IsProject)];
        return RowContextMenu.Items(new RowMenuSelection
        {
            Count = Math.Max(rows.Count, 1),
            Projects = rows.Count - todos.Length,
            Notes = rows.Count(r => r.IsNote),
            Container = todos.Any(r => r.Container is Container.Project) ? ContainerKind.Project
                : todos.Any(r => r.Container is Container.Area) ? ContainerKind.Area : null,
            Revealable = todos.Any(r => r.Container switch
            {
                Container.Project(var id) => CurrentView != new ViewID.Project(id),
                Container.Area(var id) => CurrentView != new ViewID.Area(id),
                Container.None => false,
            }),
            Closed = rows.Count > 0 && rows.All(r => r.Status != ItemStatus.Open),
            Trashed = CurrentView is ViewID.Trash,
        });
    }

    /// 选中的都是模板或计划里的期次时，行菜单的「重复」是子菜单（N13，Things 3.23）：一项时和卡片的规则菜单一样，
    /// 几项时只有暂停、恢复、停止（文章：可以一起暂停、恢复、停止，不能一起改规则）。其余情况 null（照旧「重复…」）。
    public IReadOnlyList<RuleMenuItem>? RepeatSubmenu()
    {
        var rows = SelectedRows;
        if (store is not IRepeatReading || rows.Count == 0 || !rows.All(r => r.RepeatBadge is RepeatBadge.Template or RepeatBadge.Forecast)) return null;
        return rows is [var only]
            ? RuleMenu(only.RepeatBadge?.TemplateId ?? only.Id)
            : [RuleCommand("repeat.menu.pause", "repeat.pause"), RuleCommand("repeat.menu.resume", "repeat.resume"), RuleCommand("repeat.menu.stop", "repeat.stop")];
    }

    /// 模板卡片的规则行（I4，Things）：规则的描述。不是模板、读不到规则时为 null。
    public string? RuleText(string id)
    {
        if (Task(id)?.RepeatBadge is not RepeatBadge.Template || ReadRule(id) is not { } rule) return null;
        var text = new RepeatPickerModel(store.Today, rule.Setting, rule.Until, rule.Remaining).Summary;
        return rule.State == RepeatState.Paused ? L10n.Format("repeat.rule_paused", text) : text;
    }

    /// 规则菜单：修改规则…、创建下一份、显示上一份、暂停 / 恢复、停止。命令作用于选中的这张卡片。
    public IReadOnlyList<RuleMenuItem> RuleMenu(string id)
    {
        var state = ReadRule(id)?.State;
        var previous = Attempt(() => (store as IRepeatReading)?.RepeatCopies(id))?.LastOrDefault();
        return
        [
            RuleCommand("repeat.menu.edit", "repeat.edit"),
            RuleCommand("repeat.menu.create_next", "repeat.create_next") with { Enabled = state != RepeatState.Stopped },
            new(L10n.Text("repeat.menu.show_previous"), () =>
            {
                if (previous is not null) OnRevealCopy?.Invoke(previous.Id);
            }, Enabled: previous is not null),
            new("", null),
            state == RepeatState.Paused ? RuleCommand("repeat.menu.resume", "repeat.resume") : RuleCommand("repeat.menu.pause", "repeat.pause"),
            RuleCommand("repeat.menu.stop", "repeat.stop"),
        ];
    }

    private RuleMenuItem RuleCommand(string key, string command) => new(L10n.Text(key), () => OnRequestCommand?.Invoke(command));

    private RepeatRuleInfo? ReadRule(string id) => Attempt(() => (store as IRepeatReading)?.RepeatRule(id));

    /// 共享选中项的文字，和「拷贝为纯文本」是同一段（N30）。
    public string ShareText => Attempt(() => (store as IItemCopying)?.CopyAsText(Selection, L10n.Text("copy_as.deadline"))) ?? "";
}
