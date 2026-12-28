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

    /// N43：Sort by、日期区间、All Matching Tags、Evening、ID。
    public var sortBy: ErrandFindSort?
    public var evening: Bool?
    public var id: String?
    public var allMatchingTags: String?
    public var creationFrom: Date?
    public var creationTo: Date?
    public var modificationFrom: Date?
    public var modificationTo: Date?
    public var completionFrom: Date?
    public var completionTo: Date?
    public var reminderFrom: Date?
    public var reminderTo: Date?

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
    case completionDate = "completion_date", creationDate = "creation_date"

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
        .completionDate: DisplayRepresentation(title: LocalizedStringResource("intent.prop.completion_date", defaultValue: "Completion Date")),
        .creationDate: DisplayRepresentation(title: LocalizedStringResource("intent.prop.creation_date", defaultValue: "Creation Date")),
    ]
}

@MainActor
public final class IntentLibrary {
    public let store: CoreTaskStore
    /// Things 的 Find Items 最多返回 500 项。
    public static let findLimit = 500

    public init(store: CoreTaskStore) {
        self.store = store
    }

    // MARK: 日期

    func day(of date: Date) -> LocalDay {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return LocalDay(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    func date(of day: LocalDay, time: String? = nil) -> Date {
        var c = DateComponents()
        c.year = day.year; c.month = day.month; c.day = day.day
        let parts = (time ?? "").split(separator: ":").compactMap { Int($0) }
        c.hour = parts.first ?? 0
        c.minute = parts.count > 1 ? parts[1] : 0
        return Calendar.current.date(from: c) ?? Date()
    }

    /// `HH:MM`（Things 的 Reminder Time 也认 12 小时制，交给核心的日期解析）。
    func reminderText(_ text: String?) -> String? {
        guard let text = text?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        let parsed = try? store.parseDate(text)
        if let time = parsed?.reminderTime { return time }
        let parts = text.split(separator: ":").compactMap { Int($0) }
        guard let hour = parts.first, (0...23).contains(hour) else { return nil }
        let minute = parts.count > 1 ? parts[1] : 0
        guard (0...59).contains(minute) else { return nil }
        return String(format: "%02d:%02d", hour, minute)
    }

    // MARK: 读

    /// 全部项目（侧边栏的、以后的、已归档的），按 ID 去重。
    func projects() throws -> [String: ProjectSummary] {
        let sidebar = try store.sidebar()
        var out: [String: ProjectSummary] = [:]
        for p in sidebar.projects + sidebar.laterProjects { out[p.id] = p }
        for row in try rows(.allProjects) where row.isProject {
            if out[row.id] == nil {
                let areaID: String? = if case .area(let a) = row.container { a } else { nil }
                out[row.id] = ProjectSummary(id: row.id, title: row.title, areaID: areaID,
                                             openCount: 0, doneCount: 0, deadline: row.deadline,
                                             isSomeday: row.when == .someday, isClosed: row.status != .open)
            }
        }
        return out
    }

    func areas() throws -> [AreaSummary] { try store.sidebar().areas }

    /// 分组标题只能按项目读（核心没有按 ID 读一个标题的接口），这里建一次索引。
    func headingIndex() throws -> [String: HeadingInfo] {
        var out: [String: HeadingInfo] = [:]
        for id in try projects().keys {
            for heading in try store.headings(in: id) { out[heading.id] = heading }
        }
        return out
    }

    func tagTitles() throws -> [String: String] {
        var out: [String: String] = [:]
        for tag in try store.tags() { out[tag.id] = tag.title }
        return out
    }

    func rows(_ view: ViewID) throws -> [TaskRow] {
        try store.page(view, filter: ListFilter(tag: nil, hideLater: false)).result.sections.flatMap(\.rows)
    }

    public func item(_ id: String) throws -> ErrandItem {
        if let info = try? store.itemInfo(id) {
            let row = try? store.task(id)
            let titles = try tagTitles()
            let checklist = (try? store.checklist(of: id)) ?? []
            let when = row?.when ?? .anytime
            let start: ErrandStart
            var startDate: Date?
            var isInbox = false
            switch when {
            case .inbox: start = .anytime; isInbox = true
            case .anytime: start = .anytime
            case .someday: start = .someday
            case .on(let day, _): start = .onDate; startDate = date(of: day)
            }
            let parentID: String? = switch row?.container ?? .none {
            case .none: nil
            case .project(let p): p
            case .area(let a): a
            }
            return ErrandItem(
                id: id, title: row?.title ?? info.title, kind: info.isProject ? .project : .todo,
                notes: row?.notes ?? "", checklist: checklist.map(\.title).joined(separator: "\n"),
                tags: (row?.tagIDs ?? []).compactMap { titles[$0] },
                allMatchingTags: ((row?.tagIDs ?? []) + (row?.inheritedTagIDs ?? [])).compactMap { titles[$0] },
                status: ErrandStatus(info.status), start: start, startDate: startDate,
                isEvening: row?.isEveningToday ?? false,
                reminderDate: row?.reminderTime.flatMap { time in startDate.map { date(of: day(of: $0), time: time) } },
                deadline: row?.deadline.map { date(of: $0) },
                isInbox: isInbox, isLogged: row?.isLogged ?? (info.loggedAt != nil),
                parentID: parentID, headingID: row?.headingID,
                creationDate: info.createdAt, modificationDate: info.updatedAt, completionDate: info.closedAt)
        }
        if let heading = try headingIndex()[id] {
            return ErrandItem(id: id, title: heading.title, kind: .heading,
                              status: heading.isArchived ? .completed : .open,
                              isLogged: heading.isArchived, parentID: heading.projectID)
        }
        if let area = try areas().first(where: { $0.id == id }) {
            let titles = try tagTitles()
            let names = area.tagIDs.compactMap { titles[$0] }
            return ErrandItem(id: id, title: area.title, kind: .area, tags: names, allMatchingTags: names)
        }
        throw IntentFailure("not_found", id)
    }

    public func todayItems() throws -> [ErrandItem] {
        try rows(.today).map { try item($0.id) }
    }

    /// 全部项：各聚合列表 + 每个项目、领域自己的页（含以后的项）+ 分组标题 + 领域。
    /// 核心没有「列出全部项」的查询，这里按列表取并集，按 ID 去重。
    public func allItems() throws -> [ErrandItem] {
        var seen = Set<String>()
        var out: [ErrandItem] = []
        func add(_ id: String) throws {
            guard !seen.contains(id) else { return }
            seen.insert(id)
            out.append(try item(id))
        }
        for view in [ViewID.inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash, .repeating] {
            for row in try rows(view) { try add(row.id) }
        }
        for id in try projects().keys {
            try add(id)
            for row in try rows(.project(id)) { try add(row.id) }
        }
        for area in try areas() {
            try add(area.id)
            for row in try rows(.area(area.id)) { try add(row.id) }
        }
        for id in try headingIndex().keys { try add(id) }
        return out
    }

    public func search(_ text: String) throws -> [SearchResult] {
        try store.fullSearch(text).filter { $0.kind != "tag" }
    }

    // MARK: 清单

    /// Things 的 List：内置列表（侧边栏的 + 快速查找能去的）、领域、项目、标签。
    /// `notes`、`trash` 是 Errand 自己的两页。
    public static let builtInLists: [(ViewID, String)] = [
        (.inbox, "view.inbox"), (.today, "view.today"), (.upcoming, "view.upcoming"),
        (.anytime, "view.anytime"), (.someday, "view.someday"), (.logbook, "view.logbook"),
        (.tomorrow, "jump.tomorrow"), (.deadlines, "jump.deadlines"), (.repeating, "jump.repeating"),
        (.allProjects, "jump.all_projects"), (.loggedProjects, "jump.logged_projects"),
        (.notes, "jump.notes"), (.trash, "view.trash"),
    ]

    public func lists() throws -> [ErrandList] {
        var out = Self.builtInLists.map { ErrandList(id: $0.0.description, title: L10n[$0.1]) }
        let sidebar = try store.sidebar()
        out += sidebar.areas.map { ErrandList(id: "area:\($0.id)", title: $0.title) }
        for project in try projects().values.sorted(by: { $0.title < $1.title }) {
            out.append(ErrandList(id: "project:\(project.id)", title: project.title))
        }
        out += (try store.tags()).map { ErrandList(id: "tag:\($0.id)", title: $0.title) }
        return out
    }

    public func lists(matching text: String) throws -> [ErrandList] {
        let needle = Self.fold(text)
        guard !needle.isEmpty else { return try lists() }
        return try lists().filter { Self.fold($0.title).contains(needle) || Self.fold($0.id).contains(needle) }
    }

    /// 搜索用的折叠：大小写、全角、重音不论（和快速查找同一套想法）。
    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
    }

    public func resolveList(_ key: String) throws -> ViewID {
        if let view = ViewID(key: key) { return view }
        let folded = Self.fold(key)
        if let match = try lists().first(where: { Self.fold($0.title) == folded }) {
            return ViewID(key: match.id) ?? .today
        }
        throw IntentFailure("unknown_list", key)
    }

    public func tagID(named name: String?) throws -> String? {
        guard let name = name?.trimmingCharacters(in: .whitespaces), !name.isEmpty else { return nil }
        let tags = try store.tags()
        if let byID = tags.first(where: { $0.id == name }) { return byID.id }
        let folded = Self.fold(name)
        if let byTitle = tags.first(where: { Self.fold($0.title) == folded }) { return byTitle.id }
        throw IntentFailure("unknown_tag", name)
    }

    /// 标签名或 ID → ID；库里没有的名字返回 nil（调用方决定新建还是报错）。
    func existingTag(_ name: String) throws -> String? {
        let tags = try store.tags()
        if let byID = tags.first(where: { $0.id == name }) { return byID.id }
        let folded = Self.fold(name)
        return tags.first { Self.fold($0.title) == folded }?.id
    }

    // MARK: 新建

    /// 目的清单 + Start → 交给核心的 list 和 when。内置列表没有「归属」，换成对应的排期。
    func destination(_ input: CreateToDoInput) throws -> (list: String?, when: When?, project: String?) {
        var listID: String?
        var project: String?
        var implied: When?
        if let key = input.list {
            switch try resolveList(key) {
            case .project(let id): listID = id
            case .area(let id): listID = id
            case .heading(let id): listID = id
            case .inbox: implied = .inbox
            case .anytime: implied = .anytime
            case .someday: implied = .someday
            case .today: implied = .on(store.today, evening: false)
            case .tomorrow: implied = .on(store.today.adding(days: 1), evening: false)
            case .day(let d): implied = .on(d, evening: false)
            default: throw IntentFailure("cannot_create_here", key)
            }
        }
        if let headingID = input.heading {
            guard let heading = try headingIndex()[headingID] else { throw IntentFailure("not_found", headingID) }
            if let listID, listID != heading.projectID {
                throw IntentFailure("heading_project_mismatch")
            }
            listID = headingID
            project = heading.projectID
        }
        return (listID, try schedule(start: input.start, startDate: input.startDate, evening: input.evening) ?? implied, project)
    }

    /// Start / Start Date / Evening → When。On Date 没给日期就是今天；Evening 只在今天成立（Things）。
    func schedule(start: ErrandStart?, startDate: Date?, evening: Bool) throws -> When? {
        switch start {
        case nil: return nil
        case .anytime: return .anytime
        case .someday: return .someday
        case .onDate:
            let day = startDate.map { self.day(of: $0) } ?? store.today
            return .on(day, evening: evening && day == store.today)
        }
    }

    /// 清单的一行：Things 认 `- [ ]`、`- [x]`、`- [~]`；Errand 的清单只有完成/未完成，取消按完成存。
    static func checklistLine(_ line: String) -> (title: String, done: Bool) {
        var text = line.trimmingCharacters(in: .whitespaces)
        var done = false
        for prefix in ["- [x]", "- [X]", "- [~]", "- [ ]"] where text.hasPrefix(prefix) {
            done = prefix != "- [ ]"
            text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return (text, done)
    }

    public func createToDo(_ input: CreateToDoInput) throws -> ErrandItem {
        let title = (input.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw IntentFailure("needs_title") }
        let target = try destination(input)
        let lines = input.checklist.map(Self.checklistLine).filter { !$0.title.isEmpty }
        var known: [String] = []
        var fresh: [String] = []
        for name in input.tags {
            if let id = try existingTag(name) { known.append(id) } else if !name.trimmingCharacters(in: .whitespaces).isEmpty {
                fresh.append(name.trimmingCharacters(in: .whitespaces))
            }
        }
        let id = try store.quickEntry(title: title, notes: input.notes ?? "", list: target.list, when: target.when,
                                      reminder: reminderText(input.reminderTime),
                                      deadline: input.deadline.map { day(of: $0) },
                                      tags: known, newTags: fresh, checklist: lines.map(\.title))
        if let status = input.status, status != .open {
            try store.setStatus([id], status.taskStatus)
        }
        let done = lines.filter(\.done).map(\.title)
        if !done.isEmpty {
            for item in try store.checklist(of: id) where done.contains(item.title) && !item.isDone {
                try store.toggleChecklist(item.id)
            }
        }
        return try item(id)
    }

    public func quickEntryDraft(_ input: CreateToDoInput) throws -> IntentQuickEntry {
        let target = try destination(input)
        var tags: [String] = []
        for name in input.tags {
            if let id = try existingTag(name) { tags.append(id) }
        }
        return IntentQuickEntry(title: (input.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines),
                                notes: input.notes ?? "", when: target.when,
                                reminder: reminderText(input.reminderTime),
                                deadline: input.deadline.map { day(of: $0) }, tags: tags,
                                checklist: input.checklist.map { Self.checklistLine($0).title }.filter { !$0.isEmpty },
                                list: target.list, listProject: target.project)
    }

    public func createProject(_ input: CreateProjectInput) throws -> ErrandItem {
        let title = (input.title ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { throw IntentFailure("needs_title") }
        var areaID: String?
        if let key = input.area {
            guard case .area(let id) = try resolveList(key) else { throw IntentFailure("needs_area", key) }
            areaID = id
        }
        let when = try schedule(start: input.start, startDate: input.startDate, evening: input.evening) ?? .anytime
        let id = try store.createProject(title, area: areaID, when: when)
        if let notes = input.notes, !notes.isEmpty { try store.edit(id, title: nil, notes: notes) }
        if let deadline = input.deadline { try store.setDeadline([id], day(of: deadline)) }
        if let time = reminderText(input.reminderTime) { try store.setReminder([id], time: time) }
        try applyTags(input.tags, to: [id], operation: .add)
        if let status = input.status, status != .open { try store.setStatus([id], status.taskStatus) }
        return try item(id)
    }

    public func createHeading(title: String, project: String) throws -> ErrandItem {
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw IntentFailure("needs_title") }
        guard case .project(let id) = try resolveList(project) else { throw IntentFailure("needs_project", project) }
        let heading = try store.createHeading(name, in: id)
        return try item(heading)
    }

    // MARK: 查找

    /// 筛选、排序、上限都在核心（`find.rs`）：这里只把动作的参数换成查询，再按 ID 读各项的属性。
    /// 标签名先解析成 ID（库里没有的名字报错，和 N41 一样）。
    public func find(_ input: FindItemsInput) throws -> [ErrandItem] {
        func range(_ from: Date?, _ to: Date?) -> FindItemsQuery.Range? {
            (from != nil || to != nil) ? FindItemsQuery.Range(from: from, to: to) : nil
        }
        let query = FindItemsQuery(
            kind: input.kind.map { FindItemsQuery.Kind(rawValue: $0.rawValue) ?? .todo },
            title: input.title, notes: input.notes, parentID: input.parentID, isInbox: input.isInbox,
            start: input.start.map { FindItemsQuery.Start(rawValue: $0.rawValue) ?? .anytime },
            startDate: input.startDate.map { day(of: $0) }, evening: input.evening,
            reminder: range(input.reminderFrom, input.reminderTo),
            deadline: input.deadline.map { day(of: $0) },
            tagID: try input.tag.flatMap { try tagID(named: $0) },
            allMatchingTagID: try input.allMatchingTags.flatMap { try tagID(named: $0) },
            status: input.status?.taskStatus,
            completion: range(input.completionFrom, input.completionTo), isLogged: input.isLogged,
            creation: range(input.creationFrom, input.creationTo),
            modification: range(input.modificationFrom, input.modificationTo), id: input.id,
            sort: input.sortBy.map { FindItemsQuery.Sort(rawValue: $0.rawValue) ?? .title },
            limit: input.limit ?? Self.findLimit)
        return try store.findItems(query).map { try item($0) }
    }

    // MARK: 编辑

    /// 标签的加、减、清空、替换。名字不存在时新建（和快速添加一样）。
    func applyTags(_ names: [String], to ids: [TaskID], operation: ErrandEditOperation) throws {
        guard !ids.isEmpty else { return }
        var known: [String] = []
        var fresh: [String] = []
        for name in names {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty else { continue }
            if let id = try existingTag(trimmed) { known.append(id) } else { fresh.append(trimmed) }
        }
        switch operation {
        case .add, .set:
            if operation == .set {
                let all = try store.tags().map(\.id)
                try store.editTags(ids, add: [], remove: all)
            }
            if !known.isEmpty { try store.editTags(ids, add: known, remove: []) }
            for name in fresh { try store.createTag(name, on: ids) }
        case .remove, .removeAll:
            let remove = operation == .removeAll || names.isEmpty ? try store.tags().map(\.id) : known
            if !remove.isEmpty { try store.editTags(ids, add: [], remove: remove) }
        case .append, .prepend:
            throw IntentFailure("cannot_append_tags")
        }
    }

    public func edit(_ ids: [String], detail: ErrandEditDetail, operation: ErrandEditOperation,
                     value: String?) throws -> [ErrandItem] {
        guard !ids.isEmpty else { throw IntentFailure("needs_items") }
        let text = value ?? ""
        switch detail {
        case .title, .notes:
            for id in ids {
                let current = try item(id)
                let old = detail == .title ? current.title : current.notes
                let new = Self.combine(old, text, operation)
                if detail == .title { try store.edit(id, title: new, notes: nil) }
                else { try store.edit(id, title: nil, notes: new) }
            }
        case .parent:
            let view = try resolveList(text)
            switch view {
            case .project(let id): try store.move(ids, to: .project(id))
            case .area(let id): try store.move(ids, to: .area(id))
            case .heading(let id): try store.move(ids, toHeading: id)
            case .inbox: try store.move(ids, to: .inbox)
            default: throw IntentFailure("cannot_move_here", text)
            }
        case .start:
            let when = try whenValue(text)
            try store.setWhen(ids, when)
        case .reminderTime:
            if let time = reminderText(text) { try store.setReminder(ids, time: time) }
            else { try store.clearReminder(ids) }
        case .deadline:
            if text.trimmingCharacters(in: .whitespaces).isEmpty { try store.setDeadline(ids, nil) }
            else { try store.setDeadline(ids, try deadlineValue(text)) }
        case .tags:
            try applyTags(Self.splitList(text), to: ids, operation: operation)
        case .status:
            guard let status = ErrandStatus(rawValue: text.lowercased()) else { throw IntentFailure("unknown_status", text) }
            try store.setStatus(ids, status.taskStatus)
        case .completionDate, .creationDate:
            // Things 的 Edit Items 只「设为」：日期没有追加 / prepend 的说法。
            guard operation == .set else { throw IntentFailure("cannot_append_date") }
            let at = try dateValue(text)
            if detail == .completionDate { try store.setCompletionDate(ids, to: at) }
            else { try store.setCreationDate(ids, to: at) }
        case .checklist:
            for id in ids {
                let lines = Self.splitList(text).map(Self.checklistLine)
                let before = try store.checklist(of: id)
                if operation == .set {
                    for existing in before { try store.deleteChecklist(existing.id) }
                }
                let titles = lines.map(\.title).filter { !$0.isEmpty }
                guard !titles.isEmpty else { continue }
                try store.addChecklist(to: id, titles: titles, after: nil)
                // 核心的「加清单」只能加在末尾：插到开头要再把新行挪到原来的第一行前面。
                if operation == .prepend, let first = before.first {
                    let added = try store.checklist(of: id).filter { item in !before.contains { $0.id == item.id } }
                    for item in added { try store.moveChecklist(item.id, after: nil, before: first.id) }
                }
                for item in try store.checklist(of: id) where lines.first { $0.title == item.title }?.done == true && !item.isDone {
                    try store.toggleChecklist(item.id)
                }
            }
        }
        return try ids.map { try item($0) }
    }

    static func combine(_ old: String, _ new: String, _ operation: ErrandEditOperation) -> String {
        switch operation {
        case .append: old + new
        case .prepend: new + old
        default: new
        }
    }

    /// 逗号或换行分隔的一串（标签、清单项）。
    static func splitList(_ text: String) -> [String] {
        text.split(whereSeparator: { $0 == "," || $0 == "\n" || $0 == "\r" })
            .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Start 的值：`anytime` / `someday` / `on_date`，或自然语言、`YYYY-MM-DD`（核心的日期解析）。
    func whenValue(_ text: String) throws -> When {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let start = ErrandStart(rawValue: trimmed.lowercased()) {
            return try schedule(start: start, startDate: nil, evening: false) ?? .anytime
        }
        if trimmed.isEmpty { return .inbox }
        if let parsed = try? store.parseDate(trimmed), let when = parsed.when { return when }
        throw IntentFailure("unknown_date", text)
    }

    /// 日期 + 时刻（N43 的 Completion Date / Creation Date）：`YYYY-MM-DD[ HH:MM]`，
    /// 或自然语言（交给核心的日期解析，识别出的时刻当时间用）。
    func dateValue(_ text: String) throws -> Date {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty else { throw IntentFailure("unknown_date", text) }
        let parts = trimmed.split(separator: " ", maxSplits: 1).map(String.init)
        if let day = LocalDay(parts[0]) {
            return date(of: day, time: parts.count > 1 ? reminderText(parts[1]) : nil)
        }
        if let parsed = try? store.parseDate(trimmed), case .on(let day, _) = parsed.when {
            return date(of: day, time: parsed.reminderTime)
        }
        throw IntentFailure("unknown_date", text)
    }

    func deadlineValue(_ text: String) throws -> LocalDay {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let day = LocalDay(trimmed) { return day }
        if let candidate = store.dateCandidates(trimmed, deadline: true).first,
           case .on(let day, _) = candidate.when { return day }
        throw IntentFailure("unknown_date", text)
    }

    // MARK: 复制、删除

    /// 任务、笔记、分组标题、项目都交给同一条 `todo.duplicate`（N43 起核心也认分组标题）：
    /// 一次动作一步撤销。核心只返回第一份副本的 ID，其余按前后差集找。
    /// 前一份快照读失败就整条失败：差集算错会把别的项当成副本返回。
    public func duplicate(_ ids: [String]) throws -> [ErrandItem] {
        guard !ids.isEmpty else { throw IntentFailure("needs_items") }
        let before = Set(try allItems().map(\.id))
        try store.duplicate(ids)
        let added = try allItems().filter { !before.contains($0.id) }
        let made = Set(added.map(\.id))
        // Things 返回的是「传进去那几项的副本」，不是副本里面的东西：复制项目带出的分组和任务、
        // 复制分组带出的任务都不算。判据：所属（项目 / 领域 / 分组）本身不是这次新建的。
        let copies = added.filter { copy in
            !made.contains(copy.parentID ?? "") && !made.contains(copy.headingID ?? "")
        }
        return copies
    }

    /// Delete Immediately 关＝进垃圾箱，开＝彻底删除（N43）。领域两种都忽略（Things 一样）。
    public func delete(_ ids: [String], immediately: Bool) throws {
        guard !ids.isEmpty else { throw IntentFailure("needs_items") }
        let items = ids.filter { (try? item($0))?.kind != .area }
        guard !items.isEmpty else { return }
        if immediately { try store.deleteForever(items) } else { try store.delete(items) }
    }
}
