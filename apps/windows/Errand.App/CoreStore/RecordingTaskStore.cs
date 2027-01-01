// 测试用的包装：把调用原样交给真实核心，同时记下每次 `Edit`。列表测试用它断言
// "切列表、多选时卡片里的修改只提交一次、只提交到原任务"（UX02）。
// 移植自 apps/macos/Sources/ErrandCoreStore/RecordingTaskStore.swift。
using Errand.App.Store;

namespace Errand.App.CoreStore;

public sealed class RecordingTaskStore(CoreTaskStore inner) :
    ITaskStore, IListOrganizing, IHeadingCreating, INoteCreating, ITargetMoving, ITaskReading, ISidebarOrdering,
    IRevisionReporting, ITagEditing, IDateEntering, IDisposable
{
    public sealed record EditRecord(string Id, string? Title, string? Notes);

    private readonly List<EditRecord> edits = [];

    public CoreTaskStore Inner { get; } = inner;

    /// 成功提交的 `Edit` 调用。
    public IReadOnlyList<EditRecord> Edits => edits;

    /// 已提交的命令数：核心每提交一个命令 revision 加一。
    public ulong CommandCount => Inner.Revision;

    public static RecordingTaskStore InMemory(LocalDay today, IMainThread? main = null) => new(CoreTaskStore.InMemory(today, main));

    public void Dispose() => Inner.Dispose();

    public LocalDay Today => Inner.Today;
    public ulong Revision => Inner.Revision;
    public ViewResult Query(ViewID view) => Inner.Query(view);
    public SidebarSnapshot Sidebar() => Inner.Sidebar();
    public string Create(string title, string notes, ViewID view, string? after) => Inner.Create(title, notes, view, after);
    public string CreateNote(string title, string notes, ViewID view, string? after) => Inner.CreateNote(title, notes, view, after);

    public void Edit(string id, string? title, string? notes)
    {
        Inner.Edit(id, title, notes);
        edits.Add(new EditRecord(id, title, notes));
    }

    public void SetStatus(IReadOnlyList<string> ids, ItemStatus status) => Inner.SetStatus(ids, status);
    public void SetWhen(IReadOnlyList<string> ids, When when) => Inner.SetWhen(ids, when);
    public void SetDeadline(IReadOnlyList<string> ids, LocalDay? deadline) => Inner.SetDeadline(ids, deadline);
    public void Move(IReadOnlyList<string> ids, ViewID view, TaskSectionKind section, string? after, string? before) =>
        Inner.Move(ids, view, section, after, before);
    public void Move(IReadOnlyList<string> ids, MoveDestination destination) => Inner.Move(ids, destination);
    public string? Move(IReadOnlyList<string> ids, MoveTarget target) => Inner.Move(ids, target);
    public void ArchiveCompleted() => Inner.ArchiveCompleted();
    public ulong Subscribe(Action<StoreChange> listener) => Inner.Subscribe(listener);
    public bool Unsubscribe(ulong token) => Inner.Unsubscribe(token);

    public TaskRow Task(string id) => Inner.Task(id);
    public string CreateProject(string title, string? area = null, When? when = null) => Inner.CreateProject(title, area, when);
    public string CreateArea(string title) => Inner.CreateArea(title);
    public string CreateHeading(string title, string project) => Inner.CreateHeading(title, project);
    public string CreateHeading(string title, string project, string? before, IReadOnlyList<string> ids) =>
        Inner.CreateHeading(title, project, before, ids);

    public ListPage Page(ViewID view, ListFilter filter) => Inner.Page(view, filter);
    public bool HideLater() => Inner.HideLater();
    public void SetHideLater(bool hide) => Inner.SetHideLater(hide);
    public IReadOnlyList<TagInfo> Tags() => Inner.Tags();
    public IReadOnlyList<ChecklistItem> Checklist(string item) => Inner.Checklist(item);
    public string? AddChecklist(string item, IReadOnlyList<string> titles, string? after) => Inner.AddChecklist(item, titles, after);
    public void RenameChecklist(string id, string title) => Inner.RenameChecklist(id, title);
    public void ToggleChecklist(string id) => Inner.ToggleChecklist(id);
    public void DeleteChecklist(string id) => Inner.DeleteChecklist(id);
    public void MoveChecklist(string id, string? after, string? before) => Inner.MoveChecklist(id, after, before);
    public IReadOnlyList<HeadingInfo> Headings(string project) => Inner.Headings(project);
    public void MoveHeading(string id, string? after, string? before) => Inner.MoveHeading(id, after, before);
    public void RenameHeading(string id, string title) => Inner.RenameHeading(id, title);
    public void ArchiveHeading(string id, RemainingChoice? remaining) => Inner.ArchiveHeading(id, remaining);
    public void RestoreHeading(string id) => Inner.RestoreHeading(id);
    public string ConvertHeading(string id) => Inner.ConvertHeading(id);
    public IReadOnlyList<string>? ChecklistLines(string text, PasteTarget target) => CoreTaskStore.ChecklistLines(text, target);

    public void EditTags(IReadOnlyList<string> ids, IReadOnlyList<string> add, IReadOnlyList<string> remove) => Inner.EditTags(ids, add, remove);
    public string CreateTag(string title, IReadOnlyList<string> ids) => Inner.CreateTag(title, ids);
    public IReadOnlyList<DateCandidate> DateCandidates(string text, bool deadline) => Inner.DateCandidates(text, deadline);
    public void ReorderArea(string id, string? after, string? before) => Inner.ReorderArea(id, after, before);
    public void ReorderProject(string id, string? area, string? after, string? before) => Inner.ReorderProject(id, area, after, before);
}
