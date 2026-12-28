// N41 测试的公共部分：临时库 + 记录用的窗口替身。动作的 perform() 直接跑在这个库上。

import AppIntents
import ErrandCommands
import ErrandCoreStore
import ErrandIntents
import ErrandList
import ErrandStore
import Foundation
import XCTest

@MainActor
final class RecordingPresenter: IntentPresenting {
    var lists: [(ViewID, [String])] = []
    var revealed: [TaskID] = []
    /// N44：Show Items 传多项时开的特殊列表（按给定顺序）。
    var specialLists: [[TaskID]] = []
    var quickEntries: [IntentQuickEntry] = []
    var selection: [TaskID] = []

    func presentList(_ view: ViewID, tags: [String]) { lists.append((view, tags)) }
    func presentItem(_ id: TaskID) { revealed.append(id) }
    func presentItems(_ ids: [TaskID]) { specialLists.append(ids) }
    var selectedItems: [TaskID] { selection }
    func presentQuickEntry(_ draft: IntentQuickEntry) { quickEntries.append(draft) }
}

@MainActor
class IntentTestCase: XCTestCase {
    let day = LocalDay(year: 2026, month: 12, day: 28)
    var directory: URL!
    var store: CoreTaskStore!
    var presenter: RecordingPresenter!
    var runtime: ErrandIntentRuntime!

    override func setUp() {
        super.setUp()
        IntentActivity.reset()
        L10n.current = Localizer(languages: ["zh-Hans"])
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("errand-intents-\(UUID().uuidString)")
        try! FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        store = try! CoreTaskStore.open(at: directory.appendingPathComponent("errand.sqlite"), today: day)
        presenter = RecordingPresenter()
        runtime = ErrandIntentRuntime(store: store, presenter: presenter)
        ErrandIntentRuntime.shared = runtime
    }

    override func tearDown() {
        ErrandIntentRuntime.shared = nil
        IntentActivity.reset()
        store?.close()
        store = nil
        try? FileManager.default.removeItem(at: directory)
        super.tearDown()
    }

    /// 建一个任务，返回 ID。
    @discardableResult
    func todo(_ title: String, notes: String = "", list: String? = nil, when: When? = nil,
              deadline: LocalDay? = nil, tags: [String] = [], newTags: [String] = []) throws -> TaskID {
        try store.quickEntry(title: title, notes: notes, list: list, when: when, deadline: deadline,
                             tags: tags, newTags: newTags)
    }

    func rows(_ view: ViewID) throws -> [TaskRow] {
        try store.query(view).sections.flatMap(\.rows)
    }

    /// 动作返回值（`perform().value` 是可选的）。
    func value<R: ReturnsValue>(_ result: R) throws -> R.Value { try XCTUnwrap(result.value) }

    func date(_ day: LocalDay) -> Date { date(day, hour: 0, minute: 0) }

    /// 本地时刻（N43 的时间戳区间和提醒区间都按本地时间给）。
    func date(_ day: LocalDay, hour: Int, minute: Int = 0) -> Date {
        var c = DateComponents()
        c.year = day.year; c.month = day.month; c.day = day.day
        c.hour = hour; c.minute = minute
        return Calendar.current.date(from: c)!
    }
}
