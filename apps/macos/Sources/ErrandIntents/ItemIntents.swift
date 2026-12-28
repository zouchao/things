// N41：Things 的 Find / Edit / Show / Advanced 四组（文章 9596775）。
// Find Items、Get Items、Get Selected Items、Edit Items、Duplicate Items、Delete Items、
// Open List、Show Items、Run Errand URL。

import AppIntents
import ErrandStore
import Foundation

public struct FindItemsIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.find.title", defaultValue: "Find Items")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.find.description", defaultValue: "Finds items in Errand that match the filters."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.prop.type", defaultValue: "Type"))
    public var kind: ErrandItemKind?
    @Parameter(title: LocalizedStringResource("intent.prop.title", defaultValue: "Title"))
    public var itemTitle: String?
    @Parameter(title: LocalizedStringResource("intent.prop.notes", defaultValue: "Notes"))
    public var notes: String?
    @Parameter(title: LocalizedStringResource("intent.filter.parent_id", defaultValue: "Parent ID"))
    public var parentID: String?
    @Parameter(title: LocalizedStringResource("intent.prop.is_inbox", defaultValue: "Is Inbox"))
    public var isInbox: Bool?
    @Parameter(title: LocalizedStringResource("intent.prop.start", defaultValue: "Start"))
    public var start: ErrandStart?
    @Parameter(title: LocalizedStringResource("intent.prop.start_date", defaultValue: "Start Date"))
    public var startDate: Date?
    @Parameter(title: LocalizedStringResource("intent.prop.deadline", defaultValue: "Deadline"))
    public var deadline: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.tag", defaultValue: "Tag"))
    public var tag: String?
    @Parameter(title: LocalizedStringResource("intent.prop.status", defaultValue: "Status"))
    public var status: ErrandStatus?
    @Parameter(title: LocalizedStringResource("intent.prop.is_logged", defaultValue: "Is Logged"))
    public var isLogged: Bool?
    @Parameter(title: LocalizedStringResource("intent.prop.all_matching_tags", defaultValue: "All Matching Tags"))
    public var allMatchingTags: String?
    @Parameter(title: LocalizedStringResource("intent.prop.evening", defaultValue: "Evening"))
    public var evening: Bool?
    @Parameter(title: LocalizedStringResource("intent.prop.id", defaultValue: "ID"))
    public var id: String?
    @Parameter(title: LocalizedStringResource("intent.filter.creation_from", defaultValue: "Creation Date (from)"))
    public var creationFrom: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.creation_to", defaultValue: "Creation Date (to)"))
    public var creationTo: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.modification_from", defaultValue: "Modification Date (from)"))
    public var modificationFrom: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.modification_to", defaultValue: "Modification Date (to)"))
    public var modificationTo: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.completion_from", defaultValue: "Completion Date (from)"))
    public var completionFrom: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.completion_to", defaultValue: "Completion Date (to)"))
    public var completionTo: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.reminder_from", defaultValue: "Reminder Date (from)"))
    public var reminderFrom: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.reminder_to", defaultValue: "Reminder Date (to)"))
    public var reminderTo: Date?
    @Parameter(title: LocalizedStringResource("intent.filter.sort_by", defaultValue: "Sort by"))
    public var sortBy: ErrandFindSort?
    @Parameter(title: LocalizedStringResource("intent.filter.limit", defaultValue: "Limit"))
    public var limit: Int?

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[ErrandItem]> {
        var input = FindItemsInput(kind: kind, title: itemTitle, notes: notes, parentID: parentID, isInbox: isInbox,
                                   start: start, startDate: startDate, deadline: deadline, tag: tag, status: status,
                                   isLogged: isLogged, limit: limit)
        input.sortBy = sortBy
        input.evening = evening
        input.id = id
        input.allMatchingTags = allMatchingTags
        input.creationFrom = creationFrom
        input.creationTo = creationTo
        input.modificationFrom = modificationFrom
        input.modificationTo = modificationTo
        input.completionFrom = completionFrom
        input.completionTo = completionTo
        input.reminderFrom = reminderFrom
        input.reminderTo = reminderTo
        let items = try await ErrandIntentRuntime.run { try $0.library.find(input) }
        return .result(value: items)
    }
}

/// Things：指定若干项，原样返回（给别的动作当输入）。
public struct GetItemsIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.get.title", defaultValue: "Get Items")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.get.description", defaultValue: "Returns the items you pick."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.prop.type", defaultValue: "Type"))
    public var kind: ErrandItemKind?
    @Parameter(title: LocalizedStringResource("intent.param.items", defaultValue: "Items"))
    public var items: [ErrandItem]

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[ErrandItem]> {
        let wanted = items
        let kind = kind
        let result = try await ErrandIntentRuntime.run { runtime -> [ErrandItem] in
            let fresh = wanted.compactMap { try? runtime.library.item($0.id) }
            return kind.map { k in fresh.filter { $0.kind == k } } ?? fresh
        }
        return .result(value: result)
    }
}

/// Things：Errand 里当前选中的项（多窗口时用最近活动的那个窗口）。
public struct GetSelectedItemsIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.get_selected.title", defaultValue: "Get Selected Items")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.get_selected.description", defaultValue: "Returns the items selected in Errand's active window."))
    public static let openAppWhenRun = false

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[ErrandItem]> {
        let items = try await ErrandIntentRuntime.run { runtime -> [ErrandItem] in
            guard let presenter = runtime.presenter else { throw IntentFailure("no_window") }
            return presenter.selectedItems.compactMap { try? runtime.library.item($0) }
        }
        return .result(value: items)
    }
}

public struct EditItemsIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.edit.title", defaultValue: "Edit Items")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.edit.description", defaultValue: "Changes one property of the given Errand items."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.param.edit_operation", defaultValue: "Edit"))
    public var operation: ErrandEditOperation
    @Parameter(title: LocalizedStringResource("intent.param.edit_detail", defaultValue: "Detail"))
    public var detail: ErrandEditDetail
    @Parameter(title: LocalizedStringResource("intent.param.value", defaultValue: "Value"))
    public var value: String?
    @Parameter(title: LocalizedStringResource("intent.param.items", defaultValue: "Items"))
    public var items: [ErrandItem]

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[ErrandItem]> {
        let ids = items.map(\.id)
        let detail = detail
        let operation = operation
        let value = value
        let edited = try await ErrandIntentRuntime.run { try $0.library.edit(ids, detail: detail, operation: operation, value: value) }
        return .result(value: edited)
    }
}

public struct DuplicateItemsIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.duplicate.title", defaultValue: "Duplicate Items")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.duplicate.description", defaultValue: "Duplicates the given Errand to-dos, headings or projects."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.param.items", defaultValue: "Items"))
    public var items: [ErrandItem]

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<[ErrandItem]> {
        let ids = items.map(\.id)
        let copies = try await ErrandIntentRuntime.run { try $0.library.duplicate(ids) }
        return .result(value: copies)
    }
}

public struct DeleteItemsIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.delete.title", defaultValue: "Delete Items")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.delete.description", defaultValue: "Moves the given Errand items to the Trash, or deletes them immediately."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.param.items", defaultValue: "Items"))
    public var items: [ErrandItem]
    @Parameter(title: LocalizedStringResource("intent.param.delete_immediately", defaultValue: "Delete Immediately"), default: false)
    public var deleteImmediately: Bool

    public init() {}

    public func perform() async throws -> some IntentResult {
        let ids = items.map(\.id)
        let immediately = deleteImmediately
        try await ErrandIntentRuntime.run { try $0.library.delete(ids, immediately: immediately) }
        return .result()
    }
}

public struct OpenListIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.open_list.title", defaultValue: "Open List")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.open_list.description", defaultValue: "Opens Errand and shows the list you pick."))
    public static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("intent.param.list", defaultValue: "List"))
    public var list: ErrandList
    @Parameter(title: LocalizedStringResource("intent.param.filter_tags", defaultValue: "Filter by Tags"))
    public var filterTags: [String]?

    public init() {}

    public func perform() async throws -> some IntentResult {
        let key = list.id
        let tags = filterTags ?? []
        try await ErrandIntentRuntime.run { runtime in
            let view = try runtime.library.resolveList(key)
            guard let presenter = runtime.presenter else { throw IntentFailure("no_window") }
            // N44：几个标签都带上，核心按交集筛（Things 文章 2803581）。名字先全部解析，
            // 有一个不认识就整个报错，什么都不显示。
            let ids = try tags.compactMap { try runtime.library.tagID(named: $0) }
            presenter.presentList(view, tags: ids)
        }
        return .result()
    }
}

public struct ShowItemsIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.show_items.title", defaultValue: "Show Items")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.show_items.description", defaultValue: "Opens Errand and shows the given items."))
    public static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("intent.param.items", defaultValue: "Items"))
    public var items: [ErrandItem]

    public init() {}

    public func perform() async throws -> some IntentResult {
        let ids = items.map(\.id)
        try await ErrandIntentRuntime.run { runtime in
            guard let presenter = runtime.presenter else { throw IntentFailure("no_window") }
            guard let first = ids.first else { throw IntentFailure("needs_items") }
            // Things：单项在它所属的列表里显示，多项「together in a special list」（文章 9596775）。
            if ids.count == 1 { presenter.presentItem(first) } else { presenter.presentItems(ids) }
        }
        return .result()
    }
}

/// Things 的 Run Things URL：在后台跑 `errand://` 链接，不把应用拉到前台。
public struct RunErrandURLIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.run_url.title", defaultValue: "Run Errand URL")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.run_url.description", defaultValue: "Runs an errand:// URL in the background."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.param.url", defaultValue: "Errand URL"))
    public var url: String

    public init() {}

    public func perform() async throws -> some IntentResult {
        let text = url
        try await ErrandIntentRuntime.run { _ = try $0.library.store.openURL(text) }
        return .result()
    }
}
