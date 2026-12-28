// N42：应用把库发布给小组件。扩展是沙盒化的，读不到应用的库目录，所以每次提交后把库完整地
// 复制一份进共享容器，再让系统重画（WidgetCenter.reloadTimelines）。Things 的文章 5015936 也说
// 「要看到最新数据，主应用得在跑」——这里就是那个「跑着的时候把数据递过去」的一步。
//
// 一串连续的命令（拖动排序、批量完成）只写一份：合并 0.5 秒内的变更。

import ErrandCoreStore
import Foundation
import WidgetKit

/// 系统认的小组件名字（reloadTimelines(ofKind:) 用）。
public enum WidgetKind {
    public static let list = "app.errand.widget.list"
}

@MainActor
public final class WidgetShareController {
    private let store: CoreTaskStore
    private let library: WidgetLibrary
    private let reload: () -> Void
    private let coalesce: TimeInterval
    private var token: UInt64?
    private var pending: DispatchWorkItem?
    /// 最近一次发布失败的原因（磁盘满、共享容器不可写）；成功时清空。界面不弹窗，只记日志。
    public private(set) var lastError: String?
    private let report: (String) -> Void

    /// `library` 必传：默认成 `shared()` 的话，换了 `ERRAND_DATA_DIR` 的试用会把副本写进用户真的目录。
    /// 应用侧用 `WidgetLibrary.forApp(dataDirectory:)`。
    public init(store: CoreTaskStore, library: WidgetLibrary,
                coalesce: TimeInterval = 0.5,
                reload: @escaping () -> Void = { WidgetCenter.shared.reloadTimelines(ofKind: WidgetKind.list) },
                report: @escaping (String) -> Void = { FileHandle.standardError.write(Data(($0 + "\n").utf8)) }) {
        self.store = store
        self.library = library
        self.reload = reload
        self.coalesce = coalesce
        self.report = report
        publish()
        token = store.subscribe { [weak self] _ in self?.schedule() }
    }

    public func stop() {
        if let token { store.unsubscribe(token) }
        token = nil
        pending?.cancel()
        pending = nil
    }

    /// 立刻写一份副本并让系统重画。
    public func publish() {
        do {
            try library.publish(from: store)
            lastError = nil
            reload()
        } catch {
            lastError = String(describing: error)
            report("errand: widget copy failed: \(error)")
        }
    }

    private func schedule() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.publish() }
        pending = work
        DispatchQueue.main.asyncAfter(deadline: .now() + coalesce, execute: work)
    }
}
