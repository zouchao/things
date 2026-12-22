// 全局快速添加（T18、design.md §4.5、ui-design §5.5 / §7）：把 A1 的面板接进应用。
// - 预览：每次输入调用核心的 parse_date，识别片段高亮，下方"→ 2026-12-25 · 提醒 20:00"；
// - 回车：核心的 QuickEntry（没识别出日期进收件箱，否则按解析出的 When），主窗口经变更通知刷新；
// - 快捷键：Mac 不预设，首次启用时提示录制，可跳过（HotKeyBinding）；菜单「快速添加」随时可用。
// - C5 快速添加并自动填充（⌃⌥Space，可在设置里改）：按下时读最前面的应用，读到的内容填进面板；
//   读不到（没有权限）时面板照常打开、为空，底部一行说明。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookPlatform
import DaybookStore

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
            DaybookApplication.log("autofill hotkey \(combo.display) unavailable")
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
        let popover = NSPopover()
        let menu = MoveMenuController(model: MoveMenuModel(snapshot: snapshot, headings: headings, subject: .quickEntry,
                                                           current: destination),
                                      onPick: { [weak self, weak popover] target in
                                          popover?.close()
                                          self?.setDestination(target, snapshot: snapshot, headings: headings)
                                      }, onCancel: { [weak popover] in popover?.close() })
        _ = menu.view
        popover.behavior = .transient
        popover.appearance = NSAppearance(named: .darkAqua)
        popover.contentViewController = menu
        popover.contentSize = menu.preferredContentSize
        popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
        destinationMenu = popover
    }

    private(set) var destinationMenu: NSPopover?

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
        panel.setDestination(title: title, spoken: "\(localizer["move.quick_entry_button"]): \(title)")
    }

    func create(_ draft: QuickAddDraft) throws {
        // 选过的项目、领域后来删了：回到收件箱，不让这一条存不进去。
        if destination != .inbox, destination != .noProject, !destinationExists { setDestination(.inbox) }
        do {
            try store.quickEntry(title: draft.title, notes: draft.notes, ignored: draft.ignored, list: destinationList)
        } catch let error as StoreError {
            let key = "error.\(error.code)"
            throw Message(text: localizer[key] == key ? error.message : localizer[key])
        }
    }

    private struct Message: Error, CustomStringConvertible { let text: String; var description: String { text } }

    private func makePanel() -> QuickAddPanelController {
        var texts = QuickAddTexts()
        let l = localizer
        texts.placeholder = l["quick_add.placeholder"]
        texts.notes = l["quick_add.notes"]
        texts.hint = l["quick_add.hint"]
        texts.draftKept = l["quick_add.draft_kept"]
        texts.discard = l["quick_add.discard"]
        texts.discardButton = l["quick_add.discard_button"]
        let invalid = l["quick_add.preview.invalid"], failed = l["quick_add.save_failed"]
        texts.invalid = { String(format: invalid, $0) }
        texts.saveFailed = { String(format: failed, $0) }
        let panel = QuickAddPanelController(
            create: { [weak self] in try self?.create($0) },
            preview: { [weak self] in self?.preview($0, $1) },
            texts: texts,
            onLatency: { DaybookApplication.log(String(format: "quick add focus %.1fms painted %.1fms",
                                                       $0.focus * 1000, $0.painted * 1000)) })
        panel.onChooseDestination = { [weak self] in self?.chooseDestination(from: $0) }
        panel.setDestination(title: l["view.inbox"], spoken: "\(l["move.quick_entry_button"]): \(l["view.inbox"])")
        return panel
    }

    /// 首次启动：询问是否录制全局快捷键（ui-design §7「首次启用时录制」、规则 3「首次录制可跳过」）。
    public func offerFirstRecording(record: () -> HotKeyCombo?) -> HotKeyBinding.Outcome? {
        guard binding.shouldOfferFirstRecording else { return nil }
        guard let combo = record() else {
            binding.skipFirstRecording()
            return nil
        }
        return binding.record(combo)
    }
}
