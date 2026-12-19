// `daybook://` 外部入口（T25、design.md §9.1）。解析和「允许外部添加」的检查都在核心的 open_url，
// 这里只负责定位：新建后和 show 一样在所属列表里选中它。参数非法、写操作未开启时提示错误码文案。
// 系统经 Apple Event（kAEGetURL）把链接交给应用；通知点击的 userInfo 里也是同样的链接（design.md §4.6）。

import AppKit
import DaybookCoreStore
import DaybookStore

@MainActor
public final class URLHandler: NSObject {
    private let store: CoreTaskStore
    private weak var window: MainWindowController?
    private let report: (Error) -> Void

    public init(store: CoreTaskStore, window: MainWindowController?, report: @escaping (Error) -> Void) {
        self.store = store
        self.window = window
        self.report = report
    }

    /// 注册为 `daybook://` 的处理者（Info.plist 里登记了 CFBundleURLTypes）。
    public func install() {
        NSAppleEventManager.shared().setEventHandler(
            self, andSelector: #selector(handle(_:reply:)),
            forEventClass: AEEventClass(kInternetEventClass), andEventID: AEEventID(kAEGetURL))
    }

    @objc private func handle(_ event: NSAppleEventDescriptor, reply: NSAppleEventDescriptor) {
        guard let url = event.paramDescriptor(forKeyword: keyDirectObject)?.stringValue else { return }
        DaybookApplication.log("open url \(url.prefix(200))")
        open(url)
    }

    public func open(_ url: String) {
        do {
            switch try store.openURL(url) {
            case .created(let id), .showItem(let id): window?.reveal(id)
            case .showView(let view): window?.show(view)
            }
        } catch {
            report(error)
        }
    }
}
