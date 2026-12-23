// 快速添加面板的状态机：显示请求、聚焦计时、回车创建、⌘回车保存并继续、Esc 隐藏但保留草稿（UX04）、
// 明确丢弃才清空、创建失败保留输入、撤回识别。

import ErrandStore
import XCTest
@testable import ErrandPlatform

final class QuickAddStateTests: XCTestCase {
    func testShowRequestFromHiddenOpensAndMeasuresUntilFocus() {
        var state = QuickAddState()
        XCTAssertEqual(state.requestShow(at: 10.000), .show(draft: QuickAddDraft()))
        XCTAssertEqual(state.phase, .opening(requestedAt: 10.000))

        let latency = state.didFocusInput(at: 10.025)

        XCTAssertEqual(try XCTUnwrap(latency), 0.025, accuracy: 1e-9)
        XCTAssertEqual(state.phase, .editing)
    }

    func testShowRequestWhileEditingOnlyRefocusesAndDoesNotMeasure() {
        var state = QuickAddState()
        _ = state.requestShow(at: 1)
        _ = state.didFocusInput(at: 1.01)

        XCTAssertEqual(state.requestShow(at: 5), .refocus)
        XCTAssertNil(state.didFocusInput(at: 5.5), "refocus is not a fresh show; must not report a latency")
        XCTAssertEqual(state.phase, .editing)
    }

    func testReturnWithTitleAsksToCreateTrimmedTitleThenHidesOnSuccess() {
        var state = editingState()
        state.edit(title: "  买猫粮 \n")

        XCTAssertEqual(state.submit(), .create(QuickAddDraft(title: "买猫粮")))
        XCTAssertEqual(state.phase, .creating(keepOpen: false))

        XCTAssertEqual(state.didCreate(), .hide)
        XCTAssertEqual(state.phase, .hidden)
        XCTAssertEqual(state.draft, QuickAddDraft(), "a saved draft is gone")
    }

    func testCommandReturnSavesAndStaysOpenWithAnEmptyField() {
        var state = editingState()
        state.edit(title: "一")
        XCTAssertEqual(state.submit(keepOpen: true), .create(QuickAddDraft(title: "一")))
        XCTAssertEqual(state.didCreate(), .clearForNext)
        XCTAssertEqual(state.phase, .editing)
        XCTAssertEqual(state.draft, QuickAddDraft())
    }

    func testReturnWithBlankTitleHidesWithoutCreating() {
        var state = editingState()
        state.edit(title: "   ")
        XCTAssertEqual(state.submit(), .hide)
        XCTAssertEqual(state.phase, .hidden)
    }

    func testFailedCreateKeepsPanelOpenWithError() {
        var state = editingState()
        state.edit(title: "买猫粮")
        _ = state.submit()

        XCTAssertEqual(state.didFailToCreate(message: "storage_full"), .showError("storage_full"))
        XCTAssertEqual(state.phase, .editing, "input must stay so the user can retry (design.md §2.1)")
        XCTAssertEqual(state.draft.title, "买猫粮")
    }

    /// UX04：Esc 隐藏但保留本次会话的草稿，不创建；再次唤起时草稿还在。
    func testEscapeHidesAndKeepsTheDraftForTheNextShow() {
        var state = editingState()
        state.edit(title: "周五 交周报", notes: "带上数据")
        state.revert("周五")

        XCTAssertEqual(state.cancel(), .hide)
        XCTAssertEqual(state.phase, .hidden)
        XCTAssertTrue(state.hasDraft)

        let draft = QuickAddDraft(title: "周五 交周报", notes: "带上数据", ignored: ["周五"])
        XCTAssertEqual(state.requestShow(at: 3), .show(draft: draft))
    }

    /// UX04：明确丢弃后再打开为空。
    func testDiscardClearsTheDraftAndHides() {
        var state = editingState()
        state.edit(title: "不要了")
        XCTAssertEqual(state.discard(), .hide)
        XCTAssertFalse(state.hasDraft)
        XCTAssertEqual(state.requestShow(at: 4), .show(draft: QuickAddDraft()))

        // 隐藏状态下也能丢弃（菜单「丢弃草稿」）。
        state = editingState()
        state.edit(title: "x")
        _ = state.cancel()
        XCTAssertEqual(state.discard(), .none)
        XCTAssertFalse(state.hasDraft)
    }

    func testEditingTheTitleDropsRevertsThatNoLongerApply() {
        var state = editingState()
        state.edit(title: "tom call")
        state.revert("tom")
        state.edit(title: "tom call mom")
        XCTAssertEqual(state.draft.ignored, ["tom"])
        state.edit(title: "call mom")
        XCTAssertEqual(state.draft.ignored, [], "the reverted text is gone from the title")
    }

    func testRepeatedReturnWhileCreatingIsIgnored() {
        var state = editingState()
        state.edit(title: "一")
        _ = state.submit()
        XCTAssertEqual(state.submit(), .none, "a second Return must not create a duplicate")
    }

    func testEventsWhileHiddenAreIgnored() {
        var state = QuickAddState()
        XCTAssertEqual(state.submit(), .none)
        XCTAssertEqual(state.cancel(), .none)
        XCTAssertNil(state.didFocusInput(at: 1))
    }

    private func editingState() -> QuickAddState {
        var state = QuickAddState()
        _ = state.requestShow(at: 0)
        _ = state.didFocusInput(at: 0.01)
        return state
    }
}

/// 用户报告「有时候失灵」：面板没成为 key 窗口（非激活面板、别的应用在前台）时，状态停在 opening，
/// 回车、⌘回车什么都不做。opening 只是用来量「到可输入」的耗时，不该挡住已经打了字的回车。
@MainActor
final class QuickAddStateOpeningTests: XCTestCase {
    func testReturnWhileStillOpeningSavesTheTypedText() {
        var s = QuickAddState()
        _ = s.requestShow(at: 0)
        s.edit(title: "买牛奶")
        XCTAssertEqual(s.submit(), .create(QuickAddDraft(title: "买牛奶")), "typing proves the field has focus")
        XCTAssertEqual(s.didCreate(), .hide)
    }

    func testCommandReturnWhileStillOpeningKeepsThePanelForTheNext() {
        var s = QuickAddState()
        _ = s.requestShow(at: 0)
        s.edit(title: "买牛奶")
        XCTAssertEqual(s.submit(keepOpen: true), .create(QuickAddDraft(title: "买牛奶")))
        XCTAssertEqual(s.didCreate(), .clearForNext)
        XCTAssertEqual(s.phase, .editing)
    }

    func testReturnOnAnEmptyPanelThatIsStillOpeningJustHides() {
        var s = QuickAddState()
        _ = s.requestShow(at: 0)
        XCTAssertEqual(s.submit(), .hide)
        XCTAssertEqual(s.phase, .hidden)
    }
}

/// N19：Things 的 Quick Entry 里也能设 When、标签、清单和截止日。这些值和标题、备注一样是草稿：
/// Esc 保留、丢弃清空、保存成功清空；只设了字段、没有标题时不建（核心要标题或备注）。
@MainActor
final class QuickAddStateFieldsTests: XCTestCase {
    private let friday = LocalDay(year: 2026, month: 12, day: 25)

    private func editing() -> QuickAddState {
        var s = QuickAddState()
        _ = s.requestShow(at: 0)
        _ = s.didFocusInput(at: 0)
        return s
    }

    func testFieldsAreDraftAndSurviveEscape() {
        var s = editing()
        s.setWhen(.on(friday, evening: false), reminder: "20:00")
        s.setDeadline(LocalDay(year: 2026, month: 12, day: 31))
        s.setTags([QuickAddTag(id: "t1", title: "跑腿"), QuickAddTag(id: nil, title: "节日")])
        s.setChecklist(["选卡片", "包装"])
        XCTAssertTrue(s.hasDraft, "fields alone are a draft")
        XCTAssertTrue(s.canDiscard)
        XCTAssertEqual(s.cancel(), .hide)
        guard case .show(let draft) = s.requestShow(at: 1) else { return XCTFail("shows again") }
        XCTAssertEqual(draft.when, .on(friday, evening: false))
        XCTAssertEqual(draft.reminder, "20:00")
        XCTAssertEqual(draft.deadline, LocalDay(year: 2026, month: 12, day: 31))
        XCTAssertEqual(draft.tags.map(\.title), ["跑腿", "节日"])
        XCTAssertEqual(draft.checklist, ["选卡片", "包装"])
    }

    func testSubmitHandsEveryFieldToCreateAndClearsAfterwards() {
        var s = editing()
        s.edit(title: " 买礼物 ", notes: "给小李")
        s.setWhen(.someday, reminder: nil)
        s.setChecklist(["选卡片", " "])
        guard case .create(let draft) = s.submit() else { return XCTFail("creates") }
        XCTAssertEqual(draft.title, "买礼物")
        XCTAssertEqual(draft.when, .someday)
        XCTAssertEqual(draft.checklist, ["选卡片"], "blank checklist rows are dropped")
        XCTAssertEqual(s.didCreate(), .hide)
        XCTAssertFalse(s.hasDraft)
    }

    func testFieldsWithoutATitleDoNotCreate() {
        var s = editing()
        s.setDeadline(friday)
        XCTAssertEqual(s.submit(), .needsTitle, "the core needs a title or notes")
        XCTAssertEqual(s.phase, .editing)
        XCTAssertTrue(s.hasDraft)
    }

    func testDiscardClearsTheFields() {
        var s = editing()
        s.setTags([QuickAddTag(id: nil, title: "新")])
        XCTAssertEqual(s.discard(), .hide)
        XCTAssertEqual(s.draft, QuickAddDraft())
    }
}
