// 设置 → 高级 → 备份与恢复：列出快照（时间、版本），恢复前确认，取消不动数据。

import DaybookCommands
import DaybookCoreStore
import DaybookStore
import XCTest
@testable import DaybookApp

@MainActor
final class BackupListTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)
    private var dir: URL!

    override func setUp() async throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("daybook-app-\(UUID())")
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: dir)
    }

    func testListsSnapshotsAndRestoresOnlyAfterConfirmation() throws {
        let paths = AppPaths(directory: dir)
        try paths.prepare()
        let store = try CoreTaskStore.open(at: paths.library, today: d)
        let kept = try store.create(title: "留着", notes: "", in: .inbox, after: nil)
        try store.notify(.launch)
        let later = try store.create(title: "之后", notes: "", in: .inbox, after: nil)
        let localizer = Localizer(languages: ["zh-Hans"])
        let model = BackupListModel(store: store, localizer: { localizer[$0] })
        model.reload()
        let entry = try XCTUnwrap(model.entries.first)
        XCTAssertEqual(entry.snapshot.kind, .daily)
        XCTAssertTrue(entry.title.contains("每日"), entry.title)
        XCTAssertTrue(entry.title.contains("数据版本"), entry.title)

        var asked: [String] = []
        try model.restore(entry) { asked.append($0); return false }
        XCTAssertEqual(asked.count, 1)
        XCTAssertTrue(asked[0].contains("替换"), "the confirmation says current data will be replaced")
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [kept, later], "cancel leaves the data alone")

        try model.restore(entry) { _ in true }
        XCTAssertEqual(try store.query(.inbox).rows.map(\.id), [kept])
        XCTAssertTrue(model.entries.contains { $0.snapshot.kind == .preRestore }, "list refreshes with the pre-restore copy")
    }

    func testDataLivesInApplicationSupportUnlessOverridden() {
        let standard = AppPaths.standard(environment: [:])
        XCTAssertTrue(standard.library.path.hasSuffix("Library/Application Support/Daybook/daybook.sqlite"), standard.library.path)
        XCTAssertEqual(AppPaths.standard(environment: ["DAYBOOK_DATA_DIR": "/tmp/x"]).library.path, "/tmp/x/daybook.sqlite")
        XCTAssertEqual(standard.backups.lastPathComponent, "daybook.sqlite.backups")
    }
}
