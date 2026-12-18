// 在真实的面板控制器上验证回车 / Esc，创建走真实的 Rust 核心（内存库）。
// 面板不放上屏幕，避免测试抢走用户的键盘焦点；按键按 AppKit 的路径调用
// control(_:textView:doCommandBy:)，与输入框里按下回车 / Esc 时一致。

import AppKit
import DaybookCore
import XCTest
@testable import DaybookPlatform

@MainActor
final class QuickAddPanelControllerTests: XCTestCase {
    private func press(_ selector: Selector, in controller: QuickAddPanelController) -> Bool {
        controller.control(controller.field, textView: NSTextView(), doCommandBy: selector)
    }

    func testReturnCreatesTodoInCoreAndHides() throws {
        let core = try DaybookCore.openInMemory(day: "2026-12-19", time: "09:00")
        let controller = QuickAddPanelController(create: { _ = try core.createTodo(title: $0) })
        controller.beginEditingOffscreenForTesting()
        controller.field.stringValue = " 买猫粮 "

        XCTAssertTrue(press(#selector(NSResponder.insertNewline(_:)), in: controller))

        XCTAssertEqual(try core.query(view: "inbox").map(\.title), ["买猫粮"])
        XCTAssertEqual(controller.phaseForTesting, .hidden)
        XCTAssertFalse(controller.isVisible)
    }

    func testEscapeHidesWithoutCreating() throws {
        let core = try DaybookCore.openInMemory(day: "2026-12-19", time: "09:00")
        let controller = QuickAddPanelController(create: { _ = try core.createTodo(title: $0) })
        controller.beginEditingOffscreenForTesting()
        controller.field.stringValue = "不要保存"

        XCTAssertTrue(press(#selector(NSResponder.cancelOperation(_:)), in: controller))

        XCTAssertEqual(try core.query(view: "inbox"), [])
        XCTAssertEqual(controller.phaseForTesting, .hidden)
    }

    func testCreateErrorKeepsInputAndShowsMessage() {
        struct Boom: Error {}
        let controller = QuickAddPanelController(create: { _ in throw Boom() })
        controller.beginEditingOffscreenForTesting()
        controller.field.stringValue = "买猫粮"

        _ = press(#selector(NSResponder.insertNewline(_:)), in: controller)

        XCTAssertEqual(controller.phaseForTesting, .editing)
        XCTAssertEqual(controller.field.stringValue, "买猫粮")
        XCTAssertFalse(controller.errorLabel.isHidden)
    }

    func testOtherCommandsAreLeftToTheFieldEditor() {
        let controller = QuickAddPanelController(create: { _ in })
        controller.beginEditingOffscreenForTesting()
        XCTAssertFalse(press(#selector(NSResponder.moveLeft(_:)), in: controller))
    }

    func testPanelIsNonActivatingFloatingAndCanTakeKeyboard() {
        let controller = QuickAddPanelController(create: { _ in })
        let panel = controller.panel
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertTrue(panel.isFloatingPanel)
        XCTAssertTrue(panel.canBecomeKey, "borderless panels refuse key by default; the field would get no keys")
        XCTAssertFalse(panel.hidesOnDeactivate, "app is never active while the panel is up")
    }
}
