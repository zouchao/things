// N42：小组件读的那份库。扩展进程是沙盒化的，读不到 ~/Library/Application Support/Errand
// （实测：permission denied），所以应用把库完整地复制一份到共享容器，扩展只读那份副本。
// 这里测共享目录怎么定、副本怎么读、读不到时画什么，以及过了零点的时间线。

import ErrandCommands
import ErrandApp
import ErrandCoreStore
import ErrandList
import ErrandStore
import XCTest
@testable import ErrandWidgets

@MainActor
final class WidgetLibraryTests: XCTestCase {
    private let today = LocalDay(year: 2026, month: 12, day: 18)
    private var dir: URL!
    private var saved: Localizer!

    override func setUpWithError() throws {
        saved = L10n.current
        L10n.current = Localizer(languages: ["zh-Hans"])
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("errand-widget-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        L10n.current = saved
        try? FileManager.default.removeItem(at: dir)
    }

    private var shared: WidgetLibrary { WidgetLibrary(directory: dir.appendingPathComponent("Widgets")) }

    private func writer() throws -> CoreTaskStore {
        let library = dir.appendingPathComponent("library")
        try FileManager.default.createDirectory(at: library, withIntermediateDirectories: true)
        return try CoreTaskStore.open(at: library.appendingPathComponent("errand.sqlite"), today: today)
    }

    func testPublishedCopyIsWhatTheWidgetReads() throws {
        let store = try writer()
        let id = try store.create(title: "买牛奶", notes: "", in: .anytime, after: nil)
        try store.setWhen([id], .on(today, evening: false))
        try shared.publish(from: store)

        let content = shared.content(WidgetSelection(view: .today), size: .large, today: today)
        XCTAssertEqual(content.state, .ready)
        XCTAssertEqual(content.rows.map(\.title), ["买牛奶"])

        // 应用又写了一条：没有重新发布之前，小组件看的还是发布时的那一份。
        let second = try store.create(title: "寄信", notes: "", in: .anytime, after: id)
        try store.setWhen([second], .on(today, evening: false))
        XCTAssertEqual(shared.content(WidgetSelection(view: .today), size: .large, today: today).rows.count, 1)
        try shared.publish(from: store)
        XCTAssertEqual(shared.content(WidgetSelection(view: .today), size: .large, today: today).rows.count, 2)
    }

    func testTheWidgetNeverWritesToTheCopyOrTheRealLibrary() throws {
        let store = try writer()
        _ = try store.create(title: "买牛奶", notes: "", in: .anytime, after: nil)
        try shared.publish(from: store)
        let before = try Data(contentsOf: shared.libraryURL)
        _ = shared.content(WidgetSelection(view: .today), size: .large, today: today)
        XCTAssertEqual(try Data(contentsOf: shared.libraryURL), before)
    }

    func testNoCopyYetIsUnavailableNotEmpty() {
        let content = shared.content(WidgetSelection(view: .today), size: .large, today: today)
        XCTAssertEqual(content.state, .unavailable)
        XCTAssertEqual(content.title, "今天")
        XCTAssertTrue(content.rows.isEmpty)
    }

    func testAnUnreadableCopyIsUnavailable() throws {
        try FileManager.default.createDirectory(at: shared.directory, withIntermediateDirectories: true)
        try Data("not a database".utf8).write(to: shared.libraryURL)
        XCTAssertEqual(shared.content(WidgetSelection(view: .today), size: .large, today: today).state, .unavailable)
    }

    func testChoicesOfferTheBuiltInListsProjectsAreasAndTags() throws {
        let store = try writer()
        let area = try store.createArea("家里")
        let project = try store.createProject("装修", area: area)
        let id = try store.create(title: "买油漆", notes: "", in: .project(project), after: nil)
        _ = try store.createTag("采购", on: [id])
        try shared.publish(from: store)

        let choices = shared.choices()
        XCTAssertEqual(choices.lists.prefix(3).map(\.key), ["inbox", "today", "upcoming"])
        XCTAssertTrue(choices.lists.contains { $0.key == "deadlines" })
        XCTAssertTrue(choices.lists.contains { $0.key == "project:\(project)" })
        XCTAssertTrue(choices.lists.contains { $0.key == "area:\(area)" })
        XCTAssertTrue(choices.lists.contains { $0.title == "采购" && $0.key.hasPrefix("tag:") })
        XCTAssertEqual(choices.tags.map(\.title), ["采购"])
        XCTAssertTrue(choices.lists.first { $0.key == "project:\(project)" }?.title == "装修")
    }

    func testChoicesWithoutACopyStillOfferTheBuiltInLists() {
        let choices = shared.choices()
        XCTAssertEqual(choices.lists.map(\.key).prefix(3), ["inbox", "today", "upcoming"])
        XCTAssertTrue(choices.tags.isEmpty)
    }

    // MARK: 共享目录

    func testSharedDirectoryIsUnderTheAppsOwnDataDirectory() {
        let library = WidgetLibrary.shared(environment: [:])
        XCTAssertTrue(library.directory.path.hasSuffix("/Library/Application Support/Errand/Widgets"), library.directory.path)
        XCTAssertFalse(library.directory.path.contains("/Containers/"), "沙盒里也要指向真的 home，不是容器")
        XCTAssertEqual(WidgetLibrary.shared(homePath: "/Library/Application Support/Other/Widgets/", environment: [:])
            .directory.path.hasSuffix("/Library/Application Support/Other/Widgets"), true)
    }

    func testTheAppPutsTheCopyInsideTheDataDirectoryItActuallyUses() {
        let trial = URL(fileURLWithPath: "/tmp/errand-trial-data")
        XCTAssertEqual(WidgetLibrary.forApp(dataDirectory: trial, environment: [:]).directory.path,
                       "/tmp/errand-trial-data/Widgets")
        XCTAssertEqual(WidgetLibrary.forApp(dataDirectory: trial,
                                            environment: ["ERRAND_WIDGET_DIR": "/tmp/elsewhere"]).directory.path,
                       "/tmp/elsewhere")
        // 默认数据目录时，两边算出来的是同一个地方。
        let real = AppPaths.standard(environment: [:]).directory
        XCTAssertEqual(WidgetLibrary.forApp(dataDirectory: real, environment: [:]).directory.path,
                       WidgetLibrary.shared(environment: [:]).directory.path)
    }

    func testTrialRunsCanPointTheSharedDirectorySomewhereElse() {
        let library = WidgetLibrary.shared(environment: ["ERRAND_WIDGET_DIR": "/tmp/errand-trial-widgets"])
        XCTAssertEqual(library.directory.path, "/tmp/errand-trial-widgets")
    }

    // MARK: 过了零点

    func testTimelineHasAnEntryAtTheNextMidnight() throws {
        let store = try CoreTaskStore.inMemory(today: today)
        let id = try store.create(title: "今天的事", notes: "", in: .anytime, after: nil)
        try store.setWhen([id], .on(today, evening: false))
        let later = try store.create(title: "明天的事", notes: "", in: .anytime, after: id)
        try store.setWhen([later], .on(today.adding(days: 1), evening: false))

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 21))!
        let entries = WidgetTimelinePlan.entries(now: now, calendar: calendar) { day in
            try? store.advance(to: day)
            return (try? WidgetContentBuilder.build(WidgetSelection(view: .today), size: .large, store: store))
                ?? WidgetContent.unavailable(WidgetSelection(view: .today), size: .large)
        }

        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[0].content.rows.map(\.title), ["今天的事"])
        XCTAssertEqual(entries[1].date, calendar.startOfDay(for: calendar.date(byAdding: .day, value: 1, to: now)!))
        // 过了零点：明天的事进了今天；昨天没做完的照样在（Things 的今天也留着过期的）。
        XCTAssertEqual(entries[1].content.rows.map(\.title), ["今天的事", "明天的事"])
    }

    func testTimelineStillCrossesMidnightWhenTheLibraryCannotBeRead() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 18, hour: 23, minute: 59))!
        let entries = WidgetTimelinePlan.entries(now: now, calendar: calendar) { _ in
            WidgetContent.unavailable(WidgetSelection(view: .today), size: .small)
        }
        XCTAssertEqual(entries.count, 2)
        XCTAssertEqual(entries[1].date.timeIntervalSince(now), 60)
        XCTAssertEqual(entries[1].content.state, .unavailable)
    }
}