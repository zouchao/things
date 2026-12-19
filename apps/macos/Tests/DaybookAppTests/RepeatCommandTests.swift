// C1：重复命令的应用层接线。⇧⌘R 打开 RepeatPicker；暂停、恢复、停止作用于选中项（一次撤销）；
// 停止前确认（§5.7：说明将转普通项）；创建下一份、跳过、改规则只作用于一项。

import AppKit
import DaybookCommands
import DaybookCoreStore
import DaybookList
import DaybookStore
import XCTest
@testable import DaybookApp

@MainActor
private final class FakeWindow: AppWindowActions {
    var currentView: ViewID = .anytime
    var repeatPicks: [TaskID] = []
    var stopAnswer = true
    var stopAsked = 0
    var errors: [Error] = []
    var shown: [ViewID] = []
    func show(_ view: ViewID) { shown.append(view); currentView = view }
    func moveSidebarSelection(by delta: Int) {}
    func openQuickFind(typing: String?) {}
    func showShortcutHelp() {}
    func showSettings() {}
    func toggleToolbar() {}
    func showMove(_ ids: [TaskID]) {}
    func pickWhen(for ids: [TaskID]) {}
    func pickDeadline(for ids: [TaskID]) {}
    func confirmDelete(items: Int, headings: Int) -> Bool { true }
    func chooseRestoreTarget(for ids: [TaskID]) -> RestoreTarget? { nil }
    func warnDateConflict(_ conflict: DateConflict, title: String) {}
    func report(_ error: Error) { errors.append(error) }
    func askTitle(prompt: String) -> String? { nil }
    func pickRepeat(for id: TaskID) { repeatPicks.append(id) }
    func confirmStopRepeat() -> Bool { stopAsked += 1; return stopAnswer }
}

@MainActor
final class RepeatCommandTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    private func setup() throws -> (CoreTaskStore, TaskListController, AppCommandHandler, FakeWindow) {
        let store = try CoreTaskStore.inMemory(today: d)
        let list = TaskListController(store: store, view: .anytime)
        _ = list.view
        let window = FakeWindow()
        let handler = AppCommandHandler(store: store, window: window, list: { list })
        return (store, list, handler, window)
    }

    private func template(_ store: CoreTaskStore, _ title: String) throws -> TaskID {
        let t = try store.create(title: title, notes: "", in: .anytime, after: nil)
        try store.setRepeat(t, RepeatSetting(mode: .schedule, rule: "FREQ=WEEKLY;BYDAY=MO"))
        return t
    }

    func testRepeatCommandsAreHandledAndDeliveredEarly() {
        let handler = AppCommandHandler(store: try! CoreTaskStore.inMemory(today: d), window: nil, list: { nil })
        for id in ["repeat.set", "repeat.edit", "repeat.pause", "repeat.resume", "repeat.stop",
                   "repeat.create_next", "repeat.skip", "repeat.complete_occurrence"] {
            XCTAssertTrue(handler.handles(id), id)
            XCTAssertEqual(CommandCatalog.shared[id]?.isEnabled, true, "\(id) is delivered early")
        }
    }

    func testShiftCommandROpensThePickerForTheSelection() throws {
        let (store, list, handler, window) = try setup()
        list.show(.anytime)
        let a = try store.create(title: "A", notes: "", in: .anytime, after: nil)
        list.selectIDs([a])
        handler.perform("repeat.set")
        XCTAssertEqual(window.repeatPicks, [a])
        // 已有重复的项打开同一个编辑器（改规则）。
        handler.perform("repeat.edit")
        XCTAssertEqual(window.repeatPicks, [a, a])
    }

    func testPauseResumeAndStopActOnTheSelectionAsOneUndoStep() throws {
        let (store, list, handler, window) = try setup()
        let a = try template(store, "A")
        let b = try template(store, "B")
        window.currentView = .project("none")
        list.show(.upcoming)
        let copy = try store.createNextOccurrence(b)
        list.selectIDs([copy])
        let before = store.revision
        handler.perform("repeat.pause")
        XCTAssertEqual(try store.repeatRule(b).state, .paused)
        XCTAssertEqual(store.revision, before + 1)
        handler.perform("repeat.resume")
        XCTAssertEqual(try store.repeatRule(b).state, .active)

        // 选中模板：从「重复任务」列表或项目里（这里直接选模板 ID）。
        list.selectIDs([copy])
        window.stopAnswer = false
        handler.perform("repeat.stop")
        XCTAssertEqual(window.stopAsked, 1)
        XCTAssertEqual(try store.repeatRule(b).state, .active, "cancelled stop writes nothing")
        window.stopAnswer = true
        handler.perform("repeat.stop")
        // 停止后模板转为普通项，不再有生效的规则。
        XCTAssertThrowsError(try store.repeatRule(b))
        XCTAssertNil(try store.task(b).repeatBadge)
        XCTAssertEqual(try store.task(copy).repeatBadge?.isCopy, true, "copy kept")
        XCTAssertEqual(try store.repeatRule(a).state, .active)
        XCTAssertTrue(window.errors.isEmpty, "\(window.errors)")
    }

    func testCreateNextSkipAndCompleteOccurrenceFromAForecastRow() throws {
        let (store, list, handler, window) = try setup()
        let t = try template(store, "例会")
        list.show(.upcoming)
        let forecasts = try store.query(.upcoming).rows.filter { $0.repeatBadge?.isForecast == true }
        XCTAssertGreaterThan(forecasts.count, 2)
        list.selectIDs([forecasts[0].id])
        handler.perform("repeat.skip")
        XCTAssertFalse(try store.query(.upcoming).rows.contains { $0.id == forecasts[0].id })
        list.selectIDs([forecasts[1].id])
        handler.perform("repeat.complete_occurrence")
        XCTAssertEqual(try store.repeatCopies(of: t).map(\.status), [.completed])
        list.selectIDs([forecasts[2].id])
        handler.perform("repeat.create_next")
        XCTAssertEqual(try store.repeatCopies(of: t).count, 2)
        XCTAssertTrue(window.errors.isEmpty, "\(window.errors)")
    }

    func testCheckingAForecastRowWithCommandKCompletesItEarly() throws {
        let (store, list, handler, window) = try setup()
        let t = try template(store, "例会")
        list.show(.upcoming)
        let forecast = try XCTUnwrap(try store.query(.upcoming).rows.first { $0.repeatBadge?.isForecast == true })
        list.selectIDs([forecast.id])
        handler.perform("todo.complete")
        XCTAssertEqual(try store.repeatCopies(of: t).map(\.status), [.completed])
        XCTAssertEqual(list.lastAnnouncement, L10n.format("repeat.completed_early", L10n.format("date.month_day", 12, 21)))
        XCTAssertTrue(window.errors.isEmpty, "\(window.errors)")
    }
}
