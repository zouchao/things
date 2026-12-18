// 快速添加面板的状态机：显示请求、聚焦计时、回车创建、Esc 取消、创建失败保留输入。

import XCTest
@testable import DaybookPlatform

final class QuickAddStateTests: XCTestCase {
    func testShowRequestFromHiddenOpensAndMeasuresUntilFocus() {
        var state = QuickAddState()
        XCTAssertEqual(state.requestShow(at: 10.000), .show)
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

        XCTAssertEqual(state.submit("  买猫粮 \n"), .create(title: "买猫粮"))
        XCTAssertEqual(state.phase, .creating)

        XCTAssertEqual(state.didCreate(), .hide)
        XCTAssertEqual(state.phase, .hidden)
    }

    func testReturnWithBlankTitleHidesWithoutCreating() {
        var state = editingState()
        XCTAssertEqual(state.submit("   "), .hide)
        XCTAssertEqual(state.phase, .hidden)
    }

    func testFailedCreateKeepsPanelOpenWithError() {
        var state = editingState()
        _ = state.submit("买猫粮")

        XCTAssertEqual(state.didFailToCreate(message: "storage_full"), .showError("storage_full"))
        XCTAssertEqual(state.phase, .editing, "input must stay so the user can retry (design.md §2.1)")
    }

    func testEscapeHidesWithoutCreating() {
        var state = editingState()
        XCTAssertEqual(state.cancel(), .hide)
        XCTAssertEqual(state.phase, .hidden)
    }

    func testRepeatedReturnWhileCreatingIsIgnored() {
        var state = editingState()
        _ = state.submit("一")
        XCTAssertEqual(state.submit("一"), .none, "a second Return must not create a duplicate")
    }

    func testEventsWhileHiddenAreIgnored() {
        var state = QuickAddState()
        XCTAssertEqual(state.submit("x"), .none)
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
