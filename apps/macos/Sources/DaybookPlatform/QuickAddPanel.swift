// 快速添加面板（design.md §4.5、ui-design.md §5.5）。启动时创建一次，之后只显示 / 隐藏。
// 非激活浮动面板：成为 key 接收键盘输入，但不激活本应用、不切走用户当前的应用。
// A1 只有单行标题；NlpDate 高亮、备注、⌘↩ 保存并继续在 B 阶段补上。

import AppKit

/// 无边框面板默认不能成为 key，输入框就拿不到键盘；这里显式允许。
final class QuickAddPanelWindow: NSPanel {
    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }
}

@MainActor
public final class QuickAddPanelController: NSObject, NSTextFieldDelegate {
    /// 一次显示的耗时。`focus`：请求显示 → 面板为 key 且输入框持有字段编辑器（可以接收按键）。
    /// `painted`：请求显示 → 下一轮主线程循环（AppKit 已提交这一帧的绘制）。
    public struct Latency: Sendable {
        public let focus: TimeInterval
        public let painted: TimeInterval
    }

    public static let width: CGFloat = 560

    let panel: QuickAddPanelWindow
    let field = NSTextField()
    let errorLabel = NSTextField(labelWithString: "")
    private var state = QuickAddState()
    private let create: @MainActor (String) throws -> Void
    private let onLatency: @MainActor (Latency) -> Void
    private var requestedAt: TimeInterval = 0

    public var isVisible: Bool { panel.isVisible }

    /// - Parameter create: 把标题交给核心（`createTodo`）；抛错时面板保留输入并显示错误。
    public init(
        create: @escaping @MainActor (String) throws -> Void,
        onLatency: @escaping @MainActor (Latency) -> Void = { _ in }
    ) {
        self.create = create
        self.onLatency = onLatency
        panel = QuickAddPanelWindow(
            contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 64),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        super.init()

        panel.isFloatingPanel = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.becomesKeyOnlyIfNeeded = false
        // 在任何桌面、包括别的应用的全屏空间里都能弹出
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .transient]
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true

        let background = NSVisualEffectView()
        background.material = .popover
        background.state = .active
        background.wantsLayer = true
        background.layer?.cornerRadius = 12
        background.layer?.masksToBounds = true

        field.placeholderString = "新待办"
        field.font = .systemFont(ofSize: 18)
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.cell?.usesSingleLineMode = true
        field.cell?.wraps = false
        field.cell?.isScrollable = true
        field.delegate = self
        field.setAccessibilityIdentifier("quickadd.title")
        errorLabel.textColor = .systemRed
        errorLabel.font = .systemFont(ofSize: 11)
        errorLabel.isHidden = true

        let stack = NSStackView(views: [field, errorLabel])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 2
        stack.edgeInsets = NSEdgeInsets(top: 18, left: 18, bottom: 14, right: 18)
        stack.translatesAutoresizingMaskIntoConstraints = false
        background.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: background.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: background.trailingAnchor),
            stack.topAnchor.constraint(equalTo: background.topAnchor),
            stack.bottomAnchor.constraint(equalTo: background.bottomAnchor),
            field.widthAnchor.constraint(equalTo: stack.widthAnchor, constant: -36),
        ])
        panel.contentView = background

        NotificationCenter.default.addObserver(
            self, selector: #selector(panelDidBecomeKey), name: NSWindow.didBecomeKeyNotification, object: panel
        )
    }

    public func requestShow(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        requestedAt = time
        apply(state.requestShow(at: time))
    }

    public func cancel() {
        apply(state.cancel())
    }

    // MARK: - NSTextFieldDelegate

    public func control(_ control: NSControl, textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        switch selector {
        case #selector(NSResponder.insertNewline(_:)):
            apply(state.submit(field.stringValue))
            return true
        case #selector(NSResponder.cancelOperation(_:)):
            apply(state.cancel())
            return true
        default:
            return false
        }
    }

    // MARK: - 状态机副作用

    private func apply(_ effect: QuickAddState.Effect) {
        switch effect {
        case .none:
            break
        case .show:
            field.stringValue = ""
            errorLabel.isHidden = true
            position()
            panel.orderFrontRegardless()
            panel.makeKey()
            panel.makeFirstResponder(field)
            checkFocus()
        case .refocus:
            panel.makeKey()
            panel.makeFirstResponder(field)
        case .hide:
            panel.orderOut(nil)
        case .create(let title):
            do {
                try create(title)
                apply(state.didCreate())
            } catch {
                apply(state.didFailToCreate(message: String(describing: error)))
            }
        case .showError(let message):
            errorLabel.stringValue = "没有保存：\(message)"
            errorLabel.isHidden = false
        }
    }

    /// 屏幕上 1/3 处居中（ui-design.md §5.5），跟随鼠标所在的屏幕。
    private func position() {
        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main
        guard let visible = screen?.visibleFrame else { return }
        let size = panel.frame.size
        panel.setFrameOrigin(NSPoint(
            x: visible.midX - size.width / 2,
            y: visible.maxY - visible.height / 3 - size.height / 2
        ))
    }

    @objc private func panelDidBecomeKey() {
        checkFocus()
    }

    /// 面板成为 key 且输入框持有字段编辑器时，按键就会进到输入框。
    private func checkFocus() {
        guard panel.isKeyWindow, field.currentEditor() != nil,
              let focus = state.didFocusInput(at: ProcessInfo.processInfo.systemUptime)
        else { return }
        let requestedAt = requestedAt
        DispatchQueue.main.async { [onLatency] in
            let painted = ProcessInfo.processInfo.systemUptime - requestedAt
            MainActor.assumeIsolated { onLatency(Latency(focus: focus, painted: painted)) }
        }
    }
}

#if DEBUG
extension QuickAddPanelController {
    /// 测试用：不把面板放上屏幕，直接进入编辑态（避免单测抢走用户的键盘焦点）。
    func beginEditingOffscreenForTesting() {
        _ = state.requestShow(at: 0)
        _ = state.didFocusInput(at: 0)
    }

    var phaseForTesting: QuickAddState.Phase { state.phase }
}
#endif
