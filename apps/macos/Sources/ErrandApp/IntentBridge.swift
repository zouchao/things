// N41：快捷指令动作和界面的接线。动作那边只认 IntentPresenting（ErrandIntents 不依赖 ErrandApp），
// 这里把它接到活动窗口上：显示清单、定位到项、读选中项、把内容预填进快速添加面板。
// 需要界面的动作顺带把应用激活（Things 的 Open List / Show Items 就是「打开 Things 并显示」）。

import AppKit
import ErrandCoreStore
import ErrandIntents
import ErrandPlatform
import ErrandStore

@MainActor
final class AppIntentPresenter: IntentPresenting {
    private weak var app: ErrandApplication?

    init(_ app: ErrandApplication) {
        self.app = app
    }

    func presentList(_ view: ViewID, tags: [String]) {
        guard let app else { return }
        app.showMainWindow()
        guard let window = app.activeWindow else { return }
        window.show(view)
        window.list.setTagFilters(tags)
    }

    func presentItem(_ id: TaskID) {
        guard let app else { return }
        app.showMainWindow()
        app.activeWindow?.reveal(id)
    }

    func presentItems(_ ids: [TaskID]) {
        guard let app else { return }
        app.showMainWindow()
        app.activeWindow?.showItems(ids)
    }

    var selectedItems: [TaskID] { app?.activeWindow?.list.selection ?? [] }

    func presentQuickEntry(_ draft: IntentQuickEntry) {
        guard let app, let quickAdd = app.quickAdd else { return }
        let titles = ((try? app.store?.tags()) ?? []).reduce(into: [String: String]()) { $0[$1.id] = $1.title }
        let filled = QuickAddDraft(title: draft.title, notes: draft.notes, when: draft.when, reminder: draft.reminder,
                                   deadline: draft.deadline,
                                   tags: draft.tags.map { QuickAddTag(id: $0, title: titles[$0] ?? "") },
                                   checklist: draft.checklist)
        quickAdd.show(prefill: filled, destination: Self.target(draft))
    }

    /// 预填的目的清单：项目、领域、分组标题；nil 是收件箱。
    private static func target(_ draft: IntentQuickEntry) -> MoveTarget? {
        guard let list = draft.list else { return nil }
        switch ViewID(key: list) {
        case .project(let id): return .project(id)
        case .area(let id): return .area(id)
        case .heading(let id): return draft.listProject.map { .heading(id: id, project: $0) }
        default: return nil
        }
    }
}

extension ErrandApplication {
    /// 启动时装好动作的运行时：数据源就是界面这一个，窗口经活动窗口找。
    func installIntentRuntime(store: CoreTaskStore) {
        let runtime = ErrandIntentRuntime(store: store, presenter: AppIntentPresenter(self))
        ErrandIntentRuntime.shared = runtime
    }
}
