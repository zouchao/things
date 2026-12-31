// 快速查找控制器：⌘F / Type Travel 打开，异步调核心搜索，结果按请求序号交回模型。
// 视图（NSPanel + NSTextField + 结果表）在 B5 集成时接上：把文字变化、↑↓、Return、Esc 转给这里，
// 组字状态用 InputMethodState.isComposing 读字段编辑器。

import ErrandCommands
import Foundation

/// 标题搜索，对应 `Core::search(query, SearchScope::QuickFind)`：领域、项目、分组标题、标签、任务。
/// 集成层用绑定实现；会在后台调用，不阻塞主线程。
public typealias TaskSearching = @Sendable (String) async throws -> [TaskHit]

@MainActor
public final class QuickFindController {
    public private(set) var model: QuickFindModel
    public private(set) var isOpen = false
    private let search: TaskSearching
    private let typedDay: @MainActor (String) -> TypedDay?
    /// 这个快速跳转现在该不该出现（N73：关掉的集成不出现）。
    private let isJumpAvailable: @MainActor (QuickJump) -> Bool
    private let jump: @MainActor (QuickFindDestination) -> Void
    /// ⌘Return、⌘ 点结果（M2，Things）：在新窗口跳过去。
    private let jumpInNewWindow: @MainActor (QuickFindDestination) -> Void
    private var inFlight: [Task<Void, Never>] = []

    public init(localizer: Localizer, search: @escaping TaskSearching,
                typedDay: @escaping @MainActor (String) -> TypedDay? = { _ in nil },
                isJumpAvailable: @escaping @MainActor (QuickJump) -> Bool = { _ in true },
                jump: @escaping @MainActor (QuickFindDestination) -> Void = { _ in },
                jumpInNewWindow: (@MainActor (QuickFindDestination) -> Void)? = nil) {
        model = QuickFindModel(localizer: localizer)
        self.search = search
        self.typedDay = typedDay
        self.isJumpAvailable = isJumpAvailable
        self.jump = jump
        self.jumpInNewWindow = jumpInNewWindow ?? jump
    }

    /// 按现在的启用态重算快速跳转（N73）：每次打开、换字都问一遍；面板开着时集成被开关了，外面也调它。
    public func refreshJumps() {
        model.setHiddenJumps(Set(QuickJump.allCases.filter { !isJumpAvailable($0) }))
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
        refreshJumps()
        guard let request = model.setQuery(text, composing: composing, day: composing ? nil : typedDay(text)) else { return }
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

    /// Return。组字期间返回 false，交给输入法选字；否则跳转并关闭。`inNewWindow`：⌘Return，在新窗口跳过去
    /// （继续搜索、快速跳转里的设置照旧在这个窗口）。
    @discardableResult
    public func returnPressed(composing: Bool, inNewWindow: Bool = false) -> Bool {
        guard let destination = model.confirmIfNotComposing(composing: composing) else { return false }
        close()
        if inNewWindow, Self.opensInNewWindow(destination) { jumpInNewWindow(destination) } else { jump(destination) }
        return true
    }

    static func opensInNewWindow(_ destination: QuickFindDestination) -> Bool {
        switch destination {
        case .continueSearch, .quickJump(.settings): false
        default: true
        }
    }

    /// 测试用：等已发出的搜索都处理完。
    func settle() async {
        let tasks = inFlight
        for task in tasks { await task.value }
        inFlight.removeAll { t in tasks.contains { $0 == t } }
    }
}
