// 真实数据源：ITaskStore 契约接到 Rust 核心（ErrandCore，经 UniFFI）。
// 只做类型转换，规则全在核心里（design.md §2 第 1 点）：视图成员、分组、排序、入日志、DayClock。
// 移植自 apps/macos/Sources/ErrandCoreStore/CoreTaskStore.swift；枚举的对应关系在 CoreTaskStore.Mapping.cs。
//
// 线程：在主线程调用；核心的调用都是同步的（内部有锁），命令的变更通知在发命令的线程上同步回调，
// 所以主线程发的命令在返回前就通知完了（侧边栏计数同一轮刷新，T02）。别的线程（CLI、将来的同步）
// 来的变更切回主线程再转成 StoreChange。
using Errand.App.Store;
using Errand.Core;

namespace Errand.App.CoreStore;

public sealed partial class CoreTaskStore :
    ITaskStore, IListOrganizing, IItemCopying, IHeadingCreating, INoteCreating, ITargetMoving, ITaskReading, ISidebarOrdering,
    IRevisionReporting, IReminderEditing, IRepeatReading, ILogModeReading, ITagEditing, IDateEntering, IDisposable
{
    private readonly ErrandCore core;
    private readonly IMainThread main;
    private readonly List<(ulong Token, Action<StoreChange> Listener)> listeners = [];
    private readonly ulong bridgeToken;
    private ulong nextToken = 1;
    private bool disposed;

    private CoreTaskStore(ErrandCore core, IMainThread main)
    {
        this.core = core;
        this.main = main;
        bridgeToken = core.Subscribe(new ListenerBridge(this, main));
    }

    internal ErrandCore CoreForTesting => core;

    /// 最近一次已投递的变更 revision；核心每提交一个命令加一。
    public ulong Revision { get; private set; }

    /// 打开（或新建）磁盘库：迁移、收尾被打断的恢复（B1）。`today` 为 null 时跟随系统时钟（应用用这个）。
    /// `main` 不传就是当前线程，所以应用要在界面线程上调用。
    public static CoreTaskStore Open(string path, LocalDay? today = null, IMainThread? main = null)
    {
        main ??= MainThread.Capture();
        return new CoreTaskStore(Wrap(() => ErrandCore.Open(path, today?.ToString())), main);
    }

    /// 只读打开一个已经存在的库（N42：小组件读共享位置里的副本）。查询照常，写命令抛 `storage`；
    /// 不新建、不迁移、不动文件。`today` 为 null 时跟随系统时钟。
    public static CoreTaskStore OpenReadOnly(string path, LocalDay? today, IMainThread? main = null)
    {
        main ??= MainThread.Capture();
        return new CoreTaskStore(Wrap(() => ErrandCore.OpenReadOnly(path, today?.ToString())), main);
    }

    /// 内存库，时钟停在 `today`：测试用；`Advance` 推进。
    public static CoreTaskStore InMemory(LocalDay today, IMainThread? main = null)
    {
        main ??= MainThread.Capture();
        return new CoreTaskStore(Wrap(() => ErrandCore.OpenInMemory(today.ToString(), "09:00")), main);
    }

    /// 打开时原来的库因结构和这个版本不兼容（正式版之前的旧库）被移到了哪里（N10）；没有移是 null。
    /// 原位置已经是一个新的空库，旧文件留着不删。
    public string? SetAsideLibrary => core.SetAsideLibrary();

    /// 把当前库完整地写一份到 `to`（N42：发布给小组件的副本）。原库照常读写。
    public void WriteCopy(string to) => Wrap(() => core.WriteCopy(to));

    /// 应用退出时调用：断开核心的回调，关闭库文件。
    public void Dispose()
    {
        if (disposed) return;
        disposed = true;
        core.Unsubscribe(bridgeToken);
        listeners.Clear();
        core.Dispose();
    }

    // ITaskStore

    public LocalDay Today => LocalDay.Parse(core.Today()) ?? LocalDay.Today();

    public ViewResult Query(ViewID view) => view switch
    {
        ViewID.Tag or ViewID.Deadlines or ViewID.Tomorrow or ViewID.Day or ViewID.Notes or ViewID.LoggedProjects or ViewID.Items =>
            Page(view, new ListFilter()).Result,
        ViewID.Repeating => new ViewResult(view, "", Sections(Wrap(core.RepeatingList))),
        ViewID.AllProjects => new ViewResult(view, "", Sections(Wrap(core.AllProjects))),
        _ => new ViewResult(view, Title(view), Sections(Wrap(() => core.View(ViewKey(view))))),
    };

    public SidebarSnapshot Sidebar()
    {
        var s = Wrap(core.Sidebar);
        var counts = new Dictionary<ViewID, int>();
        foreach (var c in s.Counts)
            if (ViewID.Parse(c.View) is { } view) counts[view] = (int)c.Count;
        return new SidebarSnapshot(
            counts,
            s.Projects.Select(Project).ToValueList(),
            s.Areas.Select(a => new AreaSummary(a.Id, a.Title) { TagIds = a.TagIds.ToValueList() }).ToValueList())
        {
            TodayDue = (int)s.TodayDue,
            InboxDue = (int)s.InboxDue,
            LaterProjects = s.LaterProjects.Select(Project).ToValueList(),
            TrashCount = (int)s.TrashItems,
        };
    }

    public string Create(string title, string notes, ViewID view, string? after) =>
        CreateItem(new FfiCommand.Create(title, notes, CreateTarget(view), Neighbour(after)));

    /// 列表里的笔记（N31）。
    public string CreateNote(string title, string notes, ViewID view, string? after) =>
        CreateItem(new FfiCommand.CreateNote(title, notes, CreateTarget(view), Neighbour(after)));

    /// 重复的下一期（`模板ID@期次`）没有对应的任务，不能当邻居；它总在一天的最后，没有邻居就是放在它前面。
    private static string? Neighbour(string? id) => id is not null && ForecastKey(id) is null ? id : null;

    /// 空白新建不入库（UX01）：界面照常展开卡片，等有了标题再建。没有 ID 就是没建。
    private string CreateItem(FfiCommand command) =>
        Execute(command).CreatedId ?? throw new StoreError("unchanged", "blank to-do was not stored");

    public void Edit(string id, string? title, string? notes) => Execute(new FfiCommand.Edit(id, title, notes));

    public void SetStatus(IReadOnlyList<string> ids, ItemStatus status)
    {
        switch (status)
        {
            case ItemStatus.Open:
                Execute(new FfiCommand.Reopen([.. ids]));
                break;
            case ItemStatus.Completed:
                // 计划视图里的预测行没有对应的任务：勾选即「按期次取出或建副本 + 完成」（C1）。
                // 是不是预测行、是哪一期，由核心合成的行说（N56），不在这里解析 ID。
                if (ids.Count == 1 && Badge(Wrap(() => core.ItemOrForecast(ids[0]))) is RepeatBadge.Forecast(var template, var day))
                    Execute(new FfiCommand.CompleteOccurrence(template, day.ToString()));
                else
                    Execute(new FfiCommand.Complete([.. ids]));
                break;
            case ItemStatus.Canceled:
                Execute(new FfiCommand.Cancel([.. ids]));
                break;
        }
    }

    public void SetWhen(IReadOnlyList<string> ids, When when) => Redate(ids, new RedateTarget.When(when));

    public void SetDeadline(IReadOnlyList<string> ids, LocalDay? deadline) => Execute(deadline is { } day
        ? new FfiCommand.SetDeadline([.. ids], day.ToString())
        : new FfiCommand.ClearDeadline([.. ids]));

    public void Move(IReadOnlyList<string> ids, ViewID view, TaskSectionKind section, string? after, string? before)
    {
        // 契约：被移动的行保持它们在列表里的相对顺序。核心按参数顺序放，所以先按当前顺序排好。
        var order = Query(view).Rows.Select(r => r.Id).ToList();
        string[] moved = [.. ids.OrderBy(id => order.IndexOf(id) is >= 0 and var at ? at : int.MaxValue)];
        if (view is ViewID.Upcoming && section.PlannedDay(Today) is { } day)
        {
            SetWhen(moved, new When.On(day));
            return;
        }
        FfiCommand command = (view, section) switch
        {
            // 今天只给一个邻居（K4）：分组的今天里，组内相邻的两行在今天的整体顺序里不一定相邻；
            // 「放在它前面 / 后面」在不分组时也一样。拖进别的领域、项目组只改今天的顺序，不改归属。
            (ViewID.Today, TaskSectionKind.Evening or TaskSectionKind.EveningGroup) =>
                new FfiCommand.Reorder(moved, new FfiOrderList.Evening(), before is null ? after : null, before),
            (ViewID.Today, TaskSectionKind.Plain or TaskSectionKind.Container) =>
                new FfiCommand.Reorder(moved, new FfiOrderList.Today(), before is null ? after : null, before),
            // 随时、某天按领域和项目分组（F1）：每组单独排序，从别的组拖进来就移到那个领域或项目。
            (ViewID.Anytime, TaskSectionKind.Plain) => new FfiCommand.Reorder(moved, new FfiOrderList.AnytimeGroup(null), after, before),
            (ViewID.Someday, TaskSectionKind.Plain) => new FfiCommand.Reorder(moved, new FfiOrderList.SomedayGroup(null), after, before),
            (ViewID.Anytime, TaskSectionKind.Container(var kind, var id, _)) =>
                new FfiCommand.Reorder(moved, new FfiOrderList.AnytimeGroup(OrderGroup(kind, id)), after, before),
            (ViewID.Someday, TaskSectionKind.Container(var kind, var id, _)) =>
                new FfiCommand.Reorder(moved, new FfiOrderList.SomedayGroup(OrderGroup(kind, id)), after, before),
            (ViewID.Project, TaskSectionKind.Heading(var id, _)) =>
                new FfiCommand.Reorder(moved, new FfiOrderList.Heading(id), after, before),
            // 从别的列表拖来的由核心改成这一天（N34），同一个撤销组。
            (ViewID.Tomorrow or ViewID.Day, TaskSectionKind.Plain) =>
                new FfiCommand.Reorder(moved, OrderList(view), Neighbour(after), Neighbour(before)),
            (_, TaskSectionKind.Plain) when view.AllowsManualOrder => new FfiCommand.Reorder(moved, OrderList(view), after, before),
            _ => throw StoreError.Invalid($"cannot reorder in {view}"),
        };
        Execute(command);
    }

    public void Move(IReadOnlyList<string> ids, MoveDestination destination)
    {
        if (destination.PlannedWhen(Today) is { } when)
        {
            SetWhen(ids, when);
            return;
        }
        Execute(destination switch
        {
            MoveDestination.Inbox => new FfiCommand.Move([.. ids], new FfiListTarget.Inbox()),
            MoveDestination.Trash => new FfiCommand.Delete([.. ids]),
            MoveDestination.Project(var id) => new FfiCommand.Move([.. ids], new FfiListTarget.Project(id)),
            MoveDestination.Area(var id) => new FfiCommand.Move([.. ids], new FfiListTarget.Area(id)),
            MoveDestination.Today or MoveDestination.Anytime or MoveDestination.Someday =>
                throw new InvalidOperationException($"{destination} has a planned date"),
        });
    }

    public void ArchiveCompleted() => Execute(new FfiCommand.LogCompleted());

    public ulong Subscribe(Action<StoreChange> listener)
    {
        var token = nextToken++;
        listeners.Add((token, listener));
        return token;
    }

    /// 订阅者个数：关掉多开的窗口后它要退订（M2 的测试）。
    public int ListenerCount => listeners.Count;

    public bool Unsubscribe(ulong token) => listeners.RemoveAll(l => l.Token == token) > 0;

    // 契约以外的核心命令

    /// `when` 不传就是「随时」。
    public string CreateProject(string title, string? area = null, When? when = null)
    {
        var id = Execute(new FfiCommand.CreateProject(title, "", area)).CreatedId ?? throw StoreError.Invalid("blank project title");
        if (when is not (null or When.Anytime)) SetWhen([id], when);
        return id;
    }

    public string CreateArea(string title) =>
        Execute(new FfiCommand.CreateArea(title)).CreatedId ?? throw StoreError.Invalid("blank area title");

    public string CreateHeading(string title, string project) =>
        Execute(new FfiCommand.CreateHeading(project, title)).CreatedId ?? throw StoreError.Invalid("blank heading title");

    /// 原地新建的分组标题（N4）：名字回车时才建，放在 `before` 前面（null 在最后），`ids` 移进去；一次撤销。
    public string CreateHeading(string title, string project, string? before, IReadOnlyList<string> ids) =>
        Execute(new FfiCommand.CreateHeadingAt(project, title, before, [.. ids])).CreatedId ?? throw StoreError.Invalid("blank heading title");

    /// 移到项目里的某个分组标题下（放在末尾）。
    public void MoveToHeading(IReadOnlyList<string> ids, string heading) =>
        Execute(new FfiCommand.Move([.. ids], new FfiListTarget.Heading(heading)));

    /// 截止日期 ±1 天 / ±1 周。
    public void ShiftDeadline(IReadOnlyList<string> ids, int days) => Execute(new FfiCommand.ShiftDeadline([.. ids], Step(days)));

    /// 一行的当前值（含版本号）。
    public TaskRow Task(string id) => Row(Wrap(() => core.Item(id)), Today);

    /// 选中行的当前值：预测行（`模板ID@期次`）没有对应的任务，核心用模板的内容和这一期的日子合成
    /// （提前天数、截止日、提醒都在核心算，N56）；模板的日子是它下一期的（改日期作用于那一期，N27），
    /// 核心只读它自己那条规则。
    public TaskRow TaskOrForecast(string id)
    {
        var row = Row(Wrap(() => core.ItemOrForecast(id)), Today);
        return row.RepeatBadge is RepeatBadge.Template && LocalDay.Parse(Wrap(() => core.NextAppear(id))) is { } next
            ? row with { When = new When.On(next) }
            : row;
    }

    /// 显示简介（N26）：创建、修改、完成或取消、归档、回收的时间，只读。
    public ItemInfo ItemInfo(string id)
    {
        var i = Wrap(() => core.ItemInfo(id));
        return new ItemInfo(i.Id, i.Title, Status(i.Status), Instant(i.CreatedAt), Instant(i.UpdatedAt))
        {
            IsProject = i.Kind == FfiItemKind.Project,
            IsNote = i.Kind == FfiItemKind.Note,
            ClosedAt = Instant(i.ClosedAt),
            LoggedAt = Instant(i.LoggedAt),
            TrashedAt = Instant(i.TrashedAt),
        };
    }

    public string CopyAsText(IReadOnlyList<string> ids, string deadlineLabel) => Wrap(() => core.CopyAsText([.. ids], deadlineLabel));

    public string CopyAsJson(IReadOnlyList<string> ids) => Wrap(() => core.CopyAsJson([.. ids]));

    /// 从垃圾箱放回。`target` 为 null 时回原归属；原归属不存在时抛 `restore_target_missing`（UX08）。
    public void Restore(IReadOnlyList<string> ids, RestoreTarget? target)
    {
        FfiListTarget? to = target switch
        {
            null => null,
            RestoreTarget.Inbox => new FfiListTarget.Inbox(),
            RestoreTarget.NoList => new FfiListTarget.NoList(),
            RestoreTarget.Project(var id) => new FfiListTarget.Project(id),
            RestoreTarget.Area(var id) => new FfiListTarget.Area(id),
        };
        Execute(new FfiCommand.Restore([.. ids], to));
    }

    /// 领域改名（L2）。
    public void RenameArea(string id, string title) => Execute(new FfiCommand.RenameArea(id, title));

    /// 侧边栏里拖动领域（N6）：项目跟着走。
    public void ReorderArea(string id, string? after, string? before) => Execute(new FfiCommand.ReorderArea(id, after, before));

    /// 侧边栏里拖动项目（N6）：换领域和排序是一个命令。
    public void ReorderProject(string id, string? area, string? after, string? before) =>
        Execute(new FfiCommand.ReorderProject(id, area, after, before));

    /// 删除领域（L2）：项目和任务进垃圾箱。先用 `DeletePreview([领域 ID])` 确认数量。
    public void DeleteArea(string id) => Execute(new FfiCommand.DeleteArea(id));

    /// 复制项目（L2，Things 的模板做法）：返回副本 ID。
    public string DuplicateProject(string id) =>
        Execute(new FfiCommand.DuplicateProject(id)).CreatedId ?? throw StoreError.Invalid("nothing duplicated");

    /// 复制（L2）：每项复制一份放在下面，带清单、备注、标签；返回第一份副本的 ID。
    public string? Duplicate(IReadOnlyList<string> ids) => Execute(new FfiCommand.Duplicate([.. ids])).CreatedId;

    /// 删除前的影响说明（UX07）：项目会连同子任务和分组标题一起进垃圾箱。
    public (int Items, int Headings) DeletePreview(IReadOnlyList<string> ids)
    {
        var p = Wrap(() => core.DeletePreview([.. ids]));
        return ((int)p.Items, (int)p.Headings);
    }

    public void Undo() => Execute(new FfiCommand.Undo());
    public void Redo() => Execute(new FfiCommand.Redo());

    public UndoHistory History
    {
        get
        {
            var h = core.History();
            return new UndoHistory(h.UndoLabel, h.RedoLabel);
        }
    }

    public void SetLogMode(LogMode mode) => Wrap(() => core.SetLogMode(LogModeInput(mode)));

    public LogMode LogMode() => LogModeOutput(Wrap(core.LogMode));

    public bool HasUnlogged() => Wrap(core.HasUnlogged);

    /// 设置 → 常规「在今天列表中分组」（K4）：偏好存在核心里，改了以后通知订阅者重查今天。
    public void SetGroupToday(bool on)
    {
        Wrap(() => core.SetGroupToday(on));
        // 偏好不是命令，核心不发通知：同一个 revision 投递一次今天，列表照常重查。
        Notify(new StoreChange(Revision, new HashSet<string>(), new HashSet<ViewID> { new ViewID.Today() }));
    }

    public bool GroupToday() => Wrap(core.GroupToday);

    /// DayClock（design.md §4.2）：启动、每分钟、唤醒、时区变化时由应用调用。
    public DayReport Notify(SystemEvent systemEvent)
    {
        var r = Wrap(() => core.NotifySystemEvent(SystemEventInput(systemEvent)));
        return new DayReport(LocalDay.Parse(r.Today) ?? Today, r.DayChanged)
        {
            Archived = r.Archived.ToValueList(),
            Snapshot = r.Snapshot is { } s ? Snapshot(s) : null,
            SnapshotError = r.SnapshotError,
            Generated = r.Generated.ToValueList(),
            ReconcileReminders = r.ReconcileReminders,
        };
    }

    /// 测试：只改时钟，不发 DayClock 事件。
    public void SetToday(LocalDay day) => Wrap(() => core.SetToday(day.ToString()));

    /// 测试：把时钟改到 `day` 再发一次 Tick（跨零点、唤醒后的效果）。
    public void Advance(LocalDay day)
    {
        SetToday(day);
        Notify(SystemEvent.Tick);
    }

    /// 已发布的快照，新的在前。
    public IReadOnlyList<SnapshotRecord> Snapshots() => [.. Wrap(core.Snapshots).Select(Snapshot).OrderByDescending(s => s.CreatedAt)];

    /// 立即做一份每日快照。
    public SnapshotRecord SnapshotNow() => Snapshot(Wrap(core.Snapshot));

    /// 用快照替换当前库。成功后全部视图重载，撤销栈清空。
    public void Restore(SnapshotRecord snapshot) => Wrap(() => core.Restore(snapshot.Path));

    // 重复（C1，requirements §2.4）

    /// 设置重复：任务或项目变成模板。今天就有的期次随命令一起生成。
    public void SetRepeat(string id, RepeatSetting setting) => Execute(new FfiCommand.SetRepeat(id, Spec(setting)));

    /// 改规则（模板或副本均可），只影响未生成的期次。不能批量（§2.4）。
    public void EditRepeat(string id, RepeatSetting setting) => Execute(new FfiCommand.EditRepeat(id, Spec(setting)));

    public void PauseRepeat(IReadOnlyList<string> ids) => Execute(new FfiCommand.PauseRepeat([.. ids]));

    /// 恢复。`next`：完成后模式取消后暂停的，恢复时选的下一日（默认今天）。
    public void ResumeRepeat(IReadOnlyList<string> ids, LocalDay? next = null) =>
        Execute(new FfiCommand.ResumeRepeat([.. ids], next?.ToString()));

    /// 停止：模板转普通项，保留已有副本。
    public void StopRepeat(IReadOnlyList<string> ids) => Execute(new FfiCommand.StopRepeat([.. ids]));

    /// 创建下一份，返回副本 ID。
    public string CreateNextOccurrence(string id) =>
        Execute(new FfiCommand.CreateNextOccurrence(id)).CreatedId ?? throw StoreError.Invalid("no next occurrence");

    /// 跳过期次 `day`（期次键，不是出现日）。
    public void SkipOccurrence(string id, LocalDay day) => Execute(new FfiCommand.SkipOccurrence(id, day.ToString()));

    /// 提前完成期次 `day`：按期次键取出或建副本并完成，返回副本 ID。
    public string? CompleteOccurrence(string id, LocalDay day) => Execute(new FfiCommand.CompleteOccurrence(id, day.ToString())).CreatedId;

    /// 改日期前要不要问「仅此一次 / 更新规则」（N27）；null 直接改。只读。
    public RescheduleQuestion? RescheduleQuestion(IReadOnlyList<string> ids, RedateTarget to) =>
        Wrap(() => core.RescheduleQuestion([.. ids], RescheduleTo(to))) is { } q
        && LocalDay.Parse(q.From) is { } from && LocalDay.Parse(q.To) is { } day && LocalDay.Parse(q.OccurrenceAfter) is { } after
            ? new RescheduleQuestion(q.TemplateId, q.Title, from, day, after)
            : null;

    /// 改日期。预测行、模板先落实那一期的副本（仅此一次），返回新副本的 ID。一个撤销组。
    public string? Redate(IReadOnlyList<string> ids, RedateTarget to) => Execute(to switch
    {
        RedateTarget.When(var when) => SetWhenCommand([.. ids], when, Today),
        RedateTarget.Step(var days) => new FfiCommand.ShiftWhen([.. ids], Step(days)),
        RedateTarget.Text(var text) => new FfiCommand.JumpStart([.. ids], text),
    }).CreatedId;

    /// 更新规则（N27）：那一期挪过去，以后的都跟着走；选中的其他项照常改日期。一个撤销组。
    /// 挪到今天时当场生成，返回那一份的 ID。
    public string? UpdateRule(IReadOnlyList<string> ids, RedateTarget to) =>
        Execute(new FfiCommand.RescheduleRule([.. ids], RescheduleTo(to))).CreatedId;

    /// 模板或副本的规则；普通项抛 `not_found`。
    public RepeatRuleInfo RepeatRule(string id)
    {
        var r = Wrap(() => core.RepeatRule(id));
        return new RepeatRuleInfo(
            r.Id, r.TemplateId, RepeatStateOutput(r.State),
            new RepeatSetting(RepeatModeOutput(r.Mode), r.Rrule, LocalDay.Parse(r.AnchorDate), (int?)r.LeadDays, r.ReminderTime),
            LocalDay.Parse(r.UntilDate), (int?)r.RemainingCount, LocalDay.Parse(r.NextDate));
    }

    /// 一个模板（或副本所属模板）已生成的副本，按期次。
    public IReadOnlyList<TaskRow> RepeatCopies(string id)
    {
        var rule = RepeatRule(id);
        return Rows(Wrap(() => core.RepeatCopies(rule.Id)));
    }

    /// 「重复任务」列表：未回收的模板。
    public IReadOnlyList<TaskRow> RepeatTemplates() => Rows(Wrap(core.RepeatTemplates));

    /// RepeatPicker 实时预览：固定日程最多 4 次；完成后模式一次（今天完成 → 下次）。
    public IReadOnlyList<RepeatPreviewItem> RepeatPreview(RepeatSetting setting)
    {
        List<RepeatPreviewItem> items = [];
        foreach (var p in Wrap(() => core.RepeatPreview(Spec(setting))))
            if (LocalDay.Parse(p.OccurrenceDate) is { } occurrence && LocalDay.Parse(p.Appear) is { } appear)
                items.Add(new RepeatPreviewItem(occurrence, appear, LocalDay.Parse(p.Deadline)));
        return items;
    }

    /// 提醒排期（C4）：出现日在 `[from, to]` 内、尚未生成也未跳过的期次。
    public IReadOnlyList<RepeatOccurrence> Occurrences(LocalDay from, LocalDay to)
    {
        List<RepeatOccurrence> items = [];
        foreach (var o in Wrap(() => core.OccurrencesBetween(from.ToString(), to.ToString())))
            if (LocalDay.Parse(o.OccurrenceDate) is { } key && LocalDay.Parse(o.Appear) is { } appear)
                items.Add(new RepeatOccurrence(o.RuleId, o.TemplateId, o.Title, key, appear, LocalDay.Parse(o.Deadline), o.ReminderTime));
        return items;
    }

    // 变更投递

    private void Deliver(FfiChange change)
    {
        Revision = Math.Max(Revision, change.Revision);
        // 扇出规则在核心里（N59：ChangeSet::derived）：「重复」「明天」「所有项目」没有自己的视图键，
        // 计划视图变动要带上前两个，项目/领域列表变动要带上第三个。这里只把三类键映射成 ViewID。
        Notify(new StoreChange(change.Revision, change.Ids.ToHashSet(),
            change.Views.Select(SystemView).Concat(change.Lists.Select(ListView)).Concat(change.Derived.Select(DerivedView)).ToHashSet()));
    }

    /// 订阅者可以在通知里订阅、退订：发给这一刻的那些。
    private void Notify(StoreChange change)
    {
        foreach (var (_, listener) in listeners.ToArray()) listener(change);
    }

    /// 核心的回调可能在任意线程到达：主线程上直接投递（命令返回前侧边栏和列表就已刷新），其他线程切回主线程。
    /// 核心一直拿着这个对象，所以它不能反过来拿着数据源。
    private sealed class ListenerBridge(CoreTaskStore owner, IMainThread main) : ChangeListener
    {
        private readonly WeakReference<CoreTaskStore> owner = new(owner);

        public void OnChange(FfiChange change)
        {
            if (main.IsCurrent) Deliver(change);
            else main.Post(() => Deliver(change));
        }

        private void Deliver(FfiChange change)
        {
            if (owner.TryGetTarget(out var store)) store.Deliver(change);
        }
    }

    // 共用

    private FfiOutcome Execute(FfiCommand command) => Wrap(() => core.Execute(command, []));

    private string Title(ViewID view) => view switch
    {
        ViewID.Tag(var id) => Tags().FirstOrDefault(t => t.Id == id)?.Title ?? "",
        // 列表标题：项目取它自己那一行，领域从侧边栏里找。
        ViewID.Area(var id) => Sidebar().Areas.FirstOrDefault(a => a.Id == id)?.Title ?? "",
        ViewID.Project(var id) => ItemTitle(id),
        ViewID.Heading(var id) => ItemTitle(id),
        _ => "",
    };

    private string ItemTitle(string id)
    {
        try
        {
            return Wrap(() => core.Item(id)).Title;
        }
        catch (StoreError)
        {
            return "";
        }
    }

    /// 预测行的 ID 是 `模板ID@期次`（核心约定）。
    public static (string Template, LocalDay Day)? ForecastKey(string id)
    {
        var at = id.LastIndexOf('@');
        return at >= 0 && LocalDay.Parse(id[(at + 1)..]) is { } day ? (id[..at], day) : null;
    }

    /// 核心的错误 → StoreError（同形）。
    private static T Wrap<T>(Func<T> body)
    {
        try
        {
            return body();
        }
        catch (FfiException.Failed e)
        {
            throw new StoreError(e.code, e.message, e.retryable);
        }
    }

    private static void Wrap(Action body) => Wrap(() =>
    {
        body();
        return true;
    });
}
