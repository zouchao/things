// `daybook://` 外部入口（T25、design.md §9.1）。解析和「允许外部添加」的检查都在核心的 open_url，
// 这里只负责定位：新建后和 show 一样在所属列表里选中它。参数非法、写操作未开启时提示错误码文案。
// 系统经 Apple Event（kAEGetURL）把链接交给应用（DaybookApplication 在启动前装好处理者）；
// 通知点击的 userInfo 里也是同样的链接（design.md §4.6）。

import AppKit
import DaybookCoreStore
import DaybookStore

@MainActor
public final class URLHandler {
    private let store: CoreTaskStore
    /// 在哪个窗口里显示：应用的活动窗口（M2 多窗口）。
    private let window: () -> MainWindowController?
    private let report: (Error) -> Void

    public init(store: CoreTaskStore, window: @escaping () -> MainWindowController?, report: @escaping (Error) -> Void) {
        self.store = store
        self.window = window
        self.report = report
    }

    public func open(_ url: String) {
        DaybookApplication.log("open url \(url.prefix(200))")
        do {
            switch try store.openURL(url) {
            case .created(let id), .showItem(let id): window()?.reveal(id)
            case .showView(let view): window()?.show(view)
            }
        } catch {
            report(error)
        }
    }
}
