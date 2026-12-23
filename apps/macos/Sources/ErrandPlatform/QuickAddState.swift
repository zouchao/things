// 快速添加面板的状态机（design.md §4.5、ui-design §5.5、UX04）。纯 Swift，不依赖 AppKit：面板控制器把
// 显示请求、聚焦、输入、回车 / ⌘回车、Esc、丢弃和核心的返回结果交给它，按返回的动作操作窗口。
//
// 草稿：Esc 只隐藏面板，本次会话的标题、备注和撤回的识别都保留，再次唤起时原样回来；
// 保存成功或明确丢弃才清空（ui-design §11「只丢弃完全空白的草稿」）。草稿不落盘。
// N19：Things 的 Quick Entry 里还能设 When（带提醒）、标签、清单和截止日；这些也是草稿的一部分，规则同上。

import ErrandStore
import Foundation

/// 草稿里的一个标签：库里已有的（`id`），或在面板里新建、保存时才建的（`id` 为 nil）。
public struct QuickAddTag: Equatable, Sendable {
    public var id: String?
    public var title: String

    public init(id: String?, title: String) {
        self.id = id
        self.title = title
    }
}

/// 面板里正在写的一条任务。`ignored`：用户撤回的识别片段（UX10），保存时按纯文本处理。
/// `when`、`reminder`、`deadline`、`tags`、`checklist`：面板右下角四个图标设的值（N19）。
public struct QuickAddDraft: Equatable, Sendable {
    public var title: String
    public var notes: String
    public var ignored: [String]
    public var when: When?
    /// `HH:MM`，跟着 `when`（Jump Start 的「添加提醒」）。
    public var reminder: String?
    public var deadline: LocalDay?
    public var tags: [QuickAddTag]
    public var checklist: [String]

    public init(title: String = "", notes: String = "", ignored: [String] = [], when: When? = nil, reminder: String? = nil,
                deadline: LocalDay? = nil, tags: [QuickAddTag] = [], checklist: [String] = []) {
        self.title = title
        self.notes = notes
        self.ignored = ignored
        self.when = when
        self.reminder = reminder
        self.deadline = deadline
        self.tags = tags
        self.checklist = checklist
    }

    /// 标题和备注都空：核心不建（只设了字段也不行）。
    var hasNoText: Bool {
        title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && notes.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// 什么都没写、什么都没设。
    var isBlank: Bool {
        hasNoText && when == nil && deadline == nil && tags.isEmpty
            && checklist.allSatisfy { $0.trimmingCharacters(in: .whitespaces).isEmpty }
    }

    /// 交给核心的版本：标题和备注去掉首尾空白，空白的清单项丢掉。
    var trimmed: QuickAddDraft {
        var d = self
        d.title = title.trimmingCharacters(in: .whitespacesAndNewlines)
        d.notes = notes.trimmingCharacters(in: .whitespacesAndNewlines)
        d.checklist = checklist.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        return d
    }
}

public struct QuickAddState: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case hidden
        /// 已请求显示，输入框还没成为第一响应者。记下请求时刻用来测"到可输入"的耗时。
        case opening(requestedAt: TimeInterval)
        case editing
        /// 已把草稿交给核心，等它返回。期间再按回车不会重复创建。`keepOpen`：⌘回车。
        case creating(keepOpen: Bool)
    }

    public enum Effect: Equatable, Sendable {
        case none
        /// 显示面板、填入草稿（可能为空）并聚焦输入框
        case show(draft: QuickAddDraft)
        /// 面板已在屏幕上，只需重新聚焦
        case refocus
        case hide
        /// ⌘回车保存成功：清空输入框，面板留着写下一条
        case clearForNext
        case create(QuickAddDraft)
        /// 创建失败：保留输入，显示错误（design.md §2.1"写入失败保留草稿和错误"）
        case showError(String)
        /// 只设了 When、标签等，没有标题：不建，面板留着，焦点回标题（N19）。
        case needsTitle
    }

    public private(set) var phase: Phase = .hidden
    public private(set) var draft = QuickAddDraft()

    public init() {}

    public var hasDraft: Bool { !draft.isBlank }

    /// 有没有可丢的草稿：标题、备注或设过的字段（N19）不为空。撤回过的识别片段不单独算：
    /// 它总在标题里（标题里删掉它时 `edit` 一并忘掉），所以有它时标题必然不为空。
    public var canDiscard: Bool { !draft.isBlank }

    /// `prefill`：自动填充（⌃⌥Space）读到的内容；已有草稿时保留草稿，不覆盖。
    public mutating func requestShow(at time: TimeInterval, prefill: QuickAddDraft? = nil) -> Effect {
        guard phase == .hidden else { return .refocus }
        if let prefill, !canDiscard { draft = prefill }
        phase = .opening(requestedAt: time)
        return .show(draft: draft)
    }

    /// 输入框成为第一响应者。返回从请求显示到此刻的秒数；不是一次新的显示时返回 nil。
    public mutating func didFocusInput(at time: TimeInterval) -> TimeInterval? {
        guard case .opening(let requestedAt) = phase else { return nil }
        phase = .editing
        return time - requestedAt
    }

    /// 输入变化。撤回过、但已从标题里删掉的片段一并忘掉。
    public mutating func edit(title: String? = nil, notes: String? = nil) {
        if let title {
            draft.title = title
            draft.ignored.removeAll { !title.localizedCaseInsensitiveContains($0) }
        }
        if let notes { draft.notes = notes }
    }

    // N19：右下角四个图标设的值。
    public mutating func setWhen(_ when: When?, reminder: String?) {
        draft.when = when
        draft.reminder = when == nil ? nil : reminder
    }

    public mutating func setDeadline(_ day: LocalDay?) { draft.deadline = day }
    public mutating func setTags(_ tags: [QuickAddTag]) { draft.tags = tags }
    public mutating func setChecklist(_ items: [String]) { draft.checklist = items }

    /// 用户点了一个高亮片段：按纯文本保留（UX10）。
    public mutating func revert(_ text: String) {
        guard !draft.ignored.contains(text) else { return }
        draft.ignored.append(text)
    }

    /// 回车（`keepOpen` 为 ⌘回车）。空白草稿不建，直接隐藏。
    public mutating func submit(keepOpen: Bool = false) -> Effect {
        // opening 只用来量「到可输入」的耗时；面板没成为 key 窗口时（别的应用在前台）它可能一直停在这里。
        // 用户已经在输入框里打字、按回车，就说明输入已经到了：按编辑中处理。
        if case .opening = phase { phase = .editing }
        guard phase == .editing else { return .none }
        if draft.isBlank {
            draft = QuickAddDraft()
            phase = .hidden
            return .hide
        }
        if draft.hasNoText { return .needsTitle }
        phase = .creating(keepOpen: keepOpen)
        return .create(draft.trimmed)
    }

    public mutating func didCreate() -> Effect {
        guard case .creating(let keepOpen) = phase else { return .none }
        draft = QuickAddDraft()
        if keepOpen {
            phase = .editing
            return .clearForNext
        }
        phase = .hidden
        return .hide
    }

    public mutating func didFailToCreate(message: String) -> Effect {
        guard case .creating = phase else { return .none }
        phase = .editing
        return .showError(message)
    }

    /// Esc：隐藏，保留草稿（UX04）。
    public mutating func cancel() -> Effect {
        switch phase {
        case .opening, .editing:
            phase = .hidden
            return .hide
        case .hidden, .creating:
            return .none
        }
    }

    /// 明确丢弃草稿。面板开着就一并隐藏。
    public mutating func discard() -> Effect {
        draft = QuickAddDraft()
        switch phase {
        case .opening, .editing:
            phase = .hidden
            return .hide
        case .hidden, .creating:
            return .none
        }
    }
}
