// N43：Find Items（Things 支持文章 9596775）和三条补齐的命令。规则全在核心的 find.rs / ops.rs，
// 这里只做类型转换：绝对时刻 ↔ 毫秒、提醒的本地墙上时间、标签名 → ID 由调用方先解析。
// 界面上的搜索（search / fullSearch / searchPage）一行没改。

import ErrandCore
import ErrandStore
import Foundation

/// Find Items 的筛选。nil 的字段不筛；标签给 ID。上限 500（Things 一样）。
public struct FindItemsQuery: Equatable, Sendable {
    public enum Kind: String, Equatable, Sendable { case todo, heading, project, area }
    public enum Start: String, Equatable, Sendable { case onDate = "on_date", anytime, someday }
    /// 八种排序，都是升序，没有值的排在最后。nil 是库里的手动顺序。
    public enum Sort: String, Equatable, Sendable {
        case title, start, reminder, deadline, completion, creation, modification, random
    }

    /// 绝对时刻的区间，两端都含；两端相同就是「等于这一刻」。
    public struct Range: Equatable, Sendable {
        public var from: Date?
        public var to: Date?
        public init(from: Date? = nil, to: Date? = nil) {
            self.from = from
            self.to = to
        }
    }

    public var kind: Kind?
    public var title: String?
    public var notes: String?
    public var parentID: String?
    public var isInbox: Bool?
    public var start: Start?
    public var startDate: LocalDay?
    /// 今晚（开始日是今天且标了今晚）。
    public var evening: Bool?
    /// 提醒的区间：核心里提醒是「开始日 + 本地时刻」，所以按本地墙上时间比较。
    public var reminder: Range?
    public var deadline: LocalDay?
    public var tagID: String?
    /// 直接打上的或从领域、项目继承的（Things 的 All Matching Tags）。
    public var allMatchingTagID: String?
    public var status: TaskStatus?
    public var completion: Range?
    public var isLogged: Bool?
    public var creation: Range?
    public var modification: Range?
    public var id: String?
    public var sort: Sort?
    public var limit: Int

    public init(kind: Kind? = nil, title: String? = nil, notes: String? = nil, parentID: String? = nil,
                isInbox: Bool? = nil, start: Start? = nil, startDate: LocalDay? = nil, evening: Bool? = nil,
                reminder: Range? = nil, deadline: LocalDay? = nil, tagID: String? = nil,
                allMatchingTagID: String? = nil, status: TaskStatus? = nil, completion: Range? = nil,
                isLogged: Bool? = nil, creation: Range? = nil, modification: Range? = nil, id: String? = nil,
                sort: Sort? = nil, limit: Int = 500) {
        self.kind = kind
        self.title = title
        self.notes = notes
        self.parentID = parentID
        self.isInbox = isInbox
        self.start = start
        self.startDate = startDate
        self.evening = evening
        self.reminder = reminder
        self.deadline = deadline
        self.tagID = tagID
        self.allMatchingTagID = allMatchingTagID
        self.status = status
        self.completion = completion
        self.isLogged = isLogged
        self.creation = creation
        self.modification = modification
        self.id = id
        self.sort = sort
        self.limit = limit
    }
}

public extension CoreTaskStore {
    // MARK: Find Items（N43）

    /// 命中的 ID，顺序就是结果顺序。只读。
    func findItems(_ query: FindItemsQuery) throws -> [TaskID] {
        try Self.wrap { try core.findItems(query: Self.ffiFind(query)) }
    }

    // MARK: 补齐的三条命令（N43）

    /// 彻底删除这几项（Things 的 Delete Items › Delete Immediately）：项目连同子项、分组标题连同组里的项，
    /// 领域忽略。一步撤销（和清空垃圾箱一样）。
    func deleteForever(_ ids: [TaskID]) throws { try execute(.deleteForever(ids: ids)) }

    /// 改完成（取消）的时间：只改已关闭的项。日志按关闭日分组，所以这一项会挪到 `at` 那天的组里。
    func setCompletionDate(_ ids: [TaskID], to at: Date) throws {
        try execute(.setCompletionDate(ids: ids, at: Self.millis(at), day: Self.localDay(of: at).description))
    }

    /// 改创建时间：不影响任何分组。
    func setCreationDate(_ ids: [TaskID], to at: Date) throws {
        try execute(.setCreationDate(ids: ids, at: Self.millis(at)))
    }

    // MARK: 转换

    static func millis(_ date: Date) -> Int64 { Int64((date.timeIntervalSince1970 * 1000).rounded()) }

    static func localDay(of date: Date) -> LocalDay {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return LocalDay(year: c.year ?? 1970, month: c.month ?? 1, day: c.day ?? 1)
    }

    /// 本地墙上时间 `YYYY-MM-DDTHH:MM`（定长，核心直接比字符串）。
    static func localStamp(_ date: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: date)
        return String(format: "%04d-%02d-%02dT%02d:%02d", c.year ?? 1970, c.month ?? 1, c.day ?? 1,
                      c.hour ?? 0, c.minute ?? 0)
    }

    // DTO → FFI 枚举（N58 输出侧类型化后，Find 的四个筛选入参也跟着穷尽映射）。
    static func findKind(_ k: FindItemsQuery.Kind) -> FfiFindKind {
        switch k {
        case .todo: .todo
        case .heading: .heading
        case .project: .project
        case .area: .area
        }
    }

    static func findStart(_ s: FindItemsQuery.Start) -> FfiFindStart {
        switch s {
        case .onDate: .onDate
        case .anytime: .anytime
        case .someday: .someday
        }
    }

    static func findSort(_ s: FindItemsQuery.Sort) -> FfiFindSort {
        switch s {
        case .title: .title
        case .start: .start
        case .reminder: .reminder
        case .deadline: .deadline
        case .completion: .completion
        case .creation: .creation
        case .modification: .modification
        case .random: .random
        }
    }

    static func ffiFind(_ q: FindItemsQuery) -> FfiFindQuery {
        FfiFindQuery(
            kind: q.kind.map(findKind), title: q.title, notes: q.notes, parentId: q.parentID,
            isInbox: q.isInbox, start: q.start.map(findStart), startDate: q.startDate?.description,
            evening: q.evening,
            reminderFrom: q.reminder?.from.map(localStamp), reminderTo: q.reminder?.to.map(localStamp),
            deadline: q.deadline?.description, tag: q.tagID, allMatchingTags: q.allMatchingTagID,
            status: q.status.map(itemStatus),
            completionFrom: q.completion?.from.map(millis), completionTo: q.completion?.to.map(millis),
            isLogged: q.isLogged,
            creationFrom: q.creation?.from.map(millis), creationTo: q.creation?.to.map(millis),
            modificationFrom: q.modification?.from.map(millis), modificationTo: q.modification?.to.map(millis),
            id: q.id, sort: q.sort.map(findSort), limit: UInt32(max(0, min(q.limit, 500))))
    }
}