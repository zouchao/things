// 备注里的 Markdown 格式（J2、T30，Things 的 Markdown Guide 和快捷键表「Style text with Markdown」）。
// 不是核心命令：它们只改正在编辑的备注文字，不进命令目录、撤销栈是文本框自己的。备注有焦点时，
// 这些键先交给备注（CommandRouter 的 focusedResponder），⌘K 在备注里是勾掉 Markdown 任务，不是完成待办。

import AppKit

public enum MarkdownAction: Hashable, Sendable, CaseIterable {
    case heading(Int)
    case bold, italic, highlight, strike
    case quote, bulletList, numberedList, taskList, completeTask, cancelTask
    case code, codeBlock, link
    case indent, outdent

    public static let allCases: [MarkdownAction] = (1...6).map(heading) + [
        .bold, .italic, .highlight, .strike,
        .quote, .bulletList, .numberedList, .taskList, .completeTask, .cancelTask,
        .code, .codeBlock, .link,
        .indent, .outdent,
    ]

    /// 菜单分组（之间放分隔线）：标题、行内样式、块和列表、代码和链接、缩进。
    public static let menuGroups: [[MarkdownAction]] = [
        (1...6).map(heading), [.bold, .italic, .highlight, .strike],
        [.quote, .bulletList, .numberedList, .taskList, .completeTask, .cancelTask],
        [.code, .codeBlock, .link], [.indent, .outdent],
    ]

    public var id: String {
        switch self {
        case .heading(let n): "heading\(n)"
        case .bold: "bold"
        case .italic: "italic"
        case .highlight: "highlight"
        case .strike: "strike"
        case .quote: "quote"
        case .bulletList: "bullet_list"
        case .numberedList: "numbered_list"
        case .taskList: "task_list"
        case .completeTask: "complete_task"
        case .cancelTask: "cancel_task"
        case .code: "code"
        case .codeBlock: "code_block"
        case .link: "link"
        case .indent: "indent"
        case .outdent: "outdent"
        }
    }

    public init?(id: String) {
        guard let found = Self.allCases.first(where: { $0.id == id }) else { return nil }
        self = found
    }

    /// 菜单项的标识符和文案键：`markdown.<id>`。
    public var resourceKey: String { "markdown.\(id)" }

    /// Things 的键位（culturedcode.com/things/support/articles/2785159）。
    public var chord: KeyChord {
        func c(_ s: String, _ m: Modifiers) -> KeyChord { KeyChord(.character(s), m) }
        return switch self {
        case .heading(let n): c("\(n)", [.control, .command])
        case .bold: c("b", .command)
        case .italic: c("i", .command)
        case .highlight: c("u", [.shift, .command])
        case .strike: c("u", [.option, .command])
        case .quote: c("'", .command)
        case .bulletList: c("l", [.shift, .command])
        case .numberedList: c("l", [.option, .command])
        case .taskList: c("l", [.control, .command])
        case .completeTask: c("k", .command)
        case .cancelTask: c("k", [.option, .command])
        case .code: c("j", [.shift, .command])
        case .codeBlock: c("j", [.option, .shift, .command])
        case .link: c("k", [.shift, .command])
        case .indent: c("]", .command)
        case .outdent: c("[", .command)
        }
    }

    public init?(chord: KeyChord) {
        guard let found = Self.allCases.first(where: { $0.chord == chord }) else { return nil }
        self = found
    }
}

/// 在文本里查找（Things：Edit → Find in Text，⌥ 换成 Find and Replace），只查正在编辑的这条备注（NSTextFinder）。
public enum TextFindAction: CaseIterable, Sendable {
    case find, findAndReplace, next, previous

    public var chord: KeyChord {
        switch self {
        case .find: KeyChord(.character("f"), [.shift, .command])
        case .findAndReplace: KeyChord(.character("f"), [.option, .shift, .command])
        case .next: KeyChord(.character("g"), .command)
        case .previous: KeyChord(.character("g"), [.shift, .command])
        }
    }

    public var finderAction: NSTextFinder.Action {
        switch self {
        case .find: .showFindInterface
        case .findAndReplace: .showReplaceInterface
        case .next: .nextMatch
        case .previous: .previousMatch
        }
    }

    public var resourceKey: String {
        switch self {
        case .find: "menu.find_in_text"
        case .findAndReplace: "menu.find_replace_in_text"
        case .next: "menu.find_next"
        case .previous: "menu.find_previous"
        }
    }

    public init?(chord: KeyChord) {
        guard let found = Self.allCases.first(where: { $0.chord == chord }) else { return nil }
        self = found
    }
}

/// 有自己快捷键的响应者：备注，选中「显示更多」那一行的列表（N39）。焦点在它身上时，路由器先问它要不要这个键。
@MainActor
public protocol TextShortcutHandling: AnyObject {
    /// 返回 true 表示已处理（按键被消费，不再分派给列表或窗口命令）。
    func performTextShortcut(_ chord: KeyChord) -> Bool
}

extension CommandMenuBuilder {
    /// 菜单项发给第一响应者的动作：备注编辑器实现它（按菜单项的标识符 `markdown.<id>` 找格式）。
    public static let markdownMenuAction = Selector(("markdownMenuAction:"))

    /// 编辑 ▸ Markdown 子菜单（备注的右键菜单里是同一个）。target 为 nil 时发给第一响应者，焦点不在备注时置灰。
    @MainActor
    public static func markdownMenu(localizer: Localizer, target: AnyObject? = nil) -> NSMenuItem {
        let menu = NSMenu(title: localizer["menu.markdown"])
        for (n, group) in MarkdownAction.menuGroups.enumerated() {
            if n > 0 { menu.addItem(.separator()) }
            for action in group {
                let item = NSMenuItem(title: localizer[action.resourceKey], action: markdownMenuAction,
                                      keyEquivalent: action.chord.menuKeyEquivalent)
                item.keyEquivalentModifierMask = action.chord.menuModifierMask
                item.identifier = NSUserInterfaceItemIdentifier(action.resourceKey)
                item.target = target
                menu.addItem(item)
            }
        }
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier("menu.markdown")
        item.submenu = menu
        return item
    }

    /// 编辑菜单里的「在文本中查找」一组：⌥ 按下时第一项换成「查找并替换」（备用项）。
    @MainActor
    static func findInTextItems(localizer: Localizer) -> [NSMenuItem] {
        TextFindAction.allCases.map { find in
            let item = NSMenuItem(title: localizer[find.resourceKey],
                                  action: #selector(NSTextView.performTextFinderAction(_:)),
                                  keyEquivalent: find.chord.menuKeyEquivalent)
            item.keyEquivalentModifierMask = find.chord.menuModifierMask
            item.tag = find.finderAction.rawValue
            item.identifier = NSUserInterfaceItemIdentifier(find.resourceKey)
            item.isAlternate = find == .findAndReplace
            return item
        }
    }
}
