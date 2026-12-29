// C3 的组织与搜索入口（T15、T16、T20、T21、T07、T26d、requirements §2.3 末尾）。只做类型转换，
// 规则全在核心的 organize.rs / search。

import ErrandCore
import ErrandStore
import Foundation

extension CoreTaskStore: ListOrganizing, RevisionReporting, TagEditing, HeadingCreating, NoteCreating {
    public func checklistLines(fromPaste text: String, into target: PasteTarget) -> [String]? {
        Self.checklistLines(fromPaste: text, into: target)
    }
}

public extension CoreTaskStore {
    // MARK: 清单（T15）

    func checklist(of item: TaskID) throws -> [ChecklistItem] {
        try Self.wrap { try core.checklist(item: item) }.map { ChecklistItem(id: $0.id, title: $0.title, isDone: $0.done) }
    }

    /// 新增一项或多项（粘贴多行是一个撤销组）；`after` 为 nil 放到末尾。返回第一项的 ID。
    @discardableResult
    func addChecklist(to item: TaskID, titles: [String], after: String?) throws -> String? {
        try execute(.addChecklist(item: item, after: after, titles: titles)).createdId
    }

    func renameChecklist(_ id: String, to title: String) throws { try execute(.editChecklist(id: id, title: title)) }
    func toggleChecklist(_ id: String) throws { try execute(.toggleChecklist(id: id)) }
    func deleteChecklist(_ id: String) throws { try execute(.deleteChecklist(id: id)) }

    func moveChecklist(_ id: String, after: String?, before: String?) throws {
        try execute(.reorderChecklist(id: id, after: after, before: before))
    }

    /// 粘贴列表变成清单（ui-design.md §5.19）；nil 表示照常粘贴文本。
    nonisolated static func checklistLines(fromPaste text: String, into target: PasteTarget) -> [String]? {
        (try? checklistLinesFromPaste(text: text, target: Self.pasteTarget(target))) ?? nil
    }

    // MARK: 标签（T16）

    func tags() throws -> [TagInfo] {
        try Self.wrap { try core.tags() }.map { TagInfo(id: $0.id, title: $0.title, parentID: $0.parentId, shortcut: $0.shortcut) }
    }

    @discardableResult
    func createTag(_ title: String, parent: String? = nil) throws -> String {
        guard let id = try execute(.createTag(title: title, parent: parent)).createdId else {
            throw StoreError.invalid("tag was not created")
        }
        return id
    }

    /// 新库的默认标签（G2）：每个库只建一次，用户删掉后不再出现。`names` 用界面语言。返回新建的个数。
    @discardableResult
    func seedDefaultTags(_ names: [String]) throws -> Int {
        try Self.wrap { try core.seedDefaultTags(titles: names) }.count
    }

    /// 新建标签并加到这些项上，一个撤销组（G2，标签编辑器里输入新名字回车）。返回标签 ID。
    @discardableResult
    func createTag(_ title: String, on ids: [TaskID]) throws -> String {
        guard let id = try execute(.createTagOn(title: title, ids: ids)).createdId else {
            throw StoreError.invalid("tag was not created")
        }
        return id
    }

    func renameTag(_ id: String, to title: String) throws { try execute(.renameTag(id: id, title: title)) }
    func setTagParent(_ id: String, parent: String?) throws { try execute(.setTagParent(id: id, parent: parent)) }
    func setTagShortcut(_ id: String, _ shortcut: String?) throws { try execute(.setTagShortcut(id: id, shortcut: shortcut)) }
    func deleteTag(_ id: String) throws { try execute(.deleteTag(id: id)) }

    /// 多选加减标签（UX09）：只改列出的标签，一个撤销组，任一失败整组回滚。
    func editTags(_ ids: [TaskID], add: [String], remove: [String]) throws {
        try execute(.setTags(ids: ids, add: add, remove: remove))
    }

    /// ⌃ + 标签快捷键。
    func toggleTag(_ tag: String, on ids: [TaskID]) throws { try execute(.toggleTag(ids: ids, tag: tag)) }

    func tagStates(_ ids: [TaskID]) throws -> [TagState] {
        try Self.wrap { try core.tagStates(ids: ids) }.map { TagState(tagID: $0.tagId, isMixed: $0.mixed) }
    }

    // MARK: 分组标题（T07、design.md §4.9）

    func headings(in project: String) throws -> [HeadingInfo] {
        try Self.wrap { try core.headings(project: project) }.map {
            HeadingInfo(id: $0.id, projectID: $0.projectId, title: $0.title, isArchived: $0.archived,
                        open: Int($0.open), total: Int($0.total), version: $0.version)
        }
    }

    /// 整组拖动：只改分组标题的顺序，组内任务不变。
    func moveHeading(_ id: String, after: String?, before: String?) throws {
        try execute(.reorderHeading(id: id, after: after, before: before))
    }

    func renameHeading(_ id: String, to title: String) throws { try execute(.renameHeading(id: id, title: title)) }

    /// 分组里还有未关闭任务时必须给 `remaining`。
    func archiveHeading(_ id: String, remaining: RemainingChoice?) throws {
        try execute(.archiveHeading(id: id, remaining: remaining.map(Self.remaining)))
    }

    func restoreHeading(_ id: String) throws { try execute(.restoreHeading(id: id)) }

    /// 转换为项目（保留所属领域），返回新项目 ID。
    @discardableResult
    func convertHeading(_ id: String) throws -> String {
        guard let project = try execute(.convertHeading(id: id)).createdId else { throw StoreError.invalid("not converted") }
        return project
    }

    /// 任务转换为项目（N12）：同一个 ID 变成项目，清单项按顺序变成里面的任务（勾过的已完成）。
    /// 几个一起转（N33）也是一个撤销组；有一个不能转就都不转。
    func convertToProjects(_ ids: [TaskID]) throws {
        try execute(.convertTodo(ids: ids))
    }

    /// 任务转换为笔记（N31）：同一个 ID，清单写进备注，截止日期和提醒清掉，一个撤销组。
    func convertToNote(_ ids: [TaskID]) throws { try execute(.convertToNote(ids: ids)) }

    /// 笔记转换为任务。
    func convertToTodo(_ ids: [TaskID]) throws { try execute(.convertToTodo(ids: ids)) }

    // MARK: 关闭项目（requirements §2.3 末尾）

    /// 关闭这些项会留下的未关闭子项合计；批量时只问一次。
    func openChildren(_ ids: [TaskID]) throws -> Int {
        Int(try Self.wrap { try core.openChildren(ids: ids) })
    }

    /// 完成或取消，带上剩余子项的处理；整个关闭是一个撤销组。
    func close(_ ids: [TaskID], _ status: TaskStatus, remaining: RemainingChoice?) throws {
        try execute(.close(ids: ids, status: Self.itemStatus(status), remaining: remaining.map(Self.remaining)))
    }

    // MARK: 垃圾箱（T21）

    func emptyTrashPreview() throws -> (items: Int, headings: Int) {
        let p = try Self.wrap { try core.emptyTrashPreview() }
        return (Int(p.items), Int(p.headings))
    }

    /// 永久删除。界面先确认（不可撤销的提示由界面给出）。
    func emptyTrash() throws { try execute(.emptyTrash) }

    // MARK: 列表页（T16 筛选、T26d 隐藏以后的项）

    func page(_ view: ViewID, filter: ListFilter) throws -> ListPage {
        // 「重复」列表（I4）不是核心的视图键：标签筛选不适用，直接用它自己的查询。
        if view == .repeating || view == .allProjects { return ListPage(result: try query(view), tags: [], hiddenLater: 0) }
        let p = try Self.wrap { try core.listPage(key: Self.pageKey(view), tags: filter.tags, hideLater: filter.hideLater) }
        let today = self.today
        let result = ViewResult(view: view, title: try title(of: view), sections: p.sections.map { Self.section($0, today: today) })
        return ListPage(result: result, tags: p.tags, hiddenLater: Int(p.hiddenLater))
    }

    func hideLater() throws -> Bool { try Self.wrap { try core.hideLater() } }
    func setHideLater(_ hide: Bool) throws { try Self.wrap { try core.setHideLater(hide: hide) } }

    // MARK: 搜索（T20、T20b）

    /// Quick Find：活动标题，领域、项目、分组标题、标签、最多 8 条任务。可在后台线程调用。
    nonisolated func search(_ query: String) throws -> [SearchResult] {
        try Self.wrap { try core.search(query: query, scope: .quickFind) }.map(Self.result)
    }

    /// 继续搜索：标题、备注、清单、标签名和日志，不含垃圾箱。可在后台线程调用。
    nonisolated func fullSearch(_ query: String) throws -> [SearchResult] {
        try Self.wrap { try core.search(query: query, scope: .full) }.map(Self.result)
    }

    /// 继续搜索的结果页（K4）：筛选条里的标签（含从领域、项目继承的）和按 `tags` 交集筛过的结果（N44）。
    func searchPage(_ query: String, tags: [String]) throws -> (tags: [String], results: [SearchResult]) {
        let page = try Self.wrap { try core.searchPage(query: query, scope: .full, tags: tags) }
        return (page.tags, page.hits.map(Self.result))
    }

    nonisolated static func ranges(_ r: [FfiTextRange]) -> [NSRange] {
        r.map { NSRange(location: Int($0.start), length: Int($0.len)) }
    }

    nonisolated static func result(_ h: FfiSearchHit) -> SearchResult {
        SearchResult(id: h.id, kind: searchKind(from: h.kind), title: h.title, isDone: h.status != .open, inTitle: h.inTitle,
                     projectID: h.projectId, isLogged: h.logged, titleRanges: ranges(h.titleRanges),
                     snippet: h.snippet, snippetRanges: ranges(h.snippetRanges))
    }
}

// MARK: 移动菜单（I2）

extension CoreTaskStore: TargetMoving {
    /// 收件箱、无项目、领域、项目、分组标题：一个 `todo.move`。新建项目：`project.create` 带 `ids`，
    /// 建项目和移进去是同一个撤销组，返回项目 ID。
    @discardableResult
    public func move(_ ids: [TaskID], toTarget target: MoveTarget) throws -> String? {
        let to: FfiListTarget
        switch target {
        case .inbox: to = .inbox
        case .noProject: to = .noList
        case .area(let a): to = .area(id: a)
        case .project(let p): to = .project(id: p)
        case .heading(let h, _): to = .heading(id: h)
        case .newProject(let title):
            guard let id = try execute(.createProjectWith(title: title, ids: ids)).createdId else {
                throw StoreError.invalid("blank project title")
            }
            return id
        }
        try execute(.move(ids: ids, to: to))
        return nil
    }

    /// 分组 ··· 菜单的「移动」：分组连同任务移到另一个项目末尾，返回分组的新 ID。
    @discardableResult
    public func moveHeading(_ id: String, toProject project: String) throws -> String {
        guard let moved = try execute(.moveHeading(id: id, project: project)).createdId else {
            throw StoreError.invalid("heading did not move")
        }
        return moved
    }
}

extension CoreTaskStore: TaskReading {}

extension CoreTaskStore: ItemCopying {}

extension CoreTaskStore: SidebarOrdering {}
