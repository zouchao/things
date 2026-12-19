// 测试用的包装：把调用原样交给真实核心，同时记下每次 `edit`。B3 的列表测试用它断言
// "切列表、多选时卡片里的修改只提交一次、只提交到原任务"（UX02），原来这份记录在模拟端里。

import DaybookStore
import Foundation

@MainActor
public final class RecordingTaskStore: TaskStore {
    public struct EditRecord: Equatable, Sendable {
        public let id: TaskID
        public let title: String?
        public let notes: String?

        public init(id: TaskID, title: String?, notes: String?) {
            self.id = id
            self.title = title
            self.notes = notes
        }
    }

    public let base: CoreTaskStore
    /// 成功提交的 `edit` 调用。
    public private(set) var edits: [EditRecord] = []

    public init(_ base: CoreTaskStore) {
        self.base = base
    }

    /// 已提交的命令数：核心每提交一个命令 revision 加一。
    public var commandCount: UInt64 { base.revision }

    public var today: LocalDay { base.today }
    public func query(_ view: ViewID) throws -> ViewResult { try base.query(view) }
    public func sidebar() throws -> SidebarSnapshot { try base.sidebar() }
    public func create(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID {
        try base.create(title: title, notes: notes, in: view, after: after)
    }
    public func edit(_ id: TaskID, title: String?, notes: String?) throws {
        try base.edit(id, title: title, notes: notes)
        edits.append(EditRecord(id: id, title: title, notes: notes))
    }
    public func setStatus(_ ids: [TaskID], _ status: TaskStatus) throws { try base.setStatus(ids, status) }
    public func setWhen(_ ids: [TaskID], _ when: When) throws { try base.setWhen(ids, when) }
    public func setDeadline(_ ids: [TaskID], _ deadline: LocalDay?) throws { try base.setDeadline(ids, deadline) }
    public func move(_ ids: [TaskID], in view: ViewID, to section: TaskSection.Kind, after: TaskID?, before: TaskID?) throws {
        try base.move(ids, in: view, to: section, after: after, before: before)
    }
    public func move(_ ids: [TaskID], to destination: MoveDestination) throws { try base.move(ids, to: destination) }
    public func archiveCompleted() throws { try base.archiveCompleted() }
    public func subscribe(_ listener: @escaping @MainActor (StoreChange) -> Void) -> UInt64 { base.subscribe(listener) }
    @discardableResult
    public func unsubscribe(_ token: UInt64) -> Bool { base.unsubscribe(token) }

    public func task(_ id: TaskID) throws -> TaskRow { try base.task(id) }
    @discardableResult
    public func createProject(_ title: String, area: String? = nil, when: When = .anytime) throws -> String {
        try base.createProject(title, area: area, when: when)
    }
    @discardableResult
    public func createArea(_ title: String) throws -> String { try base.createArea(title) }

    public static func inMemory(today: LocalDay) throws -> RecordingTaskStore {
        RecordingTaskStore(try CoreTaskStore.inMemory(today: today))
    }
}
