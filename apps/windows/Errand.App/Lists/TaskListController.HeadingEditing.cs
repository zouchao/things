// N4：分组标题原地起名、改名（Things：新建的分组标题就在列表里，占位「New Heading」，直接打字）。
// - 新建：模型里放一行占位的分组标题（TaskListModel.InsertPendingHeading），在这一行里输入；回车才经
//   CreateHeading 写进库（一次撤销），空名字回车或 Esc 去掉这一行，什么都不写。
// - 改名：双击分组标题、··· 的「重命名」，在那一行里改；空名字、Esc 保留原名。
// 移植自 apps/macos/Sources/ErrandList/TaskListHeadingEditing.swift。
using Errand.App.Platform;
using Errand.App.Store;

namespace Errand.App.Lists;

/// 正在编辑的分组标题。`Id`：那一行的分组 ID；`Original`：原名，新建的（还没入库）为 null。`Text`：输入框里的字。
public sealed record HeadingEditing(string Id, string? Original, string Text);

public sealed partial class TaskListController
{
    /// 正在原地起名、改名的分组标题：控件每次重画时按它还原输入框。
    public HeadingEditing? HeadingEditing { get; private set; }

    /// 在选中的最后一项下面（没有选中时在最后）新建；`withSelection`：选中的任务放进新分组。
    public void BeginNewHeading(bool withSelection = false)
    {
        if (CurrentView is not ViewID.Project || store is not IHeadingCreating) return;
        var selection = Selection;
        if (withSelection && selection.Count == 0) return;
        FinishHeadingEditing(commit: true);
        Apply(model.InsertPendingHeading(selection.LastOrDefault(), withSelection ? selection : null));
        BeginHeadingEditing(new HeadingEditing(TaskListModel.PendingHeadingId, null, ""));
    }

    /// 双击分组标题、··· 的「重命名」：在那一行里改名，全选原名。
    public void BeginRenamingHeading(string id)
    {
        if (id == TaskListModel.PendingHeadingId || !model.Rows.Any(r => r.HeadingId == id)) return;
        FinishHeadingEditing(commit: true);
        if (model.Rows.FirstOrDefault(r => r.HeadingId == id) is { } row) BeginHeadingEditing(new HeadingEditing(id, row.Title, row.Title));
    }

    private void BeginHeadingEditing(HeadingEditing editing)
    {
        HeadingEditing = editing;
        ModelRearranged();
        ScrollToHeading(editing.Id);
    }

    /// 输入框里打了字。
    public void EditHeading(string text)
    {
        if (HeadingEditing is { } editing) HeadingEditing = editing with { Text = text };
    }

    /// 回车、离开：提交；Esc：放弃。新建时空名字等于放弃；改名时空名字保留原名。
    public void FinishHeadingEditing(bool commit)
    {
        if (HeadingEditing is not var (id, original, text)) return;
        HeadingEditing = null;
        var title = text.TrimmedWithNewlines();
        var pending = model.PendingHeading;
        if (original is null) model.RemovePendingHeading();
        ModelRearranged();
        if (!commit || title.Length == 0 || title == original) return;
        // 失败时也重查一次，任务回到原来的分组。
        if (original is not null) Run(() => Organizer?.RenameHeading(id, title));
        else if (pending is not null && CurrentView is ViewID.Project(var project) && store is IHeadingCreating creator)
            Run(() => creator.CreateHeading(title, project, pending.Before, pending.Moving));
        Refresh();
    }

    /// 改完模型里的行：重画、还原选择。
    private void ModelRearranged()
    {
        SyncCardChecklist();
        View?.Reload();
        OnSelectionChange?.Invoke();
    }
}
