// 按焦点上下文分派按键（ui-design.md §7 规则 1）：输入法组合 → 文本编辑 → 最上层弹窗 → 列表 → 窗口，
// 第一层认领后不再往下传，一次按键只消费一次。纯 Swift，AppKit 只负责把 NSEvent 和焦点状态交进来。

import Foundation

public struct KeyPress: Equatable, Sendable {
    public let key: Key
    public let modifiers: Modifiers
    /// 按键产生的文字（NSEvent.characters），Type Travel 用它；测试里可省略。
    public let text: String?

    public init(key: Key, modifiers: Modifiers = [], text: String? = nil) {
        self.key = key
        self.modifiers = modifiers
        self.text = text
    }

    var chord: KeyChord { KeyChord(key, modifiers) }
}

/// 当前显示的列表。决定"日志、垃圾箱中置灰""只在项目视图出现"等可用条件（ui-design.md §5.12）。
public enum ListKind: String, Sendable, CaseIterable {
    case inbox, today, upcoming, anytime, someday, logbook, trash, project, area
    /// 只列一天的页：明天、某一天（N34）。
    case day
    /// 快速查找打开的只读过滤视图（ui-design.md §5.13）。
    case filtered
}

public enum PopoverKind: String, Sendable {
    case quickFind, jumpStart, deadline, move, navigation, tags, repeatPicker, info
}

public struct FocusContext: Equatable, Sendable, CustomStringConvertible {
    public var view: ListKind
    public var selectionCount: Int
    /// 主列表持有焦点（不是侧边栏、不是工具栏）。
    public var listFocused: Bool
    /// 第一响应者是文本输入（卡片标题、备注、弹窗里的过滤框）。
    public var isTextEditing: Bool
    /// 输入法正在组字（`NSTextInputClient.hasMarkedText()`）。
    public var isComposing: Bool
    /// 最上层弹窗；没有为 nil。
    public var popover: PopoverKind?
    /// 剪贴板里有 ⌘C 拷贝的 Errand 任务（`app.errand.ids`）：⌥⌘V 才可用。
    public var pasteboardHasItems: Bool
    /// 选中项不能设重复的原因（I4，Things）：副本、重复项目里的任务。窗口按选中的行算好。
    public var repeatUnavailable: RepeatUnavailable?
    /// 快速添加开着（N28）：「重复…」置灰（Things 3.1.1 在 Quick Entry 里禁用它），不能落到主窗口的选中项上。
    public var isQuickEntryOpen = false
    /// 选中的全是重复模板（或计划里它的期次，N13）：「修改规则」只对一个可用。
    public var selectionIsAllTemplates = false
    /// 当前是「重复」列表（只列模板，不能在里面新建）。
    public var isRepeatingList = false
    /// 选中的都能转换为项目（N12、N33）：未关闭、不重复、不在垃圾箱里、不在重复项目里的任务。窗口按选中的行算好。
    public var canConvertToProject = false
    /// 选中的都能转换为笔记（N31）：同上，在重复项目里也行。
    public var canConvertToNote = false
    /// 选中的全是笔记（N31）：完成、截止日期、提醒、重复都没有。
    public var selectionIsAllNotes = false
    /// 选中的笔记能转换为任务：全是笔记，不在垃圾箱里。
    public var notesAreConvertible: Bool { selectionIsAllNotes && view != .trash }

    public init(view: ListKind, selectionCount: Int = 0, listFocused: Bool = true,
                isTextEditing: Bool = false, isComposing: Bool = false, popover: PopoverKind? = nil,
                pasteboardHasItems: Bool = false) {
        self.view = view
        self.selectionCount = selectionCount
        self.listFocused = listFocused
        self.isTextEditing = isTextEditing
        self.isComposing = isComposing
        self.popover = popover
        self.pasteboardHasItems = pasteboardHasItems
    }

    public var description: String {
        "\(view) sel=\(selectionCount) list=\(listFocused) text=\(isTextEditing) ime=\(isComposing) pop=\(popover?.rawValue ?? "-")"
    }
}

/// 为什么不能给选中项设重复（Things 的 Q&A：「Why can't I make a to-do repeat?」）。
public enum RepeatUnavailable: String, Sendable {
    /// 副本（或计划里的预测行）：模板已经在重复了。
    case repeatCopy = "repeat_copy"
    /// 重复项目里的任务不能单独重复。
    case insideRepeatingProject = "inside_repeating_project"
}

/// 命令禁用的原因：菜单、工具提示据此说明为什么不能用（ui-design.md §7 规则 1）。
public enum DisabledReason: String, Sendable {
    case noSelection = "no_selection"
    case notBatch = "not_batch"
    case notInThisView = "not_in_this_view"
    /// ⌥⌘V：剪贴板里没有拷贝的 Errand 任务。
    case nothingCopied = "nothing_copied"
    /// ⌥⌘V：日志、垃圾箱、计划（没有日期可给）和只读的过滤视图不能放入任务。
    case cannotTakeItems = "cannot_take_items"
    /// 重复：副本不能再设重复。
    case repeatCopy = "repeat_copy"
    /// 重复：重复项目里的任务不能单独重复。
    case insideRepeatingProject = "inside_repeating_project"
    /// 修改规则：选中的不是一个重复模板。
    case notATemplate = "not_a_template"
    /// 转换为项目（N12）：选中的有项目、重复的、已关闭的或垃圾箱里的任务。
    case cannotConvert = "cannot_convert"

    /// 笔记（N31）没有完成、截止日期、提醒、重复。
    case isNote = "is_note"
    /// 转换为笔记：项目、笔记、重复的、已关闭的或垃圾箱里的。
    case cannotConvertToNote = "cannot_convert_to_note"
    /// 转换为任务：选中的不全是笔记，或在垃圾箱里。
    case notANote = "not_a_note"

    public var resourceKey: String { "disabled.\(rawValue)" }
}

public enum DispatchResult: Equatable, Sendable {
    /// 交给输入法（选字、回车上屏），命令一概不响应。
    case composing
    /// 交给文本输入框自己处理（插入字符、移动光标、文本撤销）。
    case text
    /// 交给最上层弹窗（过滤输入、↑↓、Return、Esc）。
    case popover
    /// 交给列表的原生处理（↑↓ 移动选中）。
    case list
    case perform(String, layer: CommandScope)
    /// 命令认领了这个键，但当前不可用；按键被消费，不再往下传。
    case disabled(String, reason: DisabledReason)
    /// 在列表里直接打字：打开快速查找并把这段文字填进查找框。
    case typeTravel(String)
    case unhandled
}

public struct KeyDispatcher: Sendable {
    public let catalog: CommandCatalog
    public let keymap: MacKeymap

    public init(catalog: CommandCatalog, keymap: MacKeymap) {
        self.catalog = catalog
        self.keymap = keymap
    }

    public func dispatch(_ press: KeyPress, in context: FocusContext) -> DispatchResult {
        // 1. 输入法组合：组字期间的回车、Esc、方向键都属于输入法。
        if context.isComposing { return .composing }

        // 同一个键位在不同层可以各有一条命令（MacKeymap.commandIDs），每一层只认自己那一条。
        let specs = keymap.commandIDs(for: press.chord).compactMap { catalog[$0] }.filter(\.isEnabled)
        let spec = { (scope: CommandScope) in specs.first { $0.scope == scope } }
        let shortcut = press.modifiers.isShortcut

        // 2. 文本编辑
        if context.isTextEditing {
            if let spec = spec(.textEditing) { return run(spec, .textEditing, context) }
            if !shortcut || Self.textEditingChords.contains(press.chord) { return .text }
        }

        // 3. 最上层弹窗：不带 ⌘/⌃ 的键全归弹窗；列表层被遮住，只有窗口层命令还能用。
        if context.popover != nil {
            if let spec = spec(.popover) { return run(spec, .popover, context) }
            if !shortcut { return .popover }
        } else if context.listFocused {
            // 4. 列表
            if let spec = spec(.list) { return run(spec, .list, context) }
            if specs.isEmpty, !shortcut {
                if Self.listNavigationKeys.contains(press.key) { return .list }
                if !press.modifiers.contains(.option), let text = Self.typedText(press) { return .typeTravel(text) }
            }
        }

        // 5. 窗口
        if let spec = spec(.window) { return run(spec, .window, context) }
        return .unhandled
    }

    /// 菜单点击、工具栏按钮走同一套可用条件；nil 表示可用。
    public func disabledReason(for commandID: String, in context: FocusContext) -> DisabledReason? {
        guard let spec = catalog[commandID], spec.isEnabled else { return .notInThisView }
        return reason(spec, context)
    }

    private func run(_ spec: CommandSpec, _ layer: CommandScope, _ context: FocusContext) -> DispatchResult {
        if let reason = reason(spec, context) { return .disabled(spec.id, reason: reason) }
        return .perform(spec.id, layer: layer)
    }

    private func reason(_ spec: CommandSpec, _ context: FocusContext) -> DisabledReason? {
        if spec.id == "todo.move_copied_here" {
            if !context.pasteboardHasItems { return .nothingCopied }
            if Self.cannotTakeItems.contains(context.view) { return .cannotTakeItems }
        }
        if let views = Self.onlyIn[spec.id], !views.contains(context.view) { return .notInThisView }
        if context.isRepeatingList, Self.notInRepeatingList.contains(spec.id) { return .notInThisView }
        if let views = Self.notIn[spec.id], views.contains(context.view) { return .notInThisView }
        if spec.requiresSelection {
            if context.selectionCount == 0, context.view != .project || !Self.onOpenProject.contains(spec.id) { return .noSelection }
            if !spec.batch, context.selectionCount > 1 { return .notBatch }
        }
        if context.selectionIsAllNotes, Self.notForNotes.contains(spec.id) { return .isNote }
        switch spec.id {
        case "repeat.set":
            if context.isQuickEntryOpen { return .notInThisView }
            if let why = context.repeatUnavailable { return why == .repeatCopy ? .repeatCopy : .insideRepeatingProject }
        case "repeat.edit":
            if !context.selectionIsAllTemplates { return .notATemplate }
        case "todo.convert":
            if !context.canConvertToProject { return .cannotConvert }
        case "todo.convert_to_note":
            if !context.canConvertToNote { return .cannotConvertToNote }
        case "note.convert_to_todo":
            if !context.notesAreConvertible { return .notANote }
        default: break
        }
        return nil
    }

    /// 没有选中项时作用于打开的项目（N26，Things：点侧边栏的项目，再 Items → Get Info）。
    static let onOpenProject: Set<String> = ["todo.get_info", "edit.copy_text", "edit.copy_json", "edit.copy_link"]

    /// 笔记没有的（N31）：完成状态、截止日期、提醒、重复。混着任务时照常可用，只作用于任务。
    static let notForNotes: Set<String> = [
        "todo.complete", "todo.cancel", "todo.reopen",
        "deadline.set", "deadline.next_day", "deadline.prev_day", "deadline.next_week", "deadline.prev_week", "deadline.clear",
        "reminder.set", "reminder.clear", "repeat.set", "repeat.edit",
    ]

    /// 「重复」列表只列模板（I4）：不能在里面新建任务、项目、分组。
    static let notInRepeatingList: Set<String> = ["todo.create", "todo.create_below", "note.create", "edit.paste", "todo.move_copied_here"]

    /// 只在某些列表里可用的命令。
    static let onlyIn: [String: Set<ListKind>] = [
        "heading.create": [.project],
        "heading.create_from_selection": [.project],
        "view.toggle_later": [.project, .area],
    ]

    /// 在某些列表里置灰的命令（ui-design.md §5.12：日志、垃圾箱中不能新建）。
    static let notIn: [String: Set<ListKind>] = [
        "todo.create": [.logbook, .trash],
        "todo.create_below": [.logbook, .trash],
        "note.create": [.logbook, .trash],
        "todo.duplicate": [.trash],
    ]

    /// 不能把任务移进来的列表（⌥⌘V）：计划要一个具体日期，移进来时没有可给的（明天、某一天的页有，N34）。
    static let cannotTakeItems: Set<ListKind> = [.logbook, .trash, .upcoming, .filtered]

    /// 文本框里归文本编辑本身的 ⌘ 组合：撤销重做（UX12）、剪切拷贝粘贴、全选、按词/行移动光标。
    static let textEditingChords: Set<KeyChord> = {
        var chords: Set<KeyChord> = [
            KeyChord(.character("z"), .command), KeyChord(.character("z"), [.command, .shift]),
            KeyChord(.character("x"), .command), KeyChord(.character("c"), .command),
            KeyChord(.character("v"), .command), KeyChord(.character("a"), .command),
            KeyChord(.delete, .command), KeyChord(.delete, .option),
            // ⌃⌫ 在列表里去掉全部标签（tags.clear）；在文本框里仍是删字。
            KeyChord(.delete, .control),
        ]
        for arrow: Key in [.up, .down, .left, .right] {
            for mods: Modifiers in [.command, [.command, .shift], .option, [.option, .shift], .control] {
                chords.insert(KeyChord(arrow, mods))
            }
        }
        return chords
    }()

    static let listNavigationKeys: Set<Key> = [.up, .down, .left, .right, .tab, .escape]

    private static func typedText(_ press: KeyPress) -> String? {
        let text: String
        if let typed = press.text {
            text = typed
        } else if case .character(let c) = press.key {
            text = c
        } else {
            return nil
        }
        // 控制字符、方向键产生的私用区字符不算打字。
        guard let first = text.unicodeScalars.first,
              !CharacterSet.controlCharacters.contains(first),
              !(0xF700...0xF8FF).contains(first.value),
              !text.trimmingCharacters(in: .whitespaces).isEmpty
        else { return nil }
        return text
    }
}
