// Mac 默认键位（ui-design.md §7「Errand macOS」列）。只引用核心的命令 ID；
// 菜单、工具提示、帮助面板和分派器都读这一张表。

import AppKit

public enum Key: Hashable, Sendable {
    /// 按 US 布局去掉 ⇧ 之后的字符，字母一律小写（⇧] 记作 "]" + ⇧）。
    case character(String)
    case `return`, escape, delete, space, tab, up, down, left, right
}

public struct Modifiers: OptionSet, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }

    public static let control = Modifiers(rawValue: 1 << 0)
    public static let option = Modifiers(rawValue: 1 << 1)
    public static let shift = Modifiers(rawValue: 1 << 2)
    public static let command = Modifiers(rawValue: 1 << 3)

    /// 带 ⌘ 或 ⌃ 的组合不会是普通输入。
    var isShortcut: Bool { !isDisjoint(with: [.command, .control]) }

    public init(_ flags: NSEvent.ModifierFlags) {
        var m: Modifiers = []
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.option) { m.insert(.option) }
        if flags.contains(.shift) { m.insert(.shift) }
        if flags.contains(.command) { m.insert(.command) }
        self = m
    }
}

public struct KeyChord: Hashable, Sendable {
    public let key: Key
    public let modifiers: Modifiers

    public init(_ key: Key, _ modifiers: Modifiers = []) {
        self.key = key
        self.modifiers = modifiers
    }

    /// Apple 的写法：修饰键按 ⌃⌥⇧⌘ 排列。帮助面板、工具提示都用它。
    public var display: String {
        // ⇧⌘/ 在 Mac 上一律写作 ⌘?
        if key == .character("/"), modifiers == [.command, .shift] { return "⌘?" }
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        switch key {
        case .character(let c): s += c.uppercased()
        case .return: s += "↩"
        case .escape: s += "⎋"
        case .delete: s += "⌫"
        case .space: s += "Space"
        case .tab: s += "⇥"
        case .up: s += "↑"
        case .down: s += "↓"
        case .left: s += "←"
        case .right: s += "→"
        }
        return s
    }

    /// NSMenuItem.keyEquivalent。带 ⇧ 的标点用 ⇧ 之后的字符（AppKit 据此隐含 ⇧）。
    public var menuKeyEquivalent: String {
        switch key {
        case .character(let c):
            if modifiers.contains(.shift), let shifted = Self.shifted[c] { return shifted }
            return c
        case .return: return "\r"
        case .escape: return "\u{1b}"
        case .delete: return "\u{8}"
        case .space: return " "
        case .tab: return "\t"
        case .up: return String(UnicodeScalar(NSUpArrowFunctionKey)!)
        case .down: return String(UnicodeScalar(NSDownArrowFunctionKey)!)
        case .left: return String(UnicodeScalar(NSLeftArrowFunctionKey)!)
        case .right: return String(UnicodeScalar(NSRightArrowFunctionKey)!)
        }
    }

    public var menuModifierMask: NSEvent.ModifierFlags {
        var flags: NSEvent.ModifierFlags = []
        if modifiers.contains(.control) { flags.insert(.control) }
        if modifiers.contains(.option) { flags.insert(.option) }
        if modifiers.contains(.command) { flags.insert(.command) }
        if modifiers.contains(.shift), !(isCharacter && Self.shifted[characterValue] != nil) { flags.insert(.shift) }
        return flags
    }

    private var isCharacter: Bool { if case .character = key { true } else { false } }
    private var characterValue: String { if case .character(let c) = key { c } else { "" } }

    /// US 布局的 ⇧ 标点；反向表用来把事件里的 "}" 还原成 "]" + ⇧。
    static let shifted: [String: String] = [
        "]": "}", "[": "{", ".": ">", ",": "<", "/": "?", "1": "!", "=": "+", "-": "_",
    ]
    static let unshifted: [String: String] = Dictionary(uniqueKeysWithValues: shifted.map { ($1, $0) })
}

public struct KeyBinding: Equatable, Sendable {
    public let commandID: String
    /// 第一个是菜单与提示显示的主键位。
    public let chords: [KeyChord]
    /// 系统级全局快捷键（快速添加）：由 ErrandPlatform 的 GlobalHotKey 注册，不进菜单键位。
    public let isGlobal: Bool

    public init(_ commandID: String, _ chords: KeyChord..., isGlobal: Bool = false) {
        self.commandID = commandID
        self.chords = chords
        self.isGlobal = isGlobal
    }
}

public struct MacKeymap: Sendable {
    public let bindings: [KeyBinding]
    private let byID: [String: KeyBinding]
    private let byChord: [KeyChord: [String]]

    public init(bindings: [KeyBinding]) {
        self.bindings = bindings
        byID = Dictionary(uniqueKeysWithValues: bindings.map { ($0.commandID, $0) })
        var byChord: [KeyChord: [String]] = [:]
        for binding in bindings where !binding.isGlobal {
            for chord in binding.chords { byChord[chord, default: []].append(binding.commandID) }
        }
        self.byChord = byChord
    }

    public func binding(for commandID: String) -> KeyBinding? { byID[commandID] }
    public func commandID(for chord: KeyChord) -> String? { byChord[chord]?.first }
    /// 一个键位在不同的分派层可以各有一条命令（⌘↩：文本框里是保存并关闭，列表里是在新窗口打开项目）。
    public func commandIDs(for chord: KeyChord) -> [String] { byChord[chord] ?? [] }

    /// 目录里有、但故意没有默认键位的命令，以及原因。
    public static let unboundByDesign: [String: String] = [
        "quick_add.show": "recorded on first launch (ui-design.md §7: 首次启用时录制)",
        "tags.toggle": "⌃ + the tag's own shortcut, defined per tag",
        "tags.filter": "user-defined per tag",
        "area.create": "sidebar footer menu (ui-design.md §5.10); no key in §7",
        "todo.reopen": "clicking a closed row's checkbox; no key in §7",
        "todo.restore": "trash row menu and dragging out of the trash; no key in §7",
        "todo.reorder": "drag and drop with neighbour IDs; ⌘↑/⌘↓ are todo.move_up/down",
        "when.set": "a date picked in Jump Start or a drop on an Upcoming day/month; no key of its own",
        "nav.tomorrow": "View › Go To and Quick Find (N34, Things: a hidden list, no key)",
        "nav.notes": "View › Go To and Quick Find (N34, Errand's own list)",
        "nav.deadlines": "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        "nav.repeating": "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        "nav.all_projects": "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        "nav.logged_projects": "View › Go To and Quick Find (N29, Things: a hidden list, no key)",
        "deadline.clear": "the clear button in the deadline picker; no key in §7",
        "repeat.new_todo": "File menu only, like Things (File › New Repeating To-Do has no shortcut)",
        "repeat.edit": "⇧⌘R on a template or copy opens the same RepeatPicker; menu item; no key in §7",
        "repeat.pause": "template card and row menu (ui-design §5.7); no key in §7",
        "repeat.resume": "template card and row menu (ui-design §5.7); no key in §7",
        "repeat.stop": "template card and row menu, after a confirmation (ui-design §5.7); no key in §7",
        "repeat.create_next": "template card, Upcoming and the Repeating list (requirements §2.4); no key in §7",
        "repeat.skip": "row menu on an upcoming occurrence; no key in §7",
        "repeat.complete_occurrence": "checking a forecast row or ⌘K on it (ui-design §5.1); no key of its own",
        "repeat.reschedule": "Update Rule in the question asked when a repeating to-do is moved (ui-design §5.7); no key of its own",
        "repeat.materialise": "clicking a reminder of a future occurrence (design §4.6); no key of its own",
        "reminder.clear": "Clear in Jump Start and the × on the card's date row; no key in §7",
        "checklist.edit": "typing in a checklist row of the open card; no key in §7",
        "checklist.toggle": "clicking a checklist item's checkbox; no key in §7",
        "checklist.delete": "⌫ in an empty checklist row, or its row menu; no key in §7",
        "checklist.reorder": "dragging a checklist row inside the card; no key in §7",
        "heading.reorder": "dragging a heading row (ui-design.md §5.16); no key in §7",
        "heading.rename": "the heading's ··· menu (ui-design.md §5.16); no key in §7",
        "heading.archive": "the heading's ··· menu or its Archive button (§5.16); no key in §7",
        "heading.restore": "the Archived Headings section at the project's bottom (§5.16); no key in §7",
        "heading.convert": "the heading's ··· menu (ui-design.md §5.16); no key in §7",
        "heading.move": "the heading's ··· menu opens the Move menu with projects only (I2, Things); no key of its own",
        "todo.remove_from_project": "the row's context menu (I2, Things: Remove From Project); no key of its own",
        "todo.convert": "the row's context menu and Items menu (N12, Things: Convert to Project…); Things has no key for it",
        "note.create": "File menu (N31); Things' shortcut list (article 2785159) has no key for a note",
        "todo.convert_to_note": "the row's context menu and Items menu (N31, Things: Convert to Note); Things has no key for it",
        "note.convert_to_todo": "the row's context menu and Items menu, the way back (N31); no key",
        "todo.get_info": "the row's context menu and Items menu (N26, Things: Get Info…); Things has no key for it",
        "edit.copy_text": "Share › Copy and Edit › Copy As › Plain Text (N30, Things); Things has no key for it",
        "edit.copy_json": "Share › Copy as JSON and Edit › Copy As › JSON (N30, Things); Things has no key for it",
        "edit.copy_link": "Share › Copy Link and Edit › Copy As › Link (N26, Things); Things has no key for it",
        "trash.empty": "the Empty Trash button in the Trash, after confirming; no key in §7",
        // N43：只从快捷指令进来的三条（Things 的菜单和键位表里都没有对应项，文章 2785159）。
        "todo.delete_forever": "Shortcuts' Delete Items with Delete Immediately on (N43); Things has no menu item or key for it",
        "todo.set_completion_date": "Shortcuts' Edit Items › Completion Date (N43); no menu item or key in Things",
        "todo.set_creation_date": "Shortcuts' Edit Items › Creation Date (N43); no menu item or key in Things",
        "tag.create": "the Tags window (⌃⌘T); no key in §7",
        "tag.rename": "the Tags window (⌃⌘T); no key in §7",
        "tag.set_parent": "the Tags window (⌃⌘T); no key in §7",
        "tag.set_shortcut": "the Tags window (⌃⌘T); no key in §7",
        "tag.delete": "the Tags window (⌃⌘T); no key in §7",
        "search.continue": "the last row of Quick Find (ui-design.md §5.13); no key in §7",
        "area.rename": "the area title (edit in place), its ··· menu and the sidebar context menu (L2, Things); no key",
        "area.delete": "the area's ··· menu and the sidebar context menu, after confirming (L2, Things); no key",
        "area.reorder": "dragging an area row in the sidebar (N6, Things); Things has no key for it",
        "project.reorder": "dragging a project row in the sidebar (N6, Things); Things has no key for it",
        "project.duplicate": "the project's ··· menu (L2, Things: More → Duplicate Project); ⌘D on a selected project row",
    ]

    private static func c(_ s: String, _ m: Modifiers = []) -> KeyChord { KeyChord(.character(s), m) }
    private static func k(_ key: Key, _ m: Modifiers = []) -> KeyChord { KeyChord(key, m) }

    public static let standard = MacKeymap(bindings: [
        KeyBinding("todo.create", c("n", .command)),
        KeyBinding("todo.create_below", k(.space)),
        KeyBinding("checklist.add", c("c", [.command, .shift])),
        KeyBinding("project.create", c("n", [.command, .option])),
        KeyBinding("heading.create", c("n", [.command, .shift])),
        KeyBinding("heading.create_from_selection", c("n", [.command, .option, .shift])),
        KeyBinding("quick_add.autofill", k(.space, [.control, .option]), isGlobal: true),

        KeyBinding("todo.open", k(.return)),
        KeyBinding("todo.save_close", k(.return, .command)),
        KeyBinding("todo.duplicate", c("d", .command)),
        KeyBinding("edit.copy", c("c", .command)),
        KeyBinding("edit.paste", c("v", .command)),
        KeyBinding("todo.complete", c("k", .command)),
        KeyBinding("todo.cancel", c("k", [.command, .option])),
        KeyBinding("todo.log_completed", c("y", [.command, .shift])),
        KeyBinding("todo.delete", k(.delete)),
        KeyBinding("edit.undo", c("z", .command)),
        KeyBinding("edit.redo", c("z", [.command, .shift])),

        KeyBinding("select.first", k(.up, .option)),
        KeyBinding("select.last", k(.down, .option)),
        KeyBinding("select.extend_up", k(.up, .shift)),
        KeyBinding("select.extend_down", k(.down, .shift)),
        KeyBinding("select.extend_top", k(.up, [.option, .shift])),
        KeyBinding("select.extend_bottom", k(.down, [.option, .shift])),
        KeyBinding("select.all", c("a", .command)),

        KeyBinding("todo.move", c("m", [.command, .shift])),
        KeyBinding("todo.move_copied_here", c("v", [.command, .option])),
        KeyBinding("todo.move_up", k(.up, .command)),
        KeyBinding("todo.move_down", k(.down, .command)),
        KeyBinding("todo.move_top", k(.up, [.command, .option])),
        KeyBinding("todo.move_bottom", k(.down, [.command, .option])),

        KeyBinding("when.jump_start", c("s", .command)),
        KeyBinding("when.today", c("t", .command)),
        KeyBinding("when.evening", c("e", .command)),
        KeyBinding("when.anytime", c("r", .command)),
        KeyBinding("when.someday", c("o", .command)),
        KeyBinding("when.next_day", c("]", .control)),
        KeyBinding("when.prev_day", c("[", .control)),
        KeyBinding("when.next_week", c("]", [.control, .shift])),
        KeyBinding("when.prev_week", c("[", [.control, .shift])),
        KeyBinding("deadline.set", c("d", [.command, .shift])),
        KeyBinding("deadline.next_day", c(".", .control)),
        KeyBinding("deadline.prev_day", c(",", .control)),
        KeyBinding("deadline.next_week", c(".", [.control, .shift])),
        KeyBinding("deadline.prev_week", c(",", [.control, .shift])),
        KeyBinding("repeat.set", c("r", [.command, .shift])),
        KeyBinding("reminder.set", c("a", [.command, .shift])),

        KeyBinding("tags.edit", c("t", [.command, .shift])),
        KeyBinding("tags.window", c("t", [.command, .control])),
        KeyBinding("tags.clear", k(.delete, .control)),
        KeyBinding("tags.clear_filter", k(.escape)),

        KeyBinding("nav.quick_find", c("f", .command)),
        KeyBinding("nav.popover", c("o", [.command, .shift])),
        KeyBinding("nav.inbox", c("1", .command)),
        KeyBinding("nav.today", c("2", .command)),
        KeyBinding("nav.upcoming", c("3", .command)),
        KeyBinding("nav.anytime", c("4", .command)),
        KeyBinding("nav.someday", c("5", .command)),
        KeyBinding("nav.logbook", c("6", .command)),
        KeyBinding("nav.trash", c("7", .command)),
        KeyBinding("nav.reveal", c("l", .command)),
        // 表里是「Return 或 ⌘→」。Return 已是 todo.open：在项目行上打开即进入项目，由处理器判断。
        KeyBinding("nav.enter", k(.right, .command)),
        KeyBinding("nav.back", k(.left, .command)),
        KeyBinding("nav.sidebar_prev", k(.up, [.control, .option, .command])),
        KeyBinding("nav.sidebar_next", k(.down, [.control, .option, .command])),
        // 快捷键文章「Open in new window」：选中的项目行上 ⌘Return（列表层；文本框里 ⌘↩ 仍是保存并关闭）。
        KeyBinding("nav.open_in_new_window", k(.return, .command)),

        KeyBinding("window.new", c("n", [.command, .control])),
        KeyBinding("window.print", c("p", .command)),
        KeyBinding("window.toggle_sidebar", c("/", .command)),
        KeyBinding("window.toggle_toolbar", c("t", [.command, .option])),
        KeyBinding("view.toggle_later", c("e", [.command, .shift])),
        KeyBinding("app.settings", c(",", .command)),
        KeyBinding("help.shortcuts", c("/", [.command, .shift])),
    ])
}
