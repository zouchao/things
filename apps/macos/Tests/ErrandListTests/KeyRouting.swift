// 列表测试里按键的唯一路径：NSEvent → B4 的 CommandRouter（KeyDispatcher 按焦点上下文分派）
// → AppCommandHandler → TaskListController.perform。和应用里一样，没有列表自己的 keyDown 兜底。

import AppKit
import DaybookApp
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore

@MainActor
final class KeyRouting: AppWindowActions {
    let controller: TaskListController
    let handler: AppCommandHandler
    var router: CommandRouter!
    var moveRequests: [[TaskID]] = []
    var errors: [Error] = []

    init(controller: TaskListController, store: CoreTaskStore) {
        self.controller = controller
        handler = AppCommandHandler(store: store, window: nil, list: { [weak controller] in controller })
        handler.window = self
        let dispatcher = KeyDispatcher(catalog: .shared, keymap: .standard)
        router = CommandRouter(
            dispatcher: dispatcher,
            context: { [unowned self] in
                FocusContext(view: Self.kind(self.currentView), selectionCount: self.controller.selection.count,
                             listFocused: true)
            },
            perform: { [unowned self] id in self.handler.perform(id) },
            typeTravel: { _ in })
    }

    /// 和 AppKit 一样：路由器认领了就到此为止；没认领的交给列表（第一响应者）。
    /// 不上屏的表格没有窗口，Esc 不会被翻译成 cancelOperation，这里照窗口的做法补上。
    @discardableResult
    func press(_ event: NSEvent) -> Bool {
        if router.route(event) { return true }
        if event.keyCode == 53 {
            _ = controller.tableForFocus.tryToPerform(#selector(NSResponder.cancelOperation(_:)), with: nil)
        } else {
            controller.tableForFocus.keyDown(with: event)
        }
        return false
    }

    static func kind(_ view: ViewID) -> ListKind {
        switch view {
        case .project, .heading: .project
        case .area: .area
        default: ListKind(rawValue: view.description) ?? .inbox
        }
    }

    var currentView: ViewID { controller.currentView ?? .inbox }
    func show(_ view: ViewID) { controller.show(view) }
    func moveSidebarSelection(by delta: Int) {}
    func openQuickFind(typing: String?) {}
    func showShortcutHelp() {}
    func showSettings() {}
    var tagEditorRequests: [[TaskID]] = []
    func editTags(for ids: [TaskID]) { tagEditorRequests.append(ids) }
    func toggleToolbar() {}
    func showMove(_ ids: [TaskID]) { moveRequests.append(ids); controller.onRequestMove?(ids) }
    func pickWhen(for ids: [TaskID]) {}
    func pickDeadline(for ids: [TaskID]) {}
    func confirmDelete(items: Int, headings: Int) -> Bool { true }
    func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget? { nil }
    func warnDateConflict(_ conflict: DateConflict, title: String) {}
    func report(_ error: Error) { errors.append(error); controller.onError?(error) }
    func askTitle(prompt: String) -> String? { nil }
}
