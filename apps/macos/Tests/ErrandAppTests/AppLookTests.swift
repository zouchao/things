// 断言位置、大小、字体的测试，在 Errand.app 得到的系统外观里再跑一遍（N38；原因见 AppLookHost）。
// 平常的宿主也照样跑它们，所以两边不一样时，看得出是哪一边。写了新的布局测试类，就把名字加到下面。

import XCTest

@MainActor
final class AppLookTests: XCTestCase {
    func testTheMainWindow() throws {
        try run("ErrandAppTests", [
            "ThingsLayoutTests", "SidebarBandsTests", "SidebarTopSpacingTests", "SlimModeTests", "WindowFrameTests",
            "WindowRestoreTests", "MultiWindowTests", "TagFilterBarTests", "ListNotesTests", "ProjectHeaderTests",
            "ProjectHeaderEditingTests", "ProjectNotesTests", "SpecialListsWindowTests", "AreasThingsTests",
            "SidebarReorderWindowTests", "CalendarLookTests",
        ])
    }

    func testCardsAndPopovers() throws {
        try run("ErrandAppTests", [
            "CardLayoutTests", "CardDateFieldTests", "DatesThingsTests", "HoverDateMarginTests", "ListLeadingAlignmentTests",
            "NewTaskUserPathTests", "PopoverAnchorTests", "ArrowlessPanelTests", "OutsideClickTests", "JumpStartPickerTests",
            "DateSuggestionPickerTests", "ReminderWiringTests", "ContinueSearchTests", "MoveMenuTests", "TagPanelTests",
        ])
    }

    func testTheList() throws {
        try run("ErrandListTests", [
            "ThingsRowTests", "TaskListModelTests", "TaskListModelSectionTests", "GroupedListTests", "AreaUpcomingTests",
            "DeadlinesListTests", "AllProjectsTests", "RepeatRowTests", "RepeatLookTests", "HoverDateIconTests",
            "DateChipRowTests", "NewTaskEditingTests", "ThingsSymbolWiringTests", "JiraLookTests", "TeamsLookTests",
        ])
    }

    func testTheOpenCard() throws {
        try run("ErrandListTests", [
            "CardContentsTests", "CardTagFieldTests", "CardTagsTests", "NotesHeightTests", "NotesMarkdownEditorTests",
            "CodeBlockTests", "ChecklistDesignTests", "ChecklistDragTests", "ChecklistInteractionTests",
        ])
    }

    func testTheSidebar() throws {
        try run("ErrandSidebarTests", ["NewListMenuTests", "SidebarControllerTests"])
    }

    func testQuickEntry() throws {
        try run("ErrandPlatformTests", ["QuickEntryLayoutTests", "QuickAddPanelControllerTests", "QuickAddFieldEditorTests"])
    }

    /// 跑 `bundle` 里的这些测试类：全部通过，而且每一类都真的跑了（名字写错时 xctest 一声不响地跑 0 个）。
    private func run(_ bundle: String, _ classes: [String], file: StaticString = #filePath, line: UInt = #line) throws {
        try XCTSkipIf(AppLookHost.isCurrent, "already in that host")
        let products = Bundle(for: Self.self).bundleURL.deletingLastPathComponent()
        let tests = try XCTUnwrap(Bundle(url: products.appendingPathComponent("\(bundle).xctest")), bundle, file: file, line: line)
        let result = try AppLookHost.run(classes.map { "\(bundle).\($0)" }.joined(separator: ","), in: tests)
        let failures = result.output.split(separator: "\n").filter { $0.contains("error:") }.joined(separator: "\n")
        XCTAssertEqual(result.status, 0, failures.isEmpty ? result.output : failures, file: file, line: line)
        for name in classes {
            XCTAssertTrue(result.output.contains("Test Suite '\(name)' passed"), "\(name) did not run", file: file, line: line)
        }
    }
}
