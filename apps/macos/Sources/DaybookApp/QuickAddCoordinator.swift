// 全局快速添加（T18、design.md §4.5、ui-design §5.5 / §7）：把 A1 的面板接进应用。
// - 预览：每次输入调用核心的 parse_date，识别片段高亮，下方"→ 2026-12-25 · 提醒 20:00"；
// - 回车：核心的 QuickEntry（没识别出日期进收件箱，否则按解析出的 When），主窗口经变更通知刷新；
// - 快捷键：Mac 不预设，首次启用时提示录制，可跳过（HotKeyBinding）；菜单「快速添加」随时可用。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookPlatform
import DaybookStore

@MainActor
public final class QuickAddCoordinator {
    private let store: CoreTaskStore
    private let localizer: Localizer
    public let binding: HotKeyBinding
    public private(set) lazy var panel: QuickAddPanelController = makePanel()

    public init(store: CoreTaskStore, localizer: Localizer, defaults: UserDefaults = .standard,
                registrar: HotKeyRegistering = CarbonHotKeyRegistrar()) {
        self.store = store
        self.localizer = localizer
        // 快捷键回调要找回 self，但 binding 在 self 初始化完之前就要建好：经一个弱引用盒子转一下。
        let target = WeakTarget()
        binding = HotKeyBinding(defaults: defaults, registrar: registrar) { time in target.value?.show(at: time) }
        target.value = self
    }

    @MainActor private final class WeakTarget {
        weak var value: QuickAddCoordinator?
    }

    /// 启动时：注册已保存的快捷键，预先创建面板（首次显示也不用等创建）。
    public func start() {
        binding.activate()
        _ = panel
    }

    public func show(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        panel.requestShow(at: time)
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

    func create(_ draft: QuickAddDraft) throws {
        do {
            try store.quickEntry(title: draft.title, notes: draft.notes, ignored: draft.ignored)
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
        let invalid = l["quick_add.preview.invalid"], failed = l["quick_add.save_failed"]
        texts.invalid = { String(format: invalid, $0) }
        texts.saveFailed = { String(format: failed, $0) }
        return QuickAddPanelController(
            create: { [weak self] in try self?.create($0) },
            preview: { [weak self] in self?.preview($0, $1) },
            texts: texts,
            onLatency: { DaybookApplication.log(String(format: "quick add focus %.1fms painted %.1fms",
                                                       $0.focus * 1000, $0.painted * 1000)) })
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
