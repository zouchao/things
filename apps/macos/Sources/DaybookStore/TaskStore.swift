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
