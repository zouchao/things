// 列表界面与数据源之间的契约（design.md §2：核心是唯一的数据来源，界面只缓存视图结果，收到变更通知后重查受影响的视图）。
// 移植自 apps/macos/Sources/ErrandStore/TaskStore.swift。CoreTaskStore 实现下面全部接口。
//
// 约定：
// - 所有方法在主线程调用；命令成功提交后才通知订阅者，失败不通知、不留部分结果。失败抛 StoreError。
// - 批量方法是一个命令、一个撤销组；任一 ID 不存在则整组失败。
// - 排序只传相邻行 ID，界面不计算排序值（design.md §3）。
namespace Errand.App.Store;

public interface ITaskStore
{
    /// 当前本地日。跨零点、唤醒后由核心推进，并对受影响的视图发出变更通知。
    LocalDay Today { get; }

    /// 一个列表的行与分组，按显示顺序。
    ViewResult Query(ViewID view);
    /// 侧边栏：计数、领域与项目树。
    SidebarSnapshot Sidebar();

    /// 在 `view` 里新建任务，属性取该列表的默认值；`after` 为选中行时插在它下面。返回新 ID。
    string Create(string title, string notes, ViewID view, string? after);
    /// 改标题或备注；传 null 的字段不变。
    void Edit(string id, string? title, string? notes);
    /// 完成、取消或重开（T03、§2.3）。
    void SetStatus(IReadOnlyList<string> ids, ItemStatus status);
    void SetWhen(IReadOnlyList<string> ids, When when);
    void SetDeadline(IReadOnlyList<string> ids, LocalDay? deadline);
    /// 在 `view` 内排序，或放进同一视图的另一个分组（今晚、计划中的某天或某月）。
    /// `after` / `before` 是放下后紧挨着的行；都为 null 表示放进分组末尾。
    void Move(IReadOnlyList<string> ids, ViewID view, TaskSectionKind section, string? after, string? before);
    /// 移动到另一个列表：拖到侧边栏、移动弹窗（T08、T26b）。删除即移到垃圾箱。
    void Move(IReadOnlyList<string> ids, MoveDestination destination);
    /// 把已关闭未归档的项移入日志，重复执行无副作用。
    void ArchiveCompleted();

    /// 订阅变更通知，返回令牌。
    ulong Subscribe(Action<StoreChange> listener);
    /// 取消订阅；令牌不存在时返回 false。
    bool Unsubscribe(ulong token);
}

public static class TaskStoreExtensions
{
    /// 删除 = 移到垃圾箱（T21）。
    public static void Delete(this ITaskStore store, IReadOnlyList<string> ids) => store.Move(ids, new MoveDestination.Trash());
}

/// 列表需要的 C3 组织能力（T15、T16、T07、T26d）。
public interface IListOrganizing
{
    ListPage Page(ViewID view, ListFilter filter);
    bool HideLater();
    /// 「隐藏以后的项」的全局偏好（项目、领域共用）。
    void SetHideLater(bool hide);
    IReadOnlyList<TagInfo> Tags();
    IReadOnlyList<ChecklistItem> Checklist(string item);
    string? AddChecklist(string item, IReadOnlyList<string> titles, string? after);
    void RenameChecklist(string id, string title);
    void ToggleChecklist(string id);
    void DeleteChecklist(string id);
    void MoveChecklist(string id, string? after, string? before);
    IReadOnlyList<HeadingInfo> Headings(string project);
    void MoveHeading(string id, string? after, string? before);
    void RenameHeading(string id, string title);
    void ArchiveHeading(string id, RemainingChoice? remaining);
    void RestoreHeading(string id);
    string ConvertHeading(string id);
    /// 粘贴列表变成清单的解析（核心规则，ui-design §5.19）；null 表示照常粘贴文本。
    IReadOnlyList<string>? ChecklistLines(string text, PasteTarget target);
}

/// 「拷贝为」的文字（N30）：格式在核心里定，各平台一样。`ids` 可以是计划里的预测行。
public interface IItemCopying
{
    /// 每项一段纯文本，段与段之间空一行；`deadlineLabel` 写在截止日期前面，例如「截止日期：」。
    string CopyAsText(IReadOnlyList<string> ids, string deadlineLabel);
    /// 一个 JSON 数组，每项一个对象，字段是 Things URL scheme 的那一套。
    string CopyAsJson(IReadOnlyList<string> ids);
}

/// 分组标题入库：名字回车时一次写进库（放在 `before` 前面，把 `ids` 移进去）。N4 的原地新建。
public interface IHeadingCreating
{
    string CreateHeading(string title, string project, string? before, IReadOnlyList<string> ids);
}

/// 列表里的笔记（N31）：新建，参数同 `ITaskStore.Create`。
public interface INoteCreating
{
    string CreateNote(string title, string notes, ViewID view, string? after);
}

/// 移动菜单的目标（I2）：无项目、分组标题、新建项目也在这里，各是一个命令、一个撤销组。
public interface ITargetMoving
{
    /// 返回新建的项目 ID（`MoveTarget.NewProject`）；别的目标返回 null。
    string? Move(IReadOnlyList<string> ids, MoveTarget target);
}

/// 按 ID 读一项的当前值（N3：别的窗口拖来的任务不在这个列表的查询结果里）。
public interface ITaskReading
{
    TaskRow Task(string id);
}

/// 侧边栏里拖动排序（N6）。`after` / `before` 是放下处上下相邻的领域或项目（同一组），
/// 都为 null 放到这一组最后。项目换领域（`area` 为 null 是不属于领域）在同一个命令里，一次撤销。
public interface ISidebarOrdering
{
    void ReorderArea(string id, string? after, string? before);
    void ReorderProject(string id, string? area, string? after, string? before);
}

/// 已提交命令的 revision：列表据此判断一次询问之后到底有没有写入。
public interface IRevisionReporting
{
    ulong Revision { get; }
}

/// 提醒（T17）：Jump Start 的提醒走 Jump Start 命令；「移除提醒」命令用它。
public interface IReminderEditing
{
    /// 批量设置 `HH:MM`；没有 When 日期的项同时安排到今天（ui-design §5.8）。一个撤销组。
    void SetReminder(IReadOnlyList<string> ids, string time);
    void ClearReminder(IReadOnlyList<string> ids);
}

/// 模板卡片的规则行（I4）：规则、已生成的副本。
public interface IRepeatReading
{
    RepeatRuleInfo RepeatRule(string id);
    /// 一条规则已生成的副本（含已关闭的），按期次。
    IReadOnlyList<TaskRow> RepeatCopies(string id);
}

/// 设置里的「移入日志」（§2.3）：立即移入时，勾上的行稍等再离开列表（L4）。
public interface ILogModeReading
{
    LogMode LogMode();
    /// 有没有已关闭、还等在列表里没入日志的项：日志上面的按钮只在这时出现（N39）。
    bool HasUnlogged();
}

/// 卡片里的标签输入框（H3）：加一个已有的标签、新建并加上（一个撤销组）、去掉一个。
public interface ITagEditing
{
    /// 只改列出的标签，一个撤销组。
    void EditTags(IReadOnlyList<string> ids, IReadOnlyList<string> add, IReadOnlyList<string> remove);
    /// 新建标签并加到这些项上，一个撤销组（G2）。返回标签 ID。
    string CreateTag(string title, IReadOnlyList<string> ids);
}

/// 候选是哪一种写法（Swift 的 DateCandidate.Label）。
public closed record CandidateLabel
{
    public sealed record Today : CandidateLabel;
    public sealed record Tomorrow : CandidateLabel;
    public sealed record Evening : CandidateLabel;
    public sealed record Someday : CandidateLabel;
    public sealed record Anytime : CandidateLabel;
    public sealed record Date : CandidateLabel;
    /// 「10 周后」：`Unit` 是 day / week / month / year。
    public sealed record Offset(int Count, string Unit) : CandidateLabel;
}

/// When / 截止日输入框的一个候选（I3），来自核心的 parse_date_candidates。
/// <param name="When">计划日期：`On`、`Someday`、`Anytime`。</param>
/// <param name="Time">`HH:MM`：When 模式下的提醒。</param>
/// <param name="Label">写法。</param>
/// <param name="Text">交给 Jump Start 的规范写法：应用这个候选是一条命令、一次撤销。</param>
/// <param name="TimeIgnored">截止日模式里输入带了时间、被丢掉了。</param>
public sealed record DateCandidate(When When, string? Time, CandidateLabel Label, string Text, bool TimeIgnored)
{
    /// 计划日期那一天（今晚是今天）；某天、随时没有。
    public LocalDay? Day => When is When.On(var day, _) ? day : null;
}

/// When / 截止日输入框（I3）：边输入边给候选，回车把候选的文字交给 Jump Start。
public interface IDateEntering
{
    /// `deadline`：截止日模式（没有今晚、某天、随时，丢掉时间）。只读。
    IReadOnlyList<DateCandidate> DateCandidates(string text, bool deadline);
}
