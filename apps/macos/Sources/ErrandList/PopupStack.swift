// N21：弹出的东西点外面就关，一次只开一个（用户：「点外面要关闭，且这些深色的面板，当我点到他们外面的时候也该关闭」）。
// 所有弹出层共用这一个栈：深色面板（AnchoredPanel：Jump Start、截止日、标签、移动、重复、导航、查找、新建列表）、
// 卡片里的日期 / 标签下拉列表，和快速添加面板本身。
// - 点到弹出层外面（本应用的别的窗口、同一窗口的别处）：关掉。面板型（.popover）这一下不传给下面的控件
//   （Things 的弹出菜单、系统菜单都这样：先关掉，再点一下才是点控件）；窗口型（.window，快速添加）关掉，点击照常传下去；
// - 点到别的应用、桌面：全部关掉（全局监视器）；key 窗口挪走（⌘Tab、别的应用）：能拿 key、但已经不拥有 key 的都关掉；
// - 层级：在快速添加上打开的选择器是它的上层（over）。用选择器、点快速添加本身都不会关快速添加；
//   点快速添加只关它上面的选择器；
// - 打开一个，除了它的下层以外的都关掉：任何时候只有一个选择器开着；
// - 监视器只在有东西开着时装着，最后一个关掉就撤掉。

import AppKit

@MainActor
public final class PopupStack {
    /// 应用里的那一个。跑测试时不看别的应用（用户在别的应用里点、切应用不该关掉测试开着的面板）。
    /// 看 XCTest 载入了没有：XCTestConfigurationFilePath 只有 Xcode 会设，`swift test` 不设（N23）。
    public static let shared = PopupStack(watchesOtherApps: NSClassFromString("XCTestCase") == nil)

    public enum Kind: Sendable {
        /// 选择器、菜单：点外面关掉并吞掉这一下。
        case popover
        /// 快速添加这种独立的窗口：点外面关掉，点击照常传下去。
        case window
    }

    public final class Entry {
        fileprivate let windows: [NSWindow]
        fileprivate let kind: Kind
        fileprivate weak var parent: Entry?
        fileprivate let takesKey: Bool
        fileprivate let contains: (NSWindow, NSPoint) -> Bool
        fileprivate let close: (Entry) -> Void

        fileprivate init(windows: [NSWindow], kind: Kind, takesKey: Bool, parent: Entry?,
                         contains: @escaping (NSWindow, NSPoint) -> Bool, close: @escaping (Entry) -> Void) {
            self.windows = windows
            self.kind = kind
            self.takesKey = takesKey
            self.parent = parent
            self.contains = contains
            self.close = close
        }

        fileprivate func isWithin(_ other: Entry) -> Bool {
            var e: Entry? = self
            while let current = e {
                if current === other { return true }
                e = current.parent
            }
            return false
        }
    }

    /// 按打开的顺序。
    private var entries: [Entry] = []
    private var localMonitor: Any?
    private var globalMonitor: Any?
    private var resignObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?

    /// 现在拥有 key 的窗口（测试换掉）。非激活面板在应用不在前台时也是 key，所以看窗口自己，不看 NSApp.keyWindow。
    public var keyWindow: () -> NSWindow? = { NSApp.windows.first { $0.isKeyWindow } }

    /// 装不装全局监视器和应用切换的通知（点到别的应用、别的应用到前台）。
    let watchesOtherApps: Bool

    public init(watchesOtherApps: Bool = false) {
        self.watchesOtherApps = watchesOtherApps
    }

    public var isEmpty: Bool { entries.isEmpty }
    public var count: Int { entries.count }
    var isMonitoring: Bool { localMonitor != nil || globalMonitor != nil || resignObserver != nil || activationObserver != nil }

    /// 登记一个打开的弹出层。`over`：它的下层（快速添加）；nil 时是最底层。`contains`：哪些点算在它里面
    /// （默认是它自己的窗口；卡片的下拉列表还算上卡片里的输入框）。`close`：要它关掉时调用，它关掉后调 `remove`。
    /// `takesKey`：它拿着 key（面板、快速添加）；key 去了别处就关。卡片的下拉列表不拿 key（焦点在卡片的输入框里），
    /// 结束编辑由卡片自己管。先关掉除了 `over` 和它的下层以外的所有弹出层。
    @discardableResult
    public func open(windows: [NSWindow], kind: Kind, takesKey: Bool = true, over parent: Entry?,
                     contains: ((NSWindow, NSPoint) -> Bool)? = nil, close: @escaping (Entry) -> Void) -> Entry {
        let entry = Entry(windows: windows, kind: kind, takesKey: takesKey, parent: parent,
                          contains: contains ?? { w, _ in windows.contains { $0 === w } }, close: close)
        dismiss(entries.filter { e in parent.map { !$0.isWithin(e) } ?? true })
        entries.append(entry)
        updateMonitoring()
        return entry
    }

    /// 弹出层自己关掉了（选好了、Esc、发起者收起）：从栈里拿掉，它上面的一起关掉。
    public func remove(_ entry: Entry) {
        guard entries.contains(where: { $0 === entry }) else { return }
        dismiss(entries.filter { $0 !== entry && $0.isWithin(entry) })
        entries.removeAll { $0 === entry }
        updateMonitoring()
    }

    public func closeAll() { dismiss(entries) }

    /// 拥有 `window` 的弹出层（在它上面打开的选择器以它为下层）。
    public func entry(owning window: NSWindow?) -> Entry? {
        guard let window else { return nil }
        return entries.last { e in e.windows.contains { $0 === window } }
    }

    /// 本应用里按下鼠标（窗口坐标）。返回 true 表示这一下用来关掉了选择器，不再往下传。
    public func mouseDown(in window: NSWindow?, at point: NSPoint) -> Bool {
        guard let window, !entries.isEmpty else { return false }
        let inside = entries.last { $0.contains(window, point) }
        // 弹出菜单（重复对话框里的下拉框）、系统菜单这类不归我们管的菜单窗口：当成在里面。
        if inside == nil, window.level >= .popUpMenu { return false }
        let closing = entries.filter { e in inside.map { !$0.isWithin(e) } ?? true }
        dismiss(closing)
        return closing.contains { $0.kind == .popover }
    }

    /// 点到别的应用、桌面。
    public func mouseDownInAnotherApp() { closeAll() }

    /// 别的应用到了前台（⌘Tab、点了别的应用）：全部关掉。
    public func anotherAppDidActivate() { closeAll() }

    /// key 窗口变了：拿 key 的弹出层，key 去了本应用不归它的窗口（主窗口）就关掉；交给它上面的选择器不算离开。
    /// 本应用没有 key 窗口（别的应用、聚焦搜索拿走了键盘）：没有选择器开着时关掉；有选择器开着时留着
    /// （应用不在前台时选择器可能还没拿到 key，正在用它），等别的应用到前台、点到外面再关。
    public func keyDidChange() {
        // 先问弹出层自己的窗口：非激活面板拿了 key，主窗口、输入法的窗口可能同时还说自己是 key（N23）。
        let key = entries.reversed().lazy.flatMap(\.windows).first { $0.isKeyWindow } ?? keyWindow()
        if key == nil {
            guard !entries.contains(where: { $0.parent != nil }) else { return }
            return dismiss(entries.filter(\.takesKey))
        }
        let owner = entry(owning: key)
        dismiss(entries.filter { e in e.takesKey && !(owner.map { $0.isWithin(e) } ?? false) })
    }

    /// 从上往下关（后开的先关），每个只关一次。
    private func dismiss(_ list: [Entry]) {
        for entry in list.reversed() where entries.contains(where: { $0 === entry }) {
            entries.removeAll { $0 === entry }
            entry.close(entry)
        }
        updateMonitoring()
    }

    private func updateMonitoring() {
        if entries.isEmpty {
            if let localMonitor { NSEvent.removeMonitor(localMonitor) }
            if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
            if let resignObserver { NotificationCenter.default.removeObserver(resignObserver) }
            if let activationObserver { NSWorkspace.shared.notificationCenter.removeObserver(activationObserver) }
            localMonitor = nil
            globalMonitor = nil
            resignObserver = nil
            activationObserver = nil
            return
        }
        guard !isMonitoring else { return }
        let mask: NSEvent.EventTypeMask = [.leftMouseDown, .rightMouseDown, .otherMouseDown]
        localMonitor = NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] event in
            let window = event.window, point = event.locationInWindow
            let swallow = MainActor.assumeIsolated { self?.mouseDown(in: window, at: point) ?? false }
            return swallow ? nil : event
        }
        if watchesOtherApps {
            globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] _ in
                MainActor.assumeIsolated { self?.mouseDownInAnotherApp() }
            }
        }
        // 弹出层的窗口不再是 key：下一轮再看 key 去了哪（这时新的 key 窗口才定下来；交给自己的选择器不算离开）。
        resignObserver = NotificationCenter.default.addObserver(forName: NSWindow.didResignKeyNotification, object: nil,
                                                                queue: nil) { [weak self] note in
            let window = note.object as? NSWindow
            MainActor.assumeIsolated {
                guard let self, self.entry(owning: window) != nil else { return }
                DispatchQueue.main.async { MainActor.assumeIsolated { self.keyDidChange() } }
            }
        }
        guard watchesOtherApps else { return }
        let me = ProcessInfo.processInfo.processIdentifier
        activationObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: nil
        ) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            guard let pid = app?.processIdentifier, pid != me else { return }
            MainActor.assumeIsolated { self?.anotherAppDidActivate() }
        }
    }
}
