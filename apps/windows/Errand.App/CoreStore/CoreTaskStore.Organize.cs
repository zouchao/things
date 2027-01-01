// 组织与搜索（T15、T16、T20、T21、T07、T26d、requirements §2.3 末尾）。只做类型转换，规则全在核心的 organize.rs / search。
// 移植自 apps/macos/Sources/ErrandCoreStore/CoreTaskStore+Organize.swift。
using Errand.App.Store;
using Errand.Core;

namespace Errand.App.CoreStore;

public sealed partial class CoreTaskStore
{
    // 清单（T15）

    public IReadOnlyList<ChecklistItem> Checklist(string item) =>
        [.. Wrap(() => core.Checklist(item)).Select(c => new ChecklistItem(c.Id, c.Title, c.Done))];

    /// 新增一项或多项（粘贴多行是一个撤销组）；`after` 为 null 放到末尾。返回第一项的 ID。
    public string? AddChecklist(string item, IReadOnlyList<string> titles, string? after) =>
        Execute(new FfiCommand.AddChecklist(item, after, [.. titles])).CreatedId;

    public void RenameChecklist(string id, string title) => Execute(new FfiCommand.EditChecklist(id, title));
    public void ToggleChecklist(string id) => Execute(new FfiCommand.ToggleChecklist(id));
    public void DeleteChecklist(string id) => Execute(new FfiCommand.DeleteChecklist(id));
    public void MoveChecklist(string id, string? after, string? before) => Execute(new FfiCommand.ReorderChecklist(id, after, before));

    IReadOnlyList<string>? IListOrganizing.ChecklistLines(string text, PasteTarget target) => ChecklistLines(text, target);

    /// 粘贴列表变成清单（ui-design.md §5.19）；null 表示照常粘贴文本。可在后台线程调用。
    public static IReadOnlyList<string>? ChecklistLines(string text, PasteTarget target)
    {
        try
        {
            return Wrap(() => ErrandFfiMethods.ChecklistLinesFromPaste(text, PasteTargetInput(target)));
        }
        catch (StoreError)
        {
            return null;
        }
    }

    // 标签（T16）

    public IReadOnlyList<TagInfo> Tags() => [.. Wrap(core.Tags).Select(t => new TagInfo(t.Id, t.Title, t.ParentId, t.Shortcut))];

    public string CreateTag(string title, string? parent = null) =>
        Execute(new FfiCommand.CreateTag(title, parent)).CreatedId ?? throw StoreError.Invalid("tag was not created");

    /// 新库的默认标签（G2）：每个库只建一次，用户删掉后不再出现。`names` 用界面语言。返回新建的个数。
    public int SeedDefaultTags(IReadOnlyList<string> names) => Wrap(() => core.SeedDefaultTags([.. names])).Length;

    /// 新建标签并加到这些项上，一个撤销组（G2，标签编辑器里输入新名字回车）。返回标签 ID。
    public string CreateTag(string title, IReadOnlyList<string> ids) =>
        Execute(new FfiCommand.CreateTagOn(title, [.. ids])).CreatedId ?? throw StoreError.Invalid("tag was not created");

    public void RenameTag(string id, string title) => Execute(new FfiCommand.RenameTag(id, title));
    public void SetTagParent(string id, string? parent) => Execute(new FfiCommand.SetTagParent(id, parent));
    public void SetTagShortcut(string id, string? shortcut) => Execute(new FfiCommand.SetTagShortcut(id, shortcut));
    public void DeleteTag(string id) => Execute(new FfiCommand.DeleteTag(id));

    /// 多选加减标签（UX09）：只改列出的标签，一个撤销组，任一失败整组回滚。
    public void EditTags(IReadOnlyList<string> ids, IReadOnlyList<string> add, IReadOnlyList<string> remove) =>
        Execute(new FfiCommand.SetTags([.. ids], [.. add], [.. remove]));

    /// Alt + 标签快捷键。
    public void ToggleTag(string tag, IReadOnlyList<string> ids) => Execute(new FfiCommand.ToggleTag([.. ids], tag));

    public IReadOnlyList<TagState> TagStates(IReadOnlyList<string> ids) =>
        [.. Wrap(() => core.TagStates([.. ids])).Select(t => new TagState(t.TagId, t.Mixed))];

    // 分组标题（T07、design.md §4.9）

    public IReadOnlyList<HeadingInfo> Headings(string project) =>
        [.. Wrap(() => core.Headings(project)).Select(h => new HeadingInfo(h.Id, h.ProjectId, h.Title, h.Archived, (int)h.Open, (int)h.Total, h.Version))];

    /// 整组拖动：只改分组标题的顺序，组内任务不变。
    public void MoveHeading(string id, string? after, string? before) => Execute(new FfiCommand.ReorderHeading(id, after, before));

    public void RenameHeading(string id, string title) => Execute(new FfiCommand.RenameHeading(id, title));

    /// 分组里还有未关闭任务时必须给 `remaining`。
    public void ArchiveHeading(string id, RemainingChoice? remaining) => Execute(new FfiCommand.ArchiveHeading(id, RemainingInput(remaining)));

    public void RestoreHeading(string id) => Execute(new FfiCommand.RestoreHeading(id));

    /// 转换为项目（保留所属领域），返回新项目 ID。
    public string ConvertHeading(string id) =>
        Execute(new FfiCommand.ConvertHeading(id)).CreatedId ?? throw StoreError.Invalid("not converted");

    /// 分组 ··· 菜单的「移动」：分组连同任务移到另一个项目末尾，返回分组的新 ID。
    public string MoveHeadingToProject(string id, string project) =>
        Execute(new FfiCommand.MoveHeading(id, project)).CreatedId ?? throw StoreError.Invalid("heading did not move");

    /// 任务转换为项目（N12）：同一个 ID 变成项目，清单项按顺序变成里面的任务（勾过的已完成）。
    /// 几个一起转（N33）也是一个撤销组；有一个不能转就都不转。
    public void ConvertToProjects(IReadOnlyList<string> ids) => Execute(new FfiCommand.ConvertTodo([.. ids]));

    /// 任务转换为笔记（N31）：同一个 ID，清单写进备注，截止日期和提醒清掉，一个撤销组。
    public void ConvertToNote(IReadOnlyList<string> ids) => Execute(new FfiCommand.ConvertToNote([.. ids]));

    /// 笔记转换为任务。
    public void ConvertToTodo(IReadOnlyList<string> ids) => Execute(new FfiCommand.ConvertToTodo([.. ids]));

    // 关闭项目（requirements §2.3 末尾）

    /// 关闭这些项会留下的未关闭子项合计；批量时只问一次。
    public int OpenChildren(IReadOnlyList<string> ids) => (int)Wrap(() => core.OpenChildren([.. ids]));

    /// 完成或取消，带上剩余子项的处理；整个关闭是一个撤销组。
    public void Close(IReadOnlyList<string> ids, ItemStatus status, RemainingChoice? remaining) =>
        Execute(new FfiCommand.Close([.. ids], StatusInput(status), RemainingInput(remaining)));

    private static FfiRemaining? RemainingInput(RemainingChoice? choice) => choice is { } c ? RemainingInput(c) : null;

    // 垃圾箱（T21）

    public (int Items, int Headings) EmptyTrashPreview()
    {
        var p = Wrap(core.EmptyTrashPreview);
        return ((int)p.Items, (int)p.Headings);
    }

    /// 永久删除。界面先确认（不可撤销的提示由界面给出）。
    public void EmptyTrash() => Execute(new FfiCommand.EmptyTrash());

    // 列表页（T16 筛选、T26d 隐藏以后的项）

    public ListPage Page(ViewID view, ListFilter filter)
    {
        // 「重复」「所有项目」不是核心的页面键：标签筛选不适用，直接用它们自己的查询。
        if (view is ViewID.Repeating or ViewID.AllProjects) return new ListPage(Query(view));
        var p = Wrap(() => core.ListPage(PageKey(view), [.. filter.Tags], filter.HideLater));
        return new ListPage(new ViewResult(view, Title(view), Sections(p.Sections)))
        {
            Tags = p.Tags.ToValueList(),
            HiddenLater = (int)p.HiddenLater,
        };
    }

    public bool HideLater() => Wrap(core.HideLater);
    public void SetHideLater(bool hide) => Wrap(() => core.SetHideLater(hide));

    // 搜索（T20、T20b）

    /// 快速查找：活动标题，领域、项目、分组标题、标签、最多 8 条任务。可在后台线程调用。
    public IReadOnlyList<SearchResult> Search(string query) =>
        [.. Wrap(() => core.Search(query, FfiSearchScope.QuickFind)).Select(Result)];

    /// 继续搜索：标题、备注、清单、标签名和日志，不含垃圾箱。可在后台线程调用。
    public IReadOnlyList<SearchResult> FullSearch(string query) =>
        [.. Wrap(() => core.Search(query, FfiSearchScope.Full)).Select(Result)];

    /// 继续搜索的结果页（K4）：筛选条里的标签（含从领域、项目继承的）和按 `tags` 交集筛过的结果（N44）。
    public (IReadOnlyList<string> Tags, IReadOnlyList<SearchResult> Results) SearchPage(string query, IReadOnlyList<string> tags)
    {
        var page = Wrap(() => core.SearchPage(query, FfiSearchScope.Full, [.. tags]));
        return (page.Tags, [.. page.Hits.Select(Result)]);
    }

    private static SearchResult Result(FfiSearchHit h) => new(h.Id, SearchKind(h.Kind), h.Title)
    {
        IsDone = h.Status != FfiStatus.Open,
        InTitle = h.InTitle,
        ProjectId = h.ProjectId,
        IsLogged = h.Logged,
        TitleRanges = Ranges(h.TitleRanges),
        Snippet = h.Snippet,
        SnippetRanges = Ranges(h.SnippetRanges),
    };

    private static ValueList<TextRange> Ranges(FfiTextRange[] ranges) => ranges.Select(r => new TextRange((int)r.Start, (int)r.Len)).ToValueList();

    // 移动菜单（I2）

    /// 收件箱、无项目、领域、项目、分组标题：一个 `todo.move`。新建项目：`project.create` 带 `ids`，
    /// 建项目和移进去是同一个撤销组，返回项目 ID。
    public string? Move(IReadOnlyList<string> ids, MoveTarget target)
    {
        if (target is MoveTarget.NewProject(var title))
            return Execute(new FfiCommand.CreateProjectWith(title, [.. ids])).CreatedId ?? throw StoreError.Invalid("blank project title");
        Execute(new FfiCommand.Move([.. ids], target switch
        {
            MoveTarget.Inbox => new FfiListTarget.Inbox(),
            MoveTarget.NoProject => new FfiListTarget.NoList(),
            MoveTarget.Area(var id) => new FfiListTarget.Area(id),
            MoveTarget.Project(var id) => new FfiListTarget.Project(id),
            MoveTarget.Heading(var id, _) => new FfiListTarget.Heading(id),
            MoveTarget.NewProject => throw new InvalidOperationException("handled above"),
        }));
        return null;
    }
}
