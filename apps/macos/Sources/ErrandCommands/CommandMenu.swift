// 菜单栏从命令目录生成（UI07）。所有按键先经过 KeyDispatcher：菜单的 performKeyEquivalent
// 被 ErrandMainMenu 接管，否则 AppKit 会在输入法和文本框之前用菜单键位直接触发命令
// （组字时回车触发"打开"、标题里 ⌫ 删掉整个任务、编辑器里 ⌘Z 撤销整条提交）。

import AppKit

public struct CommandMenuBuilder {
    /// 每个顶层菜单收哪些分组，以及额外放进来的窗口类命令。
    struct MenuSpec {
        let titleKey: String
        let groups: [String]
        let extra: [String]
        /// 菜单最后单独一段（文件 › 打印…）。
        var last: [String] = []
    }

    static let menus: [MenuSpec] = [
        MenuSpec(titleKey: "menu.file", groups: ["create"], extra: ["window.new"], last: ["window.print"]),
        MenuSpec(titleKey: "menu.edit", groups: ["edit", "select"], extra: []),
        // 转换为项目、转换为笔记、显示简介在 Things 的 Items 菜单里（文章 2803577、8453951），目录里它们属于编辑组。
        MenuSpec(titleKey: "menu.items", groups: ["move", "dates", "tags"],
                 extra: ["todo.get_info", "todo.convert", "todo.convert_to_note", "note.convert_to_todo"]),
        MenuSpec(titleKey: "menu.view", groups: ["navigate"],
                 extra: ["window.toggle_sidebar", "window.toggle_toolbar", "view.toggle_later"]),
        MenuSpec(titleKey: "menu.help", groups: [], extra: ["help.shortcuts"]),
    ]

    /// 显示 › 前往（N29，Things 的 View → Go To，文章 2803584）：侧边栏的列表，再是平时不显示、只能搜到的那几个。
    /// 每一段之间一条分隔线。「笔记」是 Errand 自己的（N34），放在最后。
    static let goTo: [[String]] = [
        ["nav.inbox", "nav.today", "nav.upcoming", "nav.anytime", "nav.someday", "nav.logbook", "nav.trash"],
        ["nav.tomorrow", "nav.deadlines", "nav.repeating", "nav.all_projects", "nav.logged_projects", "nav.notes"],
    ]

    /// 应用菜单里的命令（设置），以及不属于任何命令的标准项。
    static let appMenuCommands = ["app.settings"]

    /// 不单独放进菜单的命令：「修改重复规则」就是「重复…」（⇧⌘R 在模板上打开同一个对话框，Things 只有一项）；
    /// 「更新重复规则」只在改日期的询问框里（N27）。
    /// N43 的三条只从快捷指令进来（Delete Items › Delete Immediately、Edit Items 的两个日期属性）：
    /// Things 的菜单里没有对应项（文章 2785159 的键位表也没有），所以不进菜单，只在快捷键帮助面板里列出。
    public static let notInMenu: Set<String> = [
        "repeat.edit", "repeat.reschedule",
        "todo.delete_forever", "todo.set_completion_date", "todo.set_creation_date",
    ]

    /// 编辑 ▸ 拷贝为（N26、N30，Things 3.26 的 Edit › Copy As）：这些命令收进子菜单，用子菜单里的短标题。
    static let copyAs = ["edit.copy_text": "menu.edit.copy_as.text", "edit.copy_json": "menu.edit.copy_as.json",
                         "edit.copy_link": "menu.edit.copy_as.link"]

    public static let menuTitleKeys = menus.map(\.titleKey) + ["menu.app.about", "menu.app.hide", "menu.app.quit"]
        + ["menu.edit.copy_as"] + copyAs.values
        + ["menu.go_to", "menu.markdown"] + MarkdownAction.allCases.map(\.resourceKey) + TextFindAction.allCases.map(\.resourceKey)

    public let catalog: CommandCatalog
    public let keymap: MacKeymap
    public let localizer: Localizer

    public init(catalog: CommandCatalog, keymap: MacKeymap, localizer: Localizer) {
        self.catalog = catalog
        self.keymap = keymap
        self.localizer = localizer
    }

    /// - Parameters:
    ///   - router: 菜单项的 target；为 nil 时只生成结构（测试）。
    ///   - listIcon: 「前往」里每个列表前面的图标（N34）；图标在列表模块里，由应用交进来。
    @MainActor
    public func buildMainMenu(appName: String, router: CommandRouter? = nil,
                              listIcon: (String) -> NSImage? = { _ in nil }) -> NSMenu {
        let main = ErrandMainMenu(title: "Main")
        main.router = router

        let app = NSMenu(title: appName)
        app.addItem(NSMenuItem(title: "\(localizer["menu.app.about"]) \(appName)",
                               action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""))
        app.addItem(.separator())
        Self.appMenuCommands.forEach { app.addItem(item(for: $0, router: router)) }
        app.addItem(.separator())
        app.addItem(NSMenuItem(title: "\(localizer["menu.app.hide"]) \(appName)",
                               action: #selector(NSApplication.hide(_:)), keyEquivalent: "h"))
        // ⌘W：关闭（隐藏）当前窗口，标准动作交给最前面的窗口。
        app.addItem(NSMenuItem(title: localizer["menu.window.close"],
                               action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"))
        app.addItem(NSMenuItem(title: "\(localizer["menu.app.quit"]) \(appName)",
                               action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
        main.addItem(top(app))

        let placed = Set(Self.menus.flatMap { $0.extra + $0.last } + Self.appMenuCommands + Self.goTo.joined()).union(Self.notInMenu)
        for spec in Self.menus {
            let menu = NSMenu(title: localizer[spec.titleKey])
            for group in spec.groups {
                let ids = catalog.commands.filter { $0.group == group && $0.isEnabled && !placed.contains($0.id) }
                guard !ids.isEmpty else { continue }
                if !menu.items.isEmpty { menu.addItem(.separator()) }
                for id in ids.map(\.id) {
                    let item = item(for: id, router: router)
                    if Self.copyAs[id] != nil { copyAsMenu(in: menu).addItem(item) } else { menu.addItem(item) }
                    if id == "nav.popover" { menu.addItem(top(goToMenu(router: router, icon: listIcon))) }
                }
            }
            // 编辑 ▸ 在文本中查找、Markdown（J2）：发给第一响应者，焦点不在备注里时置灰。
            if spec.titleKey == "menu.edit" { addTextEditingItems(to: menu) }
            for part in [spec.extra, spec.last] {
                let ids = part.filter { catalog[$0]?.isEnabled == true }
                if !ids.isEmpty, !menu.items.isEmpty { menu.addItem(.separator()) }
                ids.forEach { menu.addItem(item(for: $0, router: router)) }
            }
            if !menu.items.isEmpty { main.addItem(top(menu)) }
        }
        return main
    }

    @MainActor
    private func addTextEditingItems(to menu: NSMenu) {
        if !menu.items.isEmpty { menu.addItem(.separator()) }
        Self.findInTextItems(localizer: localizer).forEach(menu.addItem)
        menu.addItem(Self.markdownMenu(localizer: localizer))
    }

    /// 「拷贝为」子菜单：第一次用到时放在当前位置（「拷贝」下面）。
    @MainActor
    private func copyAsMenu(in menu: NSMenu) -> NSMenu {
        let title = localizer["menu.edit.copy_as"]
        if let found = menu.items.first(where: { $0.title == title })?.submenu { return found }
        let sub = NSMenu(title: title)
        menu.addItem(top(sub))
        return sub
    }

    @MainActor
    private func goToMenu(router: CommandRouter?, icon: (String) -> NSImage?) -> NSMenu {
        let menu = NSMenu(title: localizer["menu.go_to"])
        for section in Self.goTo {
            if !menu.items.isEmpty { menu.addItem(.separator()) }
            for id in section {
                let item = item(for: id, router: router)
                item.image = icon(id)
                menu.addItem(item)
            }
        }
        return menu
    }

    private func top(_ menu: NSMenu) -> NSMenuItem {
        let item = NSMenuItem(title: menu.title, action: nil, keyEquivalent: "")
        item.submenu = menu
        return item
    }

    @MainActor
    private func item(for id: String, router: CommandRouter?) -> NSMenuItem {
        let spec = catalog[id]
        let item = NSMenuItem(title: localizer[Self.copyAs[id] ?? spec?.resourceKey ?? id],
                              action: #selector(CommandRouter.performMenuCommand(_:)), keyEquivalent: "")
        item.identifier = NSUserInterfaceItemIdentifier(id)
        item.target = router
        if let binding = keymap.binding(for: id), !binding.isGlobal, let chord = binding.chords.first {
            item.keyEquivalent = chord.menuKeyEquivalent
            item.keyEquivalentModifierMask = chord.menuModifierMask
        }
        item.toolTip = ShortcutHelp(catalog: catalog, keymap: keymap).tooltip(for: id, localizer: localizer)
        return item
    }
}

/// 主菜单：按键一律交给 CommandRouter，不让 NSMenu 自己按键位匹配菜单项。
public final class ErrandMainMenu: NSMenu {
    public weak var router: CommandRouter?

    public override func performKeyEquivalent(with event: NSEvent) -> Bool {
        guard let router else { return super.performKeyEquivalent(with: event) }
        // KeyPress 是 Sendable 值；先取出来再进主线程隔离区，NSEvent 不跨隔离边界。
        guard event.type == .keyDown, let press = KeyPress(event) else { return super.performKeyEquivalent(with: event) }
        let number = event.windowNumber
        let chord = press.chord
        return MainActor.assumeIsolated {
            let window = NSApp.window(withWindowNumber: number)
            // Errand 自己的命令（菜单项带命令 ID）只经路由器：防止重复触发，组字时也不触发。
            // 只替主窗口（多窗口时每一个，M2）路由；别的窗口（快速添加、设置）里不替它们处理命令。
            if router.owns(window) {
                if router.route(press) { return true }
            } else if let action = CommandRouter.textAction[chord] {
                // 非路由窗口（设置、快速添加、帮助、查找）里的标准文本键（N62）：菜单的键位匹配被这里接管了，
                // 不接就谁都不接——edit.copy／edit.paste 这些菜单项不再匹配，字段编辑器自己也不认 ⌘C。
                // 交给按键所在窗口的响应链（字段编辑器 → … → 窗口），和主窗口文本编辑用的是同一张标准动作表。
                // 用 tryToPerform 而不是 sendAction(to: nil)：只发给按键所在的窗口（同 ⌘W，不依赖 key 窗口），
                // 而且 undo:／redo: 不在 NSTextView 上，得沿响应链往上找。
                return window?.firstResponder?.tryToPerform(action, with: nil) ?? false
            }
            // 系统的标准菜单项（退出 ⌘Q、隐藏 ⌘H、关闭窗口 ⌘W）不是 Errand 命令，键位表里没有，
            // 路由器不认领；按标准动作发给响应链（关闭窗口发给按键所在的窗口）。
            guard let action = Self.standardActions[chord] else { return false }
            // 关闭窗口发给按键所在的窗口（不依赖 key 窗口）；退出、隐藏发给 NSApp。
            let target: Any? = action == #selector(NSWindow.performClose(_:)) ? window : NSApp
            return NSApp.sendAction(action, to: target, from: nil)
        }
    }

    static let standardActions: [KeyChord: Selector] = [
        KeyChord(.character("q"), .command): #selector(NSApplication.terminate(_:)),
        KeyChord(.character("h"), .command): #selector(NSApplication.hide(_:)),
        KeyChord(.character("w"), .command): #selector(NSWindow.performClose(_:)),
    ]
}

/// 把 AppKit 的按键、菜单点击接到 KeyDispatcher，再交给应用的命令处理器。
@MainActor
public final class CommandRouter: NSObject, NSMenuItemValidation {
    public let dispatcher: KeyDispatcher
    private let context: @MainActor () -> FocusContext
    private let perform: @MainActor (String) -> Void
    private let typeTravel: @MainActor (String) -> Void

    /// - Parameters:
    ///   - context: 当前焦点上下文。`isComposing` 用 `InputMethodState.isComposing(_:)` 读第一响应者。
    ///   - perform: 执行一条命令（按命令 ID）。
    ///   - typeTravel: 在列表里直接打字时打开快速查找，参数是第一个字符。
    public init(dispatcher: KeyDispatcher,
                context: @escaping @MainActor () -> FocusContext,
                perform: @escaping @MainActor (String) -> Void,
                typeTravel: @escaping @MainActor (String) -> Void) {
        self.dispatcher = dispatcher
        self.context = context
        self.perform = perform
        self.typeTravel = typeTravel
    }

    /// 处理一次按键；返回 true 表示已消费，AppKit 不再把它交给别人。
    @discardableResult
    public func route(_ event: NSEvent) -> Bool {
        guard event.type == .keyDown, let press = KeyPress(event) else { return false }
        return route(press)
    }

    /// 没有命令认领的 ⌃ 组合（列表或窗口焦点、不在组字和文本编辑里）：交给应用层，
    /// 按用户给标签定的快捷键开关或筛选标签（ui-design §7 标签分组）。返回 true 表示已消费。
    public var unclaimed: (@MainActor (KeyPress) -> Bool)?

    /// 当前的第一响应者（默认是 key 窗口的）。它有自己的快捷键（备注的 Markdown 格式）时先交给它。
    /// 还没有 NSApplication 时（单独跑的测试进程）NSApp 是 nil，当作没有响应者。
    public var responder: @MainActor () -> NSResponder? = { NSApp?.keyWindow?.firstResponder }

    @discardableResult
    public func route(_ press: KeyPress) -> Bool {
        let context = context()
        // 备注有焦点：Markdown 格式键（⌘B、⌘K…）归备注，不是列表命令（J2，Things 一样）。组字时一律归输入法。
        if !context.isComposing, let editor = responder() as? TextShortcutHandling,
           editor.performTextShortcut(press.chord) {
            return true
        }
        let result = dispatcher.dispatch(press, in: context)
        if result == .unhandled, press.modifiers.contains(.control), !press.modifiers.contains(.command),
           !context.isTextEditing, !context.isComposing, let unclaimed {
            return unclaimed(press)
        }
        switch result {
        case .perform(let id, _):
            perform(id)
            return true
        case .disabled:
            NSSound.beep()
            return true
        case .typeTravel(let text):
            typeTravel(text)
            return true
        case .text:
            // 菜单不再替文本框处理 ⌘Z / ⌘C 等，改由第一响应者的标准动作处理（文本内撤销，UX12）。
            if let action = Self.textAction[press.chord] {
                return NSApp.sendAction(action, to: nil, from: self)
            }
            return false
        case .composing, .popover, .list, .unhandled:
            return false
        }
    }

    /// 在 AppKit 分发按键之前拦截：Return、Space、⌫ 这类不带修饰键的键 AppKit 会先按菜单键位匹配，
    /// 只靠 ErrandMainMenu 拦不全。消费了就吞掉事件；没消费的原样交回，菜单那边再路由一次也是同一结论。
    /// 只拦主窗口的按键：路由器按主窗口的焦点上下文分派，快速添加面板、设置等别的窗口的键原样放过
    /// （否则面板里的 Esc 会被当成列表里的「退出标签过滤」吞掉）。
    public func installKeyMonitor() -> Any? {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let press = KeyPress(event) else { return event }
            let number = event.windowNumber
            let consumed = MainActor.assumeIsolated {
                (self?.owns(NSApp.window(withWindowNumber: number)) ?? false) && (self?.route(press) ?? false)
            }
            return consumed ? nil : event
        }
    }

    /// 这个路由器管哪些窗口的按键；nil 表示不限（只有一个窗口的测试与旧调用方）。
    public var routesWindow: (@MainActor (NSWindow?) -> Bool)?

    func owns(_ window: NSWindow?) -> Bool {
        routesWindow?(window) ?? true
    }

    @objc public func performMenuCommand(_ sender: NSMenuItem) {
        guard let id = sender.identifier?.rawValue,
              dispatcher.disabledReason(for: id, in: context()) == nil
        else { return }
        perform(id)
    }

    public func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let id = item.identifier?.rawValue else { return true }
        return dispatcher.disabledReason(for: id, in: context()) == nil
    }

    static let textAction: [KeyChord: Selector] = [
        KeyChord(.character("z"), .command): Selector(("undo:")),
        KeyChord(.character("z"), [.command, .shift]): Selector(("redo:")),
        KeyChord(.character("x"), .command): #selector(NSText.cut(_:)),
        KeyChord(.character("c"), .command): #selector(NSText.copy(_:)),
        KeyChord(.character("v"), .command): #selector(NSText.paste(_:)),
        KeyChord(.character("a"), .command): #selector(NSText.selectAll(_:)),
    ]
}

/// 输入法组合状态（ui-design.md §5.11）。
public enum InputMethodState {
    /// 第一响应者是文本输入且有未上屏的组合文字（拼音、假名）。
    @MainActor
    public static func isComposing(_ responder: NSResponder?) -> Bool {
        (responder as? NSTextInputClient)?.hasMarkedText() ?? false
    }

    @MainActor
    public static func isTextEditing(_ responder: NSResponder?) -> Bool {
        responder is NSTextView
    }
}

extension KeyPress {
    /// 从 NSEvent 取按键。⇧ 标点还原成未按 ⇧ 的键（"}" → "]" + ⇧），字母取小写。
    public init?(_ event: NSEvent) {
        let modifiers = Modifiers(event.modifierFlags)
        let text = event.characters
        let key: Key
        switch event.keyCode {
        case 36, 76: key = .return
        case 53: key = .escape
        case 51: key = .delete
        case 49: key = .space
        case 48: key = .tab
        case 126: key = .up
        case 125: key = .down
        case 123: key = .left
        case 124: key = .right
        default:
            guard let raw = event.charactersIgnoringModifiers, !raw.isEmpty else { return nil }
            let lower = raw.lowercased()
            key = .character(KeyChord.unshifted[lower] ?? lower)
        }
        self.init(key: key, modifiers: modifiers, text: text)
    }
}
