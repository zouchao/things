// 全局快速添加（T18、design.md §4.5、ui-design §5.5 / §7）：把 A1 的面板接进应用。
// - 预览：每次输入调用核心的 parse_date，识别片段高亮，下方"→ 2026-12-25 · 提醒 20:00"；
// - 回车：核心的 QuickEntry（没识别出日期进收件箱，否则按解析出的 When），主窗口经变更通知刷新；
// - 快捷键：Mac 不预设，首次启用时提示录制，可跳过（HotKeyBinding）；菜单「快速添加」随时可用。
// - C5 快速添加并自动填充（⌃⌥Space，可在设置里改）：按下时读最前面的应用，读到的内容填进面板；
//   读不到（没有权限）时面板照常打开、为空，底部一行说明。
// - N19（Things 的 Quick Entry）：面板右下角的日历、标签、旗子打开卡片用的同一个 Jump Start、标签面板、截止日面板
//   （没有箭头的深色面板，挂在图标下面）；选的值先留在草稿里，保存时和标题、备注、清单一起交给核心的
//   QuickEntry：一个命令、一次撤销。
// - N20（Things 的按键）：回车、⌘回车保存并关闭，Esc、「取消」丢弃，开着时再按快捷键保存并关闭（面板里处理）。
// - N21：选择器和目标菜单是快速添加的上层（PopupStack）：一次只开一个，点外面关掉，用它们不关快速添加。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore

@MainActor
public final class QuickAddCoordinator {
    private let store: CoreTaskStore
    private let localizer: Localizer
    public let binding: HotKeyBinding
    /// ⌃⌥Space：快速添加并自动填充（T18）。默认键来自 MacKeymap，用户可以改或清除。
    public let autofillBinding: HotKeyBinding
    public private(set) lazy var panel: QuickAddPanelController = makePanel()
    /// 读最前面的应用（浏览器页、选中文字）。测试换成替身，从不发 Apple Event。
    public var autofillReader: AutofillReading = SystemAutofillReader()
    /// 显示面板；nil 表示普通的快速添加。测试换成记录，不放上屏幕。
    public var presenter: ((AutofillContent?) -> Void)?

    public static let autofillKey = "quickAdd.autofill.hotKey"

    public init(store: CoreTaskStore, localizer: Localizer, defaults: UserDefaults = .standard,
                registrar: HotKeyRegistering = CarbonHotKeyRegistrar()) {
        self.store = store
        self.localizer = localizer
        // 快捷键回调要找回 self，但 binding 在 self 初始化完之前就要建好：经一个弱引用盒子转一下。
        let target = WeakTarget()
        binding = HotKeyBinding(defaults: defaults, registrar: registrar) { time in target.value?.show(at: time) }
        autofillBinding = HotKeyBinding(defaults: defaults, registrar: registrar, key: Self.autofillKey,
                                        defaultCombo: Self.defaultAutofillCombo) { time in target.value?.showAutofill(at: time) }
        target.value = self
    }

    /// MacKeymap 里 quick_add.autofill 的全局键（⌃⌥Space）换成 Carbon 的组合键。
    static var defaultAutofillCombo: HotKeyCombo? {
        guard let chord = MacKeymap.standard.binding(for: "quick_add.autofill")?.chords.first, chord.key == .space else { return nil }
        var m: HotKeyCombo.Modifiers = []
        if chord.modifiers.contains(.command) { m.insert(.command) }
        if chord.modifiers.contains(.option) { m.insert(.option) }
        if chord.modifiers.contains(.control) { m.insert(.control) }
        if chord.modifiers.contains(.shift) { m.insert(.shift) }
        return HotKeyCombo(keyCode: 49 /* kVK_Space */, modifiers: m)
    }

    @MainActor private final class WeakTarget {
        weak var value: QuickAddCoordinator?
    }

    /// 启动时：注册已保存的快捷键，预先创建面板（首次显示也不用等创建）。
    public func start() {
        binding.activate()
        if !autofillBinding.activate(), let combo = autofillBinding.combo {
            ErrandApplication.log("autofill hotkey \(combo.display) unavailable")
        }
        _ = panel
    }

    /// 退出时注销两个全局快捷键（设置不变）。
    public func stop() {
        binding.deactivate()
        autofillBinding.deactivate()
    }

    public func show(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let presenter { return presenter(nil) }
        panel.requestShow(at: time)
    }

    /// N41：快捷指令的「用快速添加新建任务」把内容预填进面板，用户改完再保存（Things：Mac 上只出现快速添加窗口）。
    func show(prefill draft: QuickAddDraft, destination: MoveTarget?,
              at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if let destination { setDestination(destination) }
        panel.requestShow(prefill: draft, hint: nil, at: time)
    }

    /// ⌃⌥Space：从最前面的应用取内容再打开（菜单「快速添加并自动填充」也走这里）。
    public func showAutofill(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        let content = autofillContent()
        if let presenter { return presenter(content) }
        panel.requestShow(prefill: content.draft, hint: content.hint, at: time)
    }

    func autofillContent() -> AutofillContent {
        var texts = AutofillTexts()
        let denied = localizer["quick_add.autofill.not_permitted"], none = localizer["quick_add.autofill.unavailable"]
        let from = localizer["quick_add.autofill.from"]
        texts.browserNotPermitted = { String(format: denied, $0) }
        texts.browserUnavailable = { String(format: none, $0) }
        texts.from = { String(format: from, $0) }
        return AutofillResolver(reader: autofillReader, texts: texts).resolve()
    }

    /// 核心对输入的解析 → 面板的高亮与预览行。
    func preview(_ text: String, _ ignored: [String]) -> QuickAddPreview? {
        guard let p = try? store.parseDate(text, ignored: ignored) else { return nil }
        var parts: [String] = []
        if let when = p.when {
            parts.append("→ " + DatePickerController.label(when, today: store.today, localizer: localizer))
        } else {
            parts.append(localizer["quick_add.preview.inbox"])
        }
        if let time = p.reminderTime { parts.append(String(format: localizer["quick_add.preview.reminder"], time)) }
        if !p.spans.isEmpty { parts.append(localizer["quick_add.preview.revert"]) }
        return QuickAddPreview(spans: p.spans, rejected: p.rejected, summary: parts.joined(separator: " · "))
    }

    /// 快速添加里选的目标（I2）：收件箱、领域、项目或分组标题。存一次后留着（Things 一样，面板下次还在那里）。
    public private(set) var destination: MoveTarget = .inbox

    /// 核心 quick entry 的 `list`：`no_list` 是无项目（随时）。
    var destinationList: String? {
        switch destination {
        case .area(let id), .project(let id), .heading(let id, _): id
        case .noProject: "no_list"
        case .inbox, .newProject: nil
        }
    }

    /// 目标按钮：打开和主窗口同一个移动菜单（收件箱、无项目、领域、项目、分组），挂在按钮下面。
    func chooseDestination(from button: NSButton) {
        guard let snapshot = try? store.sidebar() else { return }
        let headings = snapshot.projects.flatMap { p in
            ((try? store.headings(in: p.id)) ?? []).filter { !$0.isArchived }
                .map { MoveMenuModel.Heading(id: $0.id, projectID: p.id, title: $0.title) }
        }
        guard let window = button.window else { return }
        let menu = MoveMenuController(model: MoveMenuModel(snapshot: snapshot, headings: headings, subject: .quickEntry,
                                                           current: destination),
                                      onPick: { [weak self] target in
                                          self?.closeDestinationMenu()
                                          self?.setDestination(target, snapshot: snapshot, headings: headings)
                                      }, onCancel: { [weak self] in self?.closeDestinationMenu() })
        _ = menu.view
        // 和主窗口的移动菜单同一个没有箭头的深色面板（L4），挂在按钮下面、左边对齐；关掉后焦点回快速添加。
        destinationPanel.show(menu, in: window, placement: .leftAligned, within: .screen) { [weak button] in
            guard let button, let window = button.window else { return nil }
            return window.convertToScreen(button.convert(button.bounds, to: nil))
        }
    }

    private func closeDestinationMenu() { destinationPanel.hide() }

    private let destinationPanel = AnchoredPanel()
    /// 打开着的目标菜单（测试读它）。
    var destinationMenu: AnchoredPanel? { destinationPanel.controller == nil ? nil : destinationPanel }

    private var destinationExists: Bool {
        guard let snapshot = try? store.sidebar() else { return false }
        switch destination {
        case .area(let id): return snapshot.areas.contains { $0.id == id }
        case .project(let id): return snapshot.projects.contains { $0.id == id }
        case .heading(let id, let project):
            return ((try? store.headings(in: project)) ?? []).contains { $0.id == id && !$0.isArchived }
        case .inbox, .noProject, .newProject: return true
        }
    }

    func setDestination(_ target: MoveTarget, snapshot: SidebarSnapshot? = nil, headings: [MoveMenuModel.Heading] = []) {
        destination = target
        let snapshot = snapshot ?? (try? store.sidebar())
        let title: String = switch target {
        case .area(let id): snapshot?.areas.first { $0.id == id }?.title ?? ""
        case .project(let id): snapshot?.projects.first { $0.id == id }?.title ?? ""
        case .heading(let id, _): headings.first { $0.id == id }?.title ?? ""
        case .noProject: localizer["move.no_project"]
        case .inbox, .newProject: localizer["view.inbox"]
        }
        // 按钮前面是那个列表的图标（Things：收件箱的托盘、项目的饼）；无项目是随时的图标。
        let icon: ListIcon = switch target {
        case .area: .area
        case .project, .heading: .project
        case .noProject: .anytime
        case .inbox, .newProject: .inbox
        }
        panel.setDestination(title: title, spoken: "\(localizer["move.quick_entry_button"]): \(title)",
                             icon: icon.image(size: 14, place: .content))
    }

    func create(_ draft: QuickAddDraft) throws {
        // 选过的项目、领域后来删了：回到收件箱，不让这一条存不进去。
        if destination != .inbox, destination != .noProject, !destinationExists { setDestination(.inbox) }
        // 标签在面板里打开后被删了：去掉它，不让整条存不进去。
        let live = Set(((try? store.tags()) ?? []).map(\.id))
        do {
            try store.quickEntry(title: draft.title, notes: draft.notes, ignored: draft.ignored, list: destinationList,
                                 when: draft.when, reminder: draft.reminder, deadline: draft.deadline,
                                 tags: draft.tags.compactMap(\.id).filter(live.contains),
                                 newTags: draft.tags.filter { $0.id == nil }.map(\.title), checklist: draft.checklist)
        } catch let error as StoreError {
            let key = "error.\(error.code)"
            throw Message(text: localizer[key] == key ? error.message : localizer[key])
        }
    }

    // MARK: - N19：When、标签、截止日的选择器

    private let pickerPanel = AnchoredPanel()
    /// 打开着的选择器（测试读它）。
    var picker: NSViewController? { pickerPanel.controller }

    /// 面板的图标、日期行、标签行、快捷键：在 `anchor` 下面打开卡片用的那个选择器。
    func pick(_ kind: QuickAddPick, from anchor: NSView) {
        guard let window = anchor.window else { return }
        let controller: NSViewController = switch kind {
        case .when: whenPicker()
        case .reminder: whenPicker(addingReminder: true)
        case .deadline: deadlinePicker()
        case .tags: tagPicker()
        }
        _ = controller.view
        pickerPanel.show(controller, in: window, placement: .leftAligned, within: .screen) { [weak anchor] in
            guard let anchor, let window = anchor.window else { return nil }
            return window.convertToScreen(anchor.convert(anchor.bounds, to: nil))
        }
        pickerPanel.onClose = { [weak self] in self?.closePicker() }
    }

    private func closePicker() { pickerPanel.hide() }

    /// `addingReminder`：⇧⌘A，停在「添加提醒」那一步（和主窗口一样）。
    func whenPicker(addingReminder: Bool = false) -> DatePickerController {
        let draft = panel.draft
        let hasDate = draft.when != nil && draft.when != .anytime
        let day: String? = switch draft.when {
        case .on(let d, true)? where d <= store.today: "tonight"
        case .on(let d, _)?: d > store.today ? d.description : nil
        default: nil
        }
        return DatePickerController(localizer: localizer, mode: .when, today: store.today, hasDate: hasDate,
                                    preview: { [store] in try? store.parseDate($0) },
                                    suggest: { [store] in store.dateCandidates($0, deadline: false) },
                                    reminder: draft.reminder, reminderDay: day, addingReminder: addingReminder) { [weak self] choice in
            guard let self else { return }
            closePicker()
            guard let choice else { return }
            applyWhen(choice)
        }
    }

    /// Jump Start 的选择 → 草稿的 When 和提醒。输入框的文字按核心的 parse_date 解析（和卡片里同一个解析）。
    func applyWhen(_ choice: DatePickerController.Choice) {
        let current = panel.draft
        switch choice {
        case .when(let when):
            // 按钮和月历不带时间：已有的提醒留着（卡片的 setWhen 一样，UX05）；清除时一起清掉。
            panel.setWhen(when, reminder: when == .anytime ? nil : current.reminder)
        case .text(let text):
            guard let p = try? store.parseDate(text), let when = p.when else { return }
            panel.setWhen(when, reminder: p.reminderTime ?? current.reminder)
        case .suggestion(let c):
            panel.setWhen(c.when, reminder: c.time ?? current.reminder)
        case .deadline:
            return
        }
    }

    func deadlinePicker() -> DatePickerController {
        DatePickerController(localizer: localizer, mode: .deadline, today: store.today, hasDate: panel.draft.deadline != nil,
                             suggest: { [store] in store.dateCandidates($0, deadline: true) }) { [weak self] choice in
            guard let self else { return }
            closePicker()
            guard case .deadline(let day)? = choice else { return }
            panel.setDeadline(day)
        }
    }

    /// 标签面板（M1 的同一个面板）：点一行打上或去掉，「新建标签“…”」先只记在草稿里，保存时才建（一次撤销）。
    func tagPicker() -> TagPickerController {
        let model = { [weak self] () -> (tags: [TagInfo], states: [TagState])? in
            guard let self else { return nil }
            let draft = panel.draft.tags
            let library = (try? store.tags()) ?? []
            let pending = draft.filter { $0.id == nil }.map { TagInfo(id: Self.pendingTagID($0.title), title: $0.title) }
            let states = draft.map { TagState(tagID: $0.id ?? Self.pendingTagID($0.title), isMixed: false) }
            return (library + pending, states)
        }
        let start = model() ?? ([], [])
        return TagPickerController(model: TagPickerModel(tags: start.tags, states: start.states), perform: { [weak self] action in
            guard let self else { return }
            var tags = panel.draft.tags
            switch action {
            case .set(let id, true):
                if let tag = ((try? store.tags()) ?? []).first(where: { $0.id == id }) {
                    tags.append(QuickAddTag(id: tag.id, title: tag.title))
                } else if let name = Self.pendingTitle(id) {
                    tags.append(QuickAddTag(id: nil, title: name))
                }
            case .set(let id, false):
                tags.removeAll { ($0.id ?? Self.pendingTagID($0.title)) == id }
            case .create(let name):
                let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty, !tags.contains(where: { $0.title.lowercased() == name.lowercased() }) {
                    tags.append(QuickAddTag(id: nil, title: name))
                }
            }
            panel.setTags(tags)
        }, reload: model, onCancel: { [weak self] in self?.closePicker() })
    }

    /// 还没建的标签在标签面板里的临时 ID。
    private static let pendingPrefix = "quickadd.new:"
    private static func pendingTagID(_ title: String) -> String { pendingPrefix + title }
    private static func pendingTitle(_ id: String) -> String? {
        id.hasPrefix(pendingPrefix) ? String(id.dropFirst(pendingPrefix.count)) : nil
    }

    private struct Message: Error, CustomStringConvertible { let text: String; var description: String { text } }

    private func makePanel() -> QuickAddPanelController {
        var texts = QuickAddTexts()
        let l = localizer
        texts.placeholder = l["quick_add.placeholder"]
        texts.notes = l["quick_add.notes"]
        texts.cancel = l["quick_add.cancel"]
        texts.save = l["quick_add.save"]
        texts.needsTitle = l["quick_add.needs_title"]
        texts.whenWins = l["quick_add.preview.when_wins"]
        let invalid = l["quick_add.preview.invalid"], failed = l["quick_add.save_failed"]
        texts.invalid = { String(format: invalid, $0) }
        texts.saveFailed = { String(format: failed, $0) }
        let panel = QuickAddPanelController(
            create: { [weak self] in try self?.create($0) },
            preview: { [weak self] in self?.preview($0, $1) },
            texts: texts,
            onLatency: { ErrandApplication.log(String(format: "quick add focus %.1fms painted %.1fms",
                                                       $0.focus * 1000, $0.painted * 1000)) })
        panel.onChooseDestination = { [weak self] in self?.chooseDestination(from: $0) }
        panel.onPick = { [weak self] kind, anchor in self?.pick(kind, from: anchor) }
        panel.today = { [store] in store.today }
        panel.setDestination(title: l["view.inbox"], spoken: "\(l["move.quick_entry_button"]): \(l["view.inbox"])")
        return panel
    }
}
