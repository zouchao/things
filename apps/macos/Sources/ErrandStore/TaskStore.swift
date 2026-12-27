// 列表界面与数据源之间的契约。B3 先用内存模拟端（MockTaskStore）驱动界面，
// B2/B5 用真实核心实现同一个协议（design.md §2：核心是唯一的数据来源，
// 界面只缓存视图结果，收到变更通知后重查受影响的视图）。
//
// 约定：
// - 所有方法在主线程调用；命令成功提交后才通知订阅者，失败不通知、不留部分结果。
// - 批量方法是一个命令、一个撤销组；任一 ID 不存在则整组失败。
// - 排序只传相邻行 ID，界面不计算排序值（design.md §3）。

import Foundation

@MainActor
public protocol TaskStore: AnyObject {
    /// 当前本地日。跨零点、唤醒后由核心推进，并对受影响的视图发出变更通知。
    var today: LocalDay { get }

    // MARK: 查询

    /// 一个列表的行与分组，按显示顺序。
    func query(_ view: ViewID) throws -> ViewResult
    /// 侧边栏：计数、领域与项目树。
    func sidebar() throws -> SidebarSnapshot

    // MARK: 命令

    /// 在 `view` 里新建任务，属性取该列表的默认值；`after` 为选中行时插在它下面。返回新 ID。
    func create(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID
    /// 改标题或备注；传 nil 的字段不变。
    func edit(_ id: TaskID, title: String?, notes: String?) throws
    /// 完成、取消或重开（T03、§2.3）。
    func setStatus(_ ids: [TaskID], _ status: TaskStatus) throws
    func setWhen(_ ids: [TaskID], _ when: When) throws
    func setDeadline(_ ids: [TaskID], _ deadline: LocalDay?) throws
    /// 在 `view` 内排序，或放进同一视图的另一个分组（今晚、计划中的某天或某月）。
    /// `after` / `before` 是放下后紧挨着的行；都为 nil 表示放进分组末尾。
    func move(_ ids: [TaskID], in view: ViewID, to section: TaskSection.Kind, after: TaskID?, before: TaskID?) throws
    /// 移动到另一个列表：拖到侧边栏、⇧⌘M（T08、T26b）。删除即移到垃圾箱。
    func move(_ ids: [TaskID], to destination: MoveDestination) throws
    /// ⇧⌘Y：把已关闭未归档的项移入日志，重复执行无副作用。
    func archiveCompleted() throws

    // MARK: 变更

    /// 订阅变更通知，返回令牌。
    func subscribe(_ listener: @escaping @MainActor (StoreChange) -> Void) -> UInt64
    /// 取消订阅；令牌不存在时返回 false。
    @discardableResult
    func unsubscribe(_ token: UInt64) -> Bool
}

public extension TaskStore {
    /// 删除 = 移到垃圾箱（T21）。
    func delete(_ ids: [TaskID]) throws {
        try move(ids, to: .trash)
    }
}

/// 列表需要的 C3 组织能力（T15、T16、T07、T26d）：真实核心（CoreTaskStore）实现它。
/// 列表在数据源支持时才显示筛选条、清单和分组标题操作；B3 的旧测试替身不必实现。
@MainActor
public protocol ListOrganizing: AnyObject {
    func page(_ view: ViewID, filter: ListFilter) throws -> ListPage
    func hideLater() throws -> Bool
    /// ⇧⌘E 的全局偏好（项目、领域共用）：列表里「显示 / 隐藏以后的项」那一行直接改它（L3）。
    func setHideLater(_ hide: Bool) throws
    func tags() throws -> [TagInfo]
    func checklist(of item: TaskID) throws -> [ChecklistItem]
    @discardableResult
    func addChecklist(to item: TaskID, titles: [String], after: String?) throws -> String?
    func renameChecklist(_ id: String, to title: String) throws
    func toggleChecklist(_ id: String) throws
    func deleteChecklist(_ id: String) throws
    func moveChecklist(_ id: String, after: String?, before: String?) throws
    func headings(in project: String) throws -> [HeadingInfo]
    func moveHeading(_ id: String, after: String?, before: String?) throws
    func renameHeading(_ id: String, to title: String) throws
    func archiveHeading(_ id: String, remaining: RemainingChoice?) throws
    func restoreHeading(_ id: String) throws
    @discardableResult
    func convertHeading(_ id: String) throws -> String
    /// 粘贴列表变成清单的解析（核心规则，ui-design §5.19）；nil 表示照常粘贴文本。
    func checklistLines(fromPaste text: String, into target: PasteTarget) -> [String]?
}

/// 「拷贝为」的文字（N30）：格式在核心里定，各平台一样。真实核心实现它。`ids` 可以是计划里的预测行。
@MainActor
public protocol ItemCopying: AnyObject {
    /// 每项一段纯文本，段与段之间空一行；`deadlineLabel` 写在截止日期前面，例如「截止日期：」。
    func copyAsText(_ ids: [TaskID], deadlineLabel: String) throws -> String
    /// 一个 JSON 数组，每项一个对象，字段是 Things URL scheme 的那一套。
    func copyAsJSON(_ ids: [TaskID]) throws -> String
}

/// 分组标题入库：名字回车时一次写进库（放在 `before` 前面，把 `ids` 移进去）。N4 的原地新建；CoreTaskStore 实现。
@MainActor
public protocol HeadingCreating: AnyObject {
    @discardableResult
    func createHeading(_ title: String, in project: String, before: String?, moving ids: [TaskID]) throws -> String
}

/// 列表里的笔记（N31）：新建，参数同 `TaskStore.create`。CoreTaskStore 实现。
@MainActor
public protocol NoteCreating: AnyObject {
    func createNote(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID
}

/// 移动菜单的目标（I2）：无项目、分组标题、新建项目也在这里，各是一个命令、一个撤销组。
@MainActor
public protocol TargetMoving: AnyObject {
    /// 返回新建的项目 ID（`.newProject`）；别的目标返回 nil。
    @discardableResult
    func move(_ ids: [TaskID], toTarget target: MoveTarget) throws -> String?
}

/// 按 ID 读一项的当前值（N3：别的窗口拖来的任务不在这个列表的查询结果里）。真实核心实现它。
@MainActor
public protocol TaskReading: AnyObject {
    func task(_ id: TaskID) throws -> TaskRow
}

/// 侧边栏里拖动排序（N6）：真实核心实现它。`after` / `before` 是放下处上下相邻的领域或项目（同一组），
/// 都为 nil 放到这一组最后。项目换领域（`area` 为 nil 是不属于领域）在同一个命令里，一次撤销。
@MainActor
public protocol SidebarOrdering: AnyObject {
    func reorderArea(_ id: String, after: String?, before: String?) throws
    func reorderProject(_ id: String, area: String?, after: String?, before: String?) throws
}

/// 已提交命令的 revision：列表据此判断一次询问之后到底有没有写入。
@MainActor
public protocol RevisionReporting: AnyObject {
    var revision: UInt64 { get }
}

/// 提醒（T17）：真实核心（CoreTaskStore）实现它。⇧⌘A / Jump Start 的提醒走 Jump Start 命令；「移除提醒」命令用它。
@MainActor
public protocol ReminderEditing: AnyObject {
    /// 批量设置 `HH:MM`；没有 When 日期的项同时安排到今天（ui-design §5.8）。一个撤销组。
    func setReminder(_ ids: [TaskID], time: String) throws
    func clearReminder(_ ids: [TaskID]) throws
}

/// 模板卡片的规则行（I4）：规则、已生成的副本。真实核心（CoreTaskStore）实现它。
@MainActor
public protocol RepeatReading: AnyObject {
    func repeatRule(_ id: TaskID) throws -> RepeatRuleInfo
    /// 一条规则已生成的副本（含已关闭的），按期次。
    func repeatCopies(of id: TaskID) throws -> [TaskRow]
}

/// 设置里的「移入日志」（§2.3）：立即移入时，勾上的行稍等再离开列表（L4）。真实核心实现它。
@MainActor
public protocol LogModeReading: AnyObject {
    func logMode() throws -> LogMode
    /// 有没有已关闭、还等在列表里没入日志的项：日志上面的按钮只在这时出现（N39）。
    func hasUnlogged() throws -> Bool
}

/// 卡片里的标签输入框（H3，Things）：加一个已有的标签、新建并加上（一个撤销组）、去掉一个。真实核心实现它。
@MainActor
public protocol TagEditing: AnyObject {
    /// 只改列出的标签，一个撤销组。
    func editTags(_ ids: [TaskID], add: [String], remove: [String]) throws
    /// 新建标签并加到这些项上，一个撤销组（核心的 tag.create 带 ids，G2）。返回标签 ID。
    @discardableResult
    func createTag(_ title: String, on ids: [TaskID]) throws -> String
}

/// When / 截止日输入框的一个候选（I3，Things 的建议行），来自核心的 parse_date_candidates。
public struct DateCandidate: Equatable, Sendable {
    public enum Label: Equatable, Sendable {
        case today, tomorrow, evening, someday, anytime, date
        /// 「10 周后」：`unit` 是 day / week / month / year。
        case offset(count: Int, unit: String)
    }

    /// 计划日期：`.on(day, evening:)`、`.someday`、`.anytime`。
    public let when: When
    /// `HH:MM`：When 模式下的提醒。
    public let time: String?
    public let label: Label
    /// 交给 Jump Start 的规范写法：应用这个候选是一条命令、一次撤销。
    public let text: String
    /// 截止日模式里输入带了时间、被丢掉了。
    public let timeIgnored: Bool

    public init(when: When, time: String?, label: Label, text: String, timeIgnored: Bool) {
        self.when = when
        self.time = time
        self.label = label
        self.text = text
        self.timeIgnored = timeIgnored
    }

    /// 计划日期那一天（今晚是今天）；某天、随时没有。
    public func day(today: LocalDay) -> LocalDay? {
        if case .on(let d, _) = when { d } else { nil }
    }
}

/// When / 截止日输入框（I3）：边输入边给候选，回车把候选的文字交给 Jump Start。真实核心实现它。
@MainActor
public protocol DateEntering: AnyObject {
    /// `deadline`：截止日模式（没有今晚、某天、随时，丢掉时间）。只读。
    func dateCandidates(_ text: String, deadline: Bool) -> [DateCandidate]
}
