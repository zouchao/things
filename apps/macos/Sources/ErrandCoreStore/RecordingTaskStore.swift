// 测试用的包装：把调用原样交给真实核心，同时记下每次 `edit`。B3 的列表测试用它断言
// "切列表、多选时卡片里的修改只提交一次、只提交到原任务"（UX02），原来这份记录在模拟端里。

import ErrandStore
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
    public func createNote(title: String, notes: String, in view: ViewID, after: TaskID?) throws -> TaskID {
        try base.createNote(title: title, notes: notes, in: view, after: after)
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

    @discardableResult
    public func createHeading(_ title: String, in project: String) throws -> String { try base.createHeading(title, in: project) }
    @discardableResult
    public func createHeading(_ title: String, in project: String, before: String?, moving ids: [TaskID]) throws -> String {
        try base.createHeading(title, in: project, before: before, moving: ids)
    }

    public static func inMemory(today: LocalDay) throws -> RecordingTaskStore {
        RecordingTaskStore(try CoreTaskStore.inMemory(today: today))
    }
}

/// 列表的组织能力原样交给真实核心。
extension RecordingTaskStore: RevisionReporting {
    public var revision: UInt64 { base.revision }
}

extension RecordingTaskStore: ListOrganizing, HeadingCreating, NoteCreating {
    public func page(_ view: ViewID, filter: ListFilter) throws -> ListPage { try base.page(view, filter: filter) }
    public func hideLater() throws -> Bool { try base.hideLater() }
    public func setHideLater(_ hide: Bool) throws { try base.setHideLater(hide) }
    public func tags() throws -> [TagInfo] { try base.tags() }
    public func checklist(of item: TaskID) throws -> [ChecklistItem] { try base.checklist(of: item) }
    @discardableResult
    public func addChecklist(to item: TaskID, titles: [String], after: String?) throws -> String? {
        try base.addChecklist(to: item, titles: titles, after: after)
    }
    public func renameChecklist(_ id: String, to title: String) throws { try base.renameChecklist(id, to: title) }
    public func toggleChecklist(_ id: String) throws { try base.toggleChecklist(id) }
    public func deleteChecklist(_ id: String) throws { try base.deleteChecklist(id) }
    public func moveChecklist(_ id: String, after: String?, before: String?) throws {
        try base.moveChecklist(id, after: after, before: before)
    }
    public func headings(in project: String) throws -> [HeadingInfo] { try base.headings(in: project) }
    public func moveHeading(_ id: String, after: String?, before: String?) throws {
        try base.moveHeading(id, after: after, before: before)
    }
    public func renameHeading(_ id: String, to title: String) throws { try base.renameHeading(id, to: title) }
    public func archiveHeading(_ id: String, remaining: RemainingChoice?) throws {
        try base.archiveHeading(id, remaining: remaining)
    }
    public func restoreHeading(_ id: String) throws { try base.restoreHeading(id) }
    @discardableResult
    public func convertHeading(_ id: String) throws -> String { try base.convertHeading(id) }
    public func checklistLines(fromPaste text: String, into target: PasteTarget) -> [String]? {
        CoreTaskStore.checklistLines(fromPaste: text, into: target)
    }
}

extension RecordingTaskStore: TagEditing {
    public func editTags(_ ids: [TaskID], add: [String], remove: [String]) throws { try base.editTags(ids, add: add, remove: remove) }
    @discardableResult
    public func createTag(_ title: String, on ids: [TaskID]) throws -> String { try base.createTag(title, on: ids) }
}

extension RecordingTaskStore: DateEntering {
    public func dateCandidates(_ text: String, deadline: Bool) -> [DateCandidate] { base.dateCandidates(text, deadline: deadline) }
}

extension RecordingTaskStore: TargetMoving {
    @discardableResult
    public func move(_ ids: [TaskID], toTarget target: MoveTarget) throws -> String? { try base.move(ids, toTarget: target) }
}

extension RecordingTaskStore: TaskReading {}

extension RecordingTaskStore: SidebarOrdering {
    public func reorderArea(_ id: String, after: String?, before: String?) throws {
        try base.reorderArea(id, after: after, before: before)
    }
    public func reorderProject(_ id: String, area: String?, after: String?, before: String?) throws {
        try base.reorderProject(id, area: area, after: after, before: before)
    }
}
