// N41：快捷指令里的两种自定义类型，照 Things 文章 9596775「Things Custom Types」：
// Item（任务、分组标题、项目、领域）和 List（内置列表 + 领域 + 项目 + 标签）。
// 标题、参数名用 LocalizedStringResource（编译期常量，元数据提取要），文案在 Localization/*.json，
// 打包时生成 .lproj/Localizable.strings；行的显示名走界面同一张表（L10n）。

import AppIntents
import ErrandCommands
import ErrandList
import ErrandStore
import Foundation

/// Item 的 Type 属性。
public enum ErrandItemKind: String, AppEnum, CaseIterable, Sendable {
    case todo, heading, project, area

    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.item_kind", defaultValue: "Item Type"))
    public static let caseDisplayRepresentations: [ErrandItemKind: DisplayRepresentation] = [
        .todo: DisplayRepresentation(title: LocalizedStringResource("intent.kind.todo", defaultValue: "To-Do")),
        .heading: DisplayRepresentation(title: LocalizedStringResource("intent.kind.heading", defaultValue: "Heading")),
        .project: DisplayRepresentation(title: LocalizedStringResource("intent.kind.project", defaultValue: "Project")),
        .area: DisplayRepresentation(title: LocalizedStringResource("intent.kind.area", defaultValue: "Area")),
    ]
}

/// Things 的 Start：On Date / Anytime / Someday。收件箱在 Errand 里是另一种「没有排期」，
/// 快捷指令里和 Things 一样只给这三种（Is Inbox 单独一个属性）。
public enum ErrandStart: String, AppEnum, CaseIterable, Sendable {
    case onDate = "on_date", anytime, someday

    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.start", defaultValue: "Start"))
    public static let caseDisplayRepresentations: [ErrandStart: DisplayRepresentation] = [
        .onDate: DisplayRepresentation(title: LocalizedStringResource("intent.start.on_date", defaultValue: "On Date")),
        .anytime: DisplayRepresentation(title: LocalizedStringResource("intent.start.anytime", defaultValue: "Anytime")),
        .someday: DisplayRepresentation(title: LocalizedStringResource("intent.start.someday", defaultValue: "Someday")),
    ]
}

/// Find Items 的 Sort by（N43，文章 9596775 的八种）。都升序，没有值的排在最后。
public enum ErrandFindSort: String, AppEnum, CaseIterable, Sendable {
    case title, start, reminder, deadline, completion, creation, modification, random

    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.find_sort", defaultValue: "Sort By"))
    public static let caseDisplayRepresentations: [ErrandFindSort: DisplayRepresentation] = [
        .title: DisplayRepresentation(title: LocalizedStringResource("intent.sort.title", defaultValue: "Title")),
        .start: DisplayRepresentation(title: LocalizedStringResource("intent.sort.start", defaultValue: "Start Date")),
        .reminder: DisplayRepresentation(title: LocalizedStringResource("intent.sort.reminder", defaultValue: "Reminder Date")),
        .deadline: DisplayRepresentation(title: LocalizedStringResource("intent.sort.deadline", defaultValue: "Deadline")),
        .completion: DisplayRepresentation(title: LocalizedStringResource("intent.sort.completion", defaultValue: "Completion Date")),
        .creation: DisplayRepresentation(title: LocalizedStringResource("intent.sort.creation", defaultValue: "Creation Date")),
        .modification: DisplayRepresentation(title: LocalizedStringResource("intent.sort.modification", defaultValue: "Modification Date")),
        .random: DisplayRepresentation(title: LocalizedStringResource("intent.sort.random", defaultValue: "Random")),
    ]
}

/// Things 的 Status：Open / Completed / Canceled。
public enum ErrandStatus: String, AppEnum, CaseIterable, Sendable {
    case open, completed, canceled

    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.status", defaultValue: "Status"))
    public static let caseDisplayRepresentations: [ErrandStatus: DisplayRepresentation] = [
        .open: DisplayRepresentation(title: LocalizedStringResource("intent.status.open", defaultValue: "Open")),
        .completed: DisplayRepresentation(title: LocalizedStringResource("intent.status.completed", defaultValue: "Completed")),
        .canceled: DisplayRepresentation(title: LocalizedStringResource("intent.status.canceled", defaultValue: "Canceled")),
    ]

    var taskStatus: TaskStatus {
        switch self {
        case .open: .open
        case .completed: .completed
        case .canceled: .canceled
        }
    }

    init(_ status: TaskStatus) {
        switch status {
        case .open: self = .open
        case .completed: self = .completed
        case .canceled: self = .canceled
        }
    }
}

/// 一项：任务、分组标题、项目或领域。属性照 Things 的 Item Type，值由 IntentLibrary 从核心读。
public struct ErrandItem: AppEntity, Identifiable, Sendable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.item", defaultValue: "Errand Item"))
    public static let defaultQuery = ErrandItemQuery()

    public let id: String
    @EntityProperty(title: LocalizedStringResource("intent.prop.title", defaultValue: "Title"))
    public var title: String
    @EntityProperty(title: LocalizedStringResource("intent.prop.type", defaultValue: "Type"))
    public var kind: ErrandItemKind
    @EntityProperty(title: LocalizedStringResource("intent.prop.notes", defaultValue: "Notes"))
    public var notes: String
    @EntityProperty(title: LocalizedStringResource("intent.prop.checklist", defaultValue: "Checklist"))
    public var checklist: String
    @EntityProperty(title: LocalizedStringResource("intent.prop.tags", defaultValue: "Tags"))
    public var tags: [String]
    @EntityProperty(title: LocalizedStringResource("intent.prop.all_matching_tags", defaultValue: "All Matching Tags"))
    public var allMatchingTags: [String]
    @EntityProperty(title: LocalizedStringResource("intent.prop.status", defaultValue: "Status"))
    public var status: ErrandStatus
    @EntityProperty(title: LocalizedStringResource("intent.prop.start", defaultValue: "Start"))
    public var start: ErrandStart
    @EntityProperty(title: LocalizedStringResource("intent.prop.start_date", defaultValue: "Start Date"))
    public var startDate: Date?
    @EntityProperty(title: LocalizedStringResource("intent.prop.evening", defaultValue: "Evening"))
    public var isEvening: Bool
    @EntityProperty(title: LocalizedStringResource("intent.prop.reminder_date", defaultValue: "Reminder Date"))
    public var reminderDate: Date?
    @EntityProperty(title: LocalizedStringResource("intent.prop.deadline", defaultValue: "Deadline"))
    public var deadline: Date?
    @EntityProperty(title: LocalizedStringResource("intent.prop.is_inbox", defaultValue: "Is Inbox"))
    public var isInbox: Bool
    @EntityProperty(title: LocalizedStringResource("intent.prop.is_logged", defaultValue: "Is Logged"))
    public var isLogged: Bool
    @EntityProperty(title: LocalizedStringResource("intent.prop.parent_id", defaultValue: "Parent ID"))
    public var parentID: String?
    @EntityProperty(title: LocalizedStringResource("intent.prop.heading_id", defaultValue: "Heading ID"))
    public var headingID: String?
    @EntityProperty(title: LocalizedStringResource("intent.prop.creation_date", defaultValue: "Creation Date"))
    public var creationDate: Date?
    @EntityProperty(title: LocalizedStringResource("intent.prop.modification_date", defaultValue: "Modification Date"))
    public var modificationDate: Date?
    @EntityProperty(title: LocalizedStringResource("intent.prop.completion_date", defaultValue: "Completion Date"))
    public var completionDate: Date?

    public init(id: String, title: String, kind: ErrandItemKind, notes: String = "", checklist: String = "",
                tags: [String] = [], allMatchingTags: [String] = [], status: ErrandStatus = .open, start: ErrandStart = .anytime,
                startDate: Date? = nil, isEvening: Bool = false, reminderDate: Date? = nil, deadline: Date? = nil,
                isInbox: Bool = false, isLogged: Bool = false, parentID: String? = nil, headingID: String? = nil,
                creationDate: Date? = nil, modificationDate: Date? = nil, completionDate: Date? = nil) {
        self.id = id
        self.title = title
        self.kind = kind
        self.notes = notes
        self.checklist = checklist
        self.tags = tags
        self.allMatchingTags = allMatchingTags
        self.status = status
        self.start = start
        self.startDate = startDate
        self.isEvening = isEvening
        self.reminderDate = reminderDate
        self.deadline = deadline
        self.isInbox = isInbox
        self.isLogged = isLogged
        self.parentID = parentID
        self.headingID = headingID
        self.creationDate = creationDate
        self.modificationDate = modificationDate
        self.completionDate = completionDate
    }

    public var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(title)", subtitle: "\(Self.kindName(kind))")
    }

    static func kindName(_ kind: ErrandItemKind) -> String { L10n["intent.kind.\(kind.rawValue)"] }

}

/// 一个列表：内置列表、领域、项目、标签。ID 就是界面的 ViewID 键（`today`、`project:<id>`、`tag:<id>`）。
public struct ErrandList: AppEntity, Identifiable, Sendable {
    public static let typeDisplayRepresentation: TypeDisplayRepresentation =
        TypeDisplayRepresentation(name: LocalizedStringResource("intent.type.list", defaultValue: "Errand List"))
    public static let defaultQuery = ErrandListQuery()

    public let id: String
    public var title: String

    public init(id: String, title: String) {
        self.id = id
        self.title = title
    }

    public var view: ViewID? { ViewID(key: id) }
    public var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(title)") }
}
