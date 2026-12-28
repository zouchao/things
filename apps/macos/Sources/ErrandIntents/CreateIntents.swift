// N41：Things 的 Create 一组（文章 9596775）：Create To-Do、Create To-Do with Quick Entry、
// Create Heading、Create Project。参数照文章；动作本身只把参数交给 IntentLibrary，逻辑都在那里。

import AppIntents
import ErrandStore
import Foundation

public struct CreateToDoIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.create_todo.title", defaultValue: "Create To-Do")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.create_todo.description", defaultValue: "Creates a new to-do in Errand."))
    /// 不需要界面：应用没开时系统在后台把它拉起来，不摆窗口。
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.prop.title", defaultValue: "Title"))
    public var todoTitle: String?
    @Parameter(title: LocalizedStringResource("intent.param.parent", defaultValue: "Parent"))
    public var parent: ErrandList?
    @Parameter(title: LocalizedStringResource("intent.param.heading", defaultValue: "Heading"))
    public var heading: ErrandItem?
    @Parameter(title: LocalizedStringResource("intent.prop.start", defaultValue: "Start"))
    public var start: ErrandStart?
    @Parameter(title: LocalizedStringResource("intent.prop.start_date", defaultValue: "Start Date"))
    public var startDate: Date?
    @Parameter(title: LocalizedStringResource("intent.prop.evening", defaultValue: "Evening"), default: false)
    public var evening: Bool
    @Parameter(title: LocalizedStringResource("intent.param.reminder_time", defaultValue: "Reminder Time"))
    public var reminderTime: String?
    @Parameter(title: LocalizedStringResource("intent.prop.deadline", defaultValue: "Deadline"))
    public var deadline: Date?
    @Parameter(title: LocalizedStringResource("intent.prop.tags", defaultValue: "Tags"))
    public var tags: [String]?
    @Parameter(title: LocalizedStringResource("intent.prop.status", defaultValue: "Status"))
    public var status: ErrandStatus?
    @Parameter(title: LocalizedStringResource("intent.prop.notes", defaultValue: "Notes"))
    public var notes: String?
    @Parameter(title: LocalizedStringResource("intent.prop.checklist", defaultValue: "Checklist"))
    public var checklist: String?

    public init() {}

    var input: CreateToDoInput {
        CreateToDoInput(title: todoTitle, notes: notes, list: parent?.id, heading: heading?.id, start: start,
                        startDate: startDate, evening: evening, reminderTime: reminderTime, deadline: deadline,
                        tags: tags ?? [], status: status, checklist: Self.lines(checklist))
    }

    /// 清单按行拆（Things：「To add multiple items, use newlines」）。
    static func lines(_ text: String?) -> [String] {
        (text ?? "").split(whereSeparator: \.isNewline).map { String($0) }.filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    public func perform() async throws -> some IntentResult & ReturnsValue<ErrandItem> {
        let input = input
        let item = try await ErrandIntentRuntime.run { try $0.library.createToDo(input) }
        return .result(value: item)
    }
}

/// 和 Create To-Do 一样的参数，但把内容送进快速添加面板让用户先改（Things：Mac 上只出现快速添加窗口）。
public struct CreateToDoWithQuickEntryIntent: AppIntent {
    public static let title: LocalizedStringResource =
        LocalizedStringResource("intent.quick_entry.title", defaultValue: "Create To-Do with Quick Entry")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.quick_entry.description", defaultValue: "Fills Errand's Quick Entry so you can edit the to-do before saving it."))
    public static let openAppWhenRun = true

    @Parameter(title: LocalizedStringResource("intent.prop.title", defaultValue: "Title"))
    public var todoTitle: String?
    @Parameter(title: LocalizedStringResource("intent.param.parent", defaultValue: "Parent"))
    public var parent: ErrandList?
    @Parameter(title: LocalizedStringResource("intent.prop.start", defaultValue: "Start"))
    public var start: ErrandStart?
    @Parameter(title: LocalizedStringResource("intent.prop.start_date", defaultValue: "Start Date"))
    public var startDate: Date?
    @Parameter(title: LocalizedStringResource("intent.prop.evening", defaultValue: "Evening"), default: false)
    public var evening: Bool
    @Parameter(title: LocalizedStringResource("intent.param.reminder_time", defaultValue: "Reminder Time"))
    public var reminderTime: String?
    @Parameter(title: LocalizedStringResource("intent.prop.deadline", defaultValue: "Deadline"))
    public var deadline: Date?
    @Parameter(title: LocalizedStringResource("intent.prop.tags", defaultValue: "Tags"))
    public var tags: [String]?
    @Parameter(title: LocalizedStringResource("intent.prop.notes", defaultValue: "Notes"))
    public var notes: String?
    @Parameter(title: LocalizedStringResource("intent.prop.checklist", defaultValue: "Checklist"))
    public var checklist: String?

    public init() {}

    public func perform() async throws -> some IntentResult {
        let input = CreateToDoInput(title: todoTitle, notes: notes, list: parent?.id, start: start, startDate: startDate,
                                    evening: evening, reminderTime: reminderTime, deadline: deadline, tags: tags ?? [],
                                    checklist: CreateToDoIntent.lines(checklist))
        try await ErrandIntentRuntime.run { runtime in
            let draft = try runtime.library.quickEntryDraft(input)
            guard let presenter = runtime.presenter else { throw IntentFailure("no_window") }
            presenter.presentQuickEntry(draft)
        }
        return .result()
    }
}

public struct CreateHeadingIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.create_heading.title", defaultValue: "Create Heading")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.create_heading.description", defaultValue: "Creates a new heading inside an Errand project."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.prop.title", defaultValue: "Title"))
    public var headingTitle: String?
    @Parameter(title: LocalizedStringResource("intent.param.project", defaultValue: "Project"))
    public var project: ErrandList?

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<ErrandItem> {
        let name = headingTitle ?? ""
        let projectID = project?.id
        let item = try await ErrandIntentRuntime.run { runtime -> ErrandItem in
            guard let projectID else { throw IntentFailure("needs_project") }
            return try runtime.library.createHeading(title: name, project: projectID)
        }
        return .result(value: item)
    }
}

public struct CreateProjectIntent: AppIntent {
    public static let title: LocalizedStringResource = LocalizedStringResource("intent.create_project.title", defaultValue: "Create Project")
    public static let description = IntentDescription(
        LocalizedStringResource("intent.create_project.description", defaultValue: "Creates a new project in Errand."))
    public static let openAppWhenRun = false

    @Parameter(title: LocalizedStringResource("intent.prop.title", defaultValue: "Title"))
    public var projectTitle: String?
    @Parameter(title: LocalizedStringResource("intent.param.area", defaultValue: "Area"))
    public var area: ErrandList?
    @Parameter(title: LocalizedStringResource("intent.prop.start", defaultValue: "Start"))
    public var start: ErrandStart?
    @Parameter(title: LocalizedStringResource("intent.prop.start_date", defaultValue: "Start Date"))
    public var startDate: Date?
    @Parameter(title: LocalizedStringResource("intent.prop.evening", defaultValue: "Evening"), default: false)
    public var evening: Bool
    @Parameter(title: LocalizedStringResource("intent.param.reminder_time", defaultValue: "Reminder Time"))
    public var reminderTime: String?
    @Parameter(title: LocalizedStringResource("intent.prop.deadline", defaultValue: "Deadline"))
    public var deadline: Date?
    @Parameter(title: LocalizedStringResource("intent.prop.tags", defaultValue: "Tags"))
    public var tags: [String]?
    @Parameter(title: LocalizedStringResource("intent.prop.status", defaultValue: "Status"))
    public var status: ErrandStatus?
    @Parameter(title: LocalizedStringResource("intent.prop.notes", defaultValue: "Notes"))
    public var notes: String?

    public init() {}

    public func perform() async throws -> some IntentResult & ReturnsValue<ErrandItem> {
        let input = CreateProjectInput(title: projectTitle, notes: notes, area: area?.id, start: start,
                                       startDate: startDate, evening: evening, reminderTime: reminderTime,
                                       deadline: deadline, tags: tags ?? [], status: status)
        let item = try await ErrandIntentRuntime.run { try $0.library.createProject(input) }
        return .result(value: item)
    }
}
