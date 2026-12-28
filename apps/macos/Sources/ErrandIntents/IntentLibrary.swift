// N41：动作真正干活的地方，主线程，直接用界面的数据源（CoreTaskStore）——和界面走同一批核心命令，
// 界面一步撤销的这里也一步（新建走 quick_entry 那一条命令）。测试用临时库驱动这一层和 perform()。

import AppIntents
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandStore
import Foundation

/// Create To-Do / Create To-Do with Quick Entry 的参数（Things 文章 9596775 的那一套）。
public struct CreateToDoInput: Equatable, Sendable {
    public var title: String?
    public var notes: String?
    /// 目的清单：项目、领域、分组标题的 ID，或内置列表的键。
    public var list: String?
    public var heading: String?
    public var start: ErrandStart?
    public var startDate: Date?
    public var evening: Bool
    public var reminderTime: String?
    public var deadline: Date?
    /// 标签名或 ID；不存在的名字新建（和快速添加面板一样）。
    public var tags: [String]
    public var status: ErrandStatus?
    public var checklist: [String]

    public init(title: String? = nil, notes: String? = nil, list: String? = nil, heading: String? = nil,
                start: ErrandStart? = nil, startDate: Date? = nil, evening: Bool = false, reminderTime: String? = nil,
                deadline: Date? = nil, tags: [String] = [], status: ErrandStatus? = nil, checklist: [String] = []) {
        self.title = title
        self.notes = notes
        self.list = list
        self.heading = heading
        self.start = start
        self.startDate = startDate
        self.evening = evening
        self.reminderTime = reminderTime
        self.deadline = deadline
        self.tags = tags
        self.status = status
        self.checklist = checklist
    }
}

/// Create Project 的参数。
public struct CreateProjectInput: Equatable, Sendable {
    public var title: String?
    public var notes: String?
    public var area: String?
    public var start: ErrandStart?
    public var startDate: Date?
    public var evening: Bool
    public var reminderTime: String?
    public var deadline: Date?
    public var tags: [String]
    public var status: ErrandStatus?

    public init(title: String? = nil, notes: String? = nil, area: String? = nil, start: ErrandStart? = nil,
                startDate: Date? = nil, evening: Bool = false, reminderTime: String? = nil, deadline: Date? = nil,
                tags: [String] = [], status: ErrandStatus? = nil) {
        self.title = title
        self.notes = notes
        self.area = area
        self.start = start
        self.startDate = startDate
        self.evening = evening
        self.reminderTime = reminderTime
        self.deadline = deadline
        self.tags = tags
        self.status = status
    }
}

/// Find Items 的筛选（Things 的 Filters 里 Errand 支持的那些，见报告）。
public struct FindItemsInput: Equatable, Sendable {
    public var kind: ErrandItemKind?
    public var title: String?
    public var notes: String?
    public var parentID: String?
    public var isInbox: Bool?
    public var start: ErrandStart?
    public var startDate: Date?
    public var deadline: Date?
    public var tag: String?
    public var status: ErrandStatus?
    public var isLogged: Bool?
    public var limit: Int?

    public init(kind: ErrandItemKind? = nil, title: String? = nil, notes: String? = nil, parentID: String? = nil,
                isInbox: Bool? = nil, start: ErrandStart? = nil, startDate: Date? = nil, deadline: Date? = nil,
                tag: String? = nil, status: ErrandStatus? = nil, isLogged: Bool? = nil, limit: Int? = nil) {
        self.kind = kind
        self.title = title
        self.notes = notes
        self.parentID = parentID
        self.isInbox = isInbox
        self.start = start
        self.startDate = startDate
        self.deadline = deadline
        self.tag = tag
        self.status = status
        self.isLogged = isLogged
        self.limit = limit
    }
}

/// Edit Items 的动作（Things 的 Edit 那一栏）。
public enum ErrandEditOperation: String, AppEnum, CaseIterable, Sendable {
    case set, append, prepend, add, remove, removeAll

    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.edit_operation", defaultValue: "Edit Operation"))
    public static let caseDisplayRepresentations: [ErrandEditOperation: DisplayRepresentation] = [
        .set: DisplayRepresentation(title: LocalizedStringResource("intent.edit_op.set", defaultValue: "Set")),
        .append: DisplayRepresentation(title: LocalizedStringResource("intent.edit_op.append", defaultValue: "Append")),
        .prepend: DisplayRepresentation(title: LocalizedStringResource("intent.edit_op.prepend", defaultValue: "Prepend")),
        .add: DisplayRepresentation(title: LocalizedStringResource("intent.edit_op.add", defaultValue: "Add")),
        .remove: DisplayRepresentation(title: LocalizedStringResource("intent.edit_op.remove", defaultValue: "Remove")),
        .removeAll: DisplayRepresentation(title: LocalizedStringResource("intent.edit_op.remove_all", defaultValue: "Remove All")),
    ]
}

/// Edit Items 改哪个属性（Things 的 Detail）。
public enum ErrandEditDetail: String, AppEnum, CaseIterable, Sendable {
    case title, parent, start, reminderTime = "reminder_time", deadline, tags, status, notes, checklist

    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.edit_detail", defaultValue: "Detail"))
    public static let caseDisplayRepresentations: [ErrandEditDetail: DisplayRepresentation] = [
        .title: DisplayRepresentation(title: LocalizedStringResource("intent.prop.title", defaultValue: "Title")),
        .parent: DisplayRepresentation(title: LocalizedStringResource("intent.detail.parent", defaultValue: "Parent")),
        .start: DisplayRepresentation(title: LocalizedStringResource("intent.prop.start", defaultValue: "Start")),
        .reminderTime: DisplayRepresentation(title: LocalizedStringResource("intent.detail.reminder_time", defaultValue: "Reminder Time")),
        .deadline: DisplayRepresentation(title: LocalizedStringResource("intent.prop.deadline", defaultValue: "Deadline")),
        .tags: DisplayRepresentation(title: LocalizedStringResource("intent.prop.tags", defaultValue: "Tags")),
        .status: DisplayRepresentation(title: LocalizedStringResource("intent.prop.status", defaultValue: "Status")),
        .notes: DisplayRepresentation(title: LocalizedStringResource("intent.prop.notes", defaultValue: "Notes")),
        .checklist: DisplayRepresentation(title: LocalizedStringResource("intent.prop.checklist", defaultValue: "Checklist")),
    ]
}

@MainActor
public final class IntentLibrary {
    public let store: CoreTaskStore

    public init(store: CoreTaskStore) {
        self.store = store
    }

    // MARK: 读

    public func item(_ id: String) throws -> ErrandItem { throw IntentFailure("not_implemented") }
    public func todayItems() throws -> [ErrandItem] { throw IntentFailure("not_implemented") }
    public func allItems() throws -> [ErrandItem] { throw IntentFailure("not_implemented") }
    public func search(_ text: String) throws -> [SearchResult] { throw IntentFailure("not_implemented") }
    public func lists() throws -> [ErrandList] { throw IntentFailure("not_implemented") }
    public func lists(matching text: String) throws -> [ErrandList] { throw IntentFailure("not_implemented") }
    public func resolveList(_ key: String) throws -> ViewID { throw IntentFailure("not_implemented") }
    /// 标签名（不分大小写）或 ID → 标签 ID；nil 进 nil 出，找不到报错。
    public func tagID(named name: String?) throws -> String? { throw IntentFailure("not_implemented") }

    // MARK: 写

    public func createToDo(_ input: CreateToDoInput) throws -> ErrandItem { throw IntentFailure("not_implemented") }
    public func quickEntryDraft(_ input: CreateToDoInput) throws -> IntentQuickEntry { throw IntentFailure("not_implemented") }
    public func createProject(_ input: CreateProjectInput) throws -> ErrandItem { throw IntentFailure("not_implemented") }
    public func createHeading(title: String, project: String) throws -> ErrandItem { throw IntentFailure("not_implemented") }
    public func find(_ input: FindItemsInput) throws -> [ErrandItem] { throw IntentFailure("not_implemented") }
    public func edit(_ ids: [String], detail: ErrandEditDetail, operation: ErrandEditOperation,
                     value: String?) throws -> [ErrandItem] { throw IntentFailure("not_implemented") }
    public func duplicate(_ ids: [String]) throws -> [ErrandItem] { throw IntentFailure("not_implemented") }
    public func delete(_ ids: [String], immediately: Bool) throws { throw IntentFailure("not_implemented") }
}
