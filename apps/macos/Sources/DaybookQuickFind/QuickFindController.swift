// 快速查找控制器：⌘F / Type Travel 打开，异步调核心搜索，结果按请求序号交回模型。
// 视图（NSPanel + NSTextField + 结果表）在 B5 集成时接上：把文字变化、↑↓、Return、Esc 转给这里，
// 组字状态用 InputMethodState.isComposing 读字段编辑器。

import DaybookCommands
import Foundation

/// 任务与项目的标题搜索，对应 `Core::search(query, SearchScope::QuickFind)`。
/// FFI 导出 search 之后由集成层用绑定实现；会在后台调用，不阻塞主线程。
public typealias TaskSearching = @Sendable (String) async throws -> [TaskHit]

@MainActor
public final class QuickFindController {
    public private(set) var model: QuickFindModel
    public private(set) var isOpen = false
    private let search: TaskSearching
    private let jump: @MainActor (QuickFindDestination) -> Void
    private var inFlight: [Task<Void, Never>] = []

    public init(localizer: Localizer, sources: QuickFindSources = StaticQuickFindSources(),
                search: @escaping TaskSearching,
                jump: @escaping @MainActor (QuickFindDestination) -> Void = { _ in }) {
        model = QuickFindModel(localizer: localizer, sources: sources)
        self.search = search
        self.jump = jump
    }

    /// ⌘F 传 nil；Type Travel 传键入的第一个字符，填进查找框（§5.13）。
    public func open(typing first: String?) {
        isOpen = true
        textDidChange(first ?? "", composing: false)
    }

    public func close() {
        isOpen = false
        inFlight.forEach { $0.cancel() }
        inFlight = []
        _ = model.setQuery("", composing: false)
    }

    public func textDidChange(_ text: String, composing: Bool) {
        guard let request = model.setQuery(text, composing: composing) else { return }
        let search = search
        inFlight.append(Task { [weak self] in
            let hits: [TaskHit]?
            do { hits = try await search(request.query) } catch { hits = nil }
            guard let self, !Task.isCancelled else { return }
            if let hits { model.receive(hits, for: request) } else { model.searchFailed(for: request) }
        })
    }

    public func moveSelection(by delta: Int) {
        model.moveSelection(by: delta)
    }

    /// Return。组字期间返回 false，交给输入法选字；否则跳转并关闭。
    @discardableResult
    public func returnPressed(composing: Bool) -> Bool {
        guard let destination = model.confirmIfNotComposing(composing: composing) else { return false }
        close()
        jump(destination)
        return true
    }

    /// 测试用：等已发出的搜索都处理完。
    func settle() async {
        let tasks = inFlight
        for task in tasks { await task.value }
        inFlight.removeAll { t in tasks.contains { $0 == t } }
    }
}
