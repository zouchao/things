// 全局快捷键的录制与绑定（ui-design §7 表「快速添加（全局）：首次启用时录制」、规则 3）。

import Carbon.HIToolbox
import XCTest
@testable import DaybookPlatform

@MainActor
final class HotKeyBindingTests: XCTestCase {
    private let ctrlOptSpace = HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.control, .option])
    private let cmdShiftK = HotKeyCombo(keyCode: UInt32(kVK_ANSI_K), modifiers: [.command, .shift])

    private func defaults() -> UserDefaults {
        let name = "hotkey-tests-\(UUID().uuidString)"
        let d = UserDefaults(suiteName: name)!
        d.removePersistentDomain(forName: name)
        return d
    }

    /// 测试替身：记录注册了哪些组合键，`taken` 里的组合键注册失败（系统或别的应用占用）。
    private final class FakeRegistrar: HotKeyRegistering {
        var taken: Set<HotKeyCombo> = []
        private(set) var active: HotKeyCombo?
        func register(_ combo: HotKeyCombo, handler: @escaping GlobalHotKey.Handler) throws -> AnyObject {
            if taken.contains(combo) { throw HotKeyError(status: OSStatus(eventHotKeyExistsErr)) }
            active = combo
            return Token { [weak self] in if self?.active == combo { self?.active = nil } }
        }
        final class Token {
            let onRelease: () -> Void
            init(_ onRelease: @escaping () -> Void) { self.onRelease = onRelease }
            deinit { onRelease() }
        }
    }

    func testFirstLaunchHasNoBindingAndAsksToRecord() {
        let binding = HotKeyBinding(defaults: defaults(), registrar: FakeRegistrar()) { _ in }
        XCTAssertNil(binding.combo)
        XCTAssertTrue(binding.shouldOfferFirstRecording)
        binding.skipFirstRecording()
        XCTAssertFalse(binding.shouldOfferFirstRecording, "skipping is remembered; ⌘N still works in the app")
    }

    func testRecordingRegistersAndPersists() throws {
        let d = defaults()
        let registrar = FakeRegistrar()
        let binding = HotKeyBinding(defaults: d, registrar: registrar) { _ in }
        XCTAssertEqual(binding.record(ctrlOptSpace), .bound(ctrlOptSpace))
        XCTAssertEqual(registrar.active, ctrlOptSpace)
        XCTAssertFalse(binding.shouldOfferFirstRecording)

        // 重启：从 UserDefaults 读回并重新注册。
        let again = FakeRegistrar()
        let restored = HotKeyBinding(defaults: d, registrar: again) { _ in }
        restored.activate()
        XCTAssertEqual(restored.combo, ctrlOptSpace)
        XCTAssertEqual(again.active, ctrlOptSpace)
    }

    /// 规则 3：系统拒绝时解释冲突，保留原绑定。
    func testConflictKeepsThePreviousBinding() {
        let registrar = FakeRegistrar()
        let binding = HotKeyBinding(defaults: defaults(), registrar: registrar) { _ in }
        _ = binding.record(ctrlOptSpace)
        registrar.taken = [cmdShiftK]

        XCTAssertEqual(binding.record(cmdShiftK), .conflict(cmdShiftK, kept: ctrlOptSpace))
        XCTAssertEqual(binding.combo, ctrlOptSpace)
        XCTAssertEqual(registrar.active, ctrlOptSpace, "the old shortcut still works")
    }

    func testCombosWithoutACommandModifierAreRefused() {
        let registrar = FakeRegistrar()
        let binding = HotKeyBinding(defaults: defaults(), registrar: registrar) { _ in }
        let bare = HotKeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: [])
        let shiftOnly = HotKeyCombo(keyCode: UInt32(kVK_ANSI_A), modifiers: [.shift])
        XCTAssertEqual(binding.record(bare), .needsModifier)
        XCTAssertEqual(binding.record(shiftOnly), .needsModifier)
        XCTAssertNil(registrar.active)
    }

    /// ui-design §7 规则 2：⌃Space 切换输入源、⌘Space 是 Spotlight，不强行注册。
    func testSystemReservedCombosAreConflicts() {
        let binding = HotKeyBinding(defaults: defaults(), registrar: FakeRegistrar()) { _ in }
        for combo in [HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.control]),
                      HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.command])] {
            XCTAssertEqual(binding.record(combo), .conflict(combo, kept: nil))
        }
        XCTAssertNil(binding.combo)
    }

    func testClearUnregisters() {
        let registrar = FakeRegistrar()
        let binding = HotKeyBinding(defaults: defaults(), registrar: registrar) { _ in }
        _ = binding.record(ctrlOptSpace)
        binding.clear()
        XCTAssertNil(binding.combo)
        XCTAssertNil(registrar.active)
    }

    func testDisplayStringFollowsMacConventions() {
        XCTAssertEqual(ctrlOptSpace.display, "⌃⌥Space")
        XCTAssertEqual(cmdShiftK.display, "⇧⌘K")
    }

    func testCombosComeFromKeyEvents() throws {
        let event = try XCTUnwrap(NSEvent.keyEvent(
            with: .keyDown, location: .zero, modifierFlags: [.control, .option], timestamp: 0, windowNumber: 0,
            context: nil, characters: " ", charactersIgnoringModifiers: " ", isARepeat: false,
            keyCode: UInt16(kVK_Space)))
        XCTAssertEqual(HotKeyCombo(event: event), ctrlOptSpace)
    }

    // MARK: C5 快速添加并自动填充（⌃⌥Space，可录制）

    /// 有默认键的绑定：第一次启动就注册默认键，不提示首次录制；清除后记住「不要」，下次启动也不回来。
    func testABindingWithADefaultRegistersItAndRemembersClearing() {
        let d = defaults()
        let registrar = FakeRegistrar()
        let autofill = HotKeyBinding(defaults: d, registrar: registrar, key: "quickAdd.autofill.hotKey",
                                     defaultCombo: ctrlOptSpace) { _ in }
        XCTAssertEqual(autofill.combo, ctrlOptSpace)
        XCTAssertFalse(autofill.shouldOfferFirstRecording)
        XCTAssertTrue(autofill.activate())
        XCTAssertEqual(registrar.active, ctrlOptSpace)

        autofill.clear()
        XCTAssertNil(registrar.active)
        let again = HotKeyBinding(defaults: d, registrar: registrar, key: "quickAdd.autofill.hotKey",
                                  defaultCombo: ctrlOptSpace) { _ in }
        XCTAssertNil(again.combo, "a cleared default stays cleared")
        XCTAssertFalse(again.activate())
        XCTAssertEqual(again.record(cmdShiftK), .bound(cmdShiftK))
        let third = HotKeyBinding(defaults: d, registrar: registrar, key: "quickAdd.autofill.hotKey",
                                  defaultCombo: ctrlOptSpace) { _ in }
        XCTAssertEqual(third.combo, cmdShiftK, "a recorded combo replaces the default")
    }

    /// 两个绑定各存各的：录制自动填充不改快速添加的键，也不算快速添加的「首次录制」。
    func testTwoBindingsKeepTheirOwnCombos() {
        let d = defaults()
        let quick = HotKeyBinding(defaults: d, registrar: FakeRegistrar()) { _ in }
        let autofill = HotKeyBinding(defaults: d, registrar: FakeRegistrar(), key: "quickAdd.autofill.hotKey",
                                     defaultCombo: ctrlOptSpace) { _ in }
        XCTAssertEqual(autofill.record(cmdShiftK), .bound(cmdShiftK))
        XCTAssertNil(HotKeyBinding(defaults: d, registrar: FakeRegistrar()) { _ in }.combo)
        XCTAssertTrue(quick.shouldOfferFirstRecording)
    }

    func testDeactivateReleasesTheRegistrationButKeepsTheCombo() {
        let registrar = FakeRegistrar()
        let binding = HotKeyBinding(defaults: defaults(), registrar: registrar, key: "k", defaultCombo: ctrlOptSpace) { _ in }
        binding.activate()
        binding.deactivate()
        XCTAssertNil(registrar.active)
        XCTAssertEqual(binding.combo, ctrlOptSpace)
    }

    /// Carbon 把每个热键事件发给所有装在分派目标上的处理者：每个热键要有自己的 ID，回调只认自己的。
    func testEachGlobalHotKeyGetsItsOwnID() {
        let a = GlobalHotKey.nextID(), b = GlobalHotKey.nextID()
        XCTAssertNotEqual(a, b)
    }
}

/// 真实的 Carbon 注册：同一组合键第二次注册被系统拒绝，绑定报冲突并保留原值。
/// 用 ⌃⌥⇧⌘F12 这种没人用的组合，测试结束即注销，不影响用户的快捷键。
@MainActor
final class CarbonHotKeyConflictTests: XCTestCase {
    func testTheSystemRefusesADuplicateAndTheOldBindingIsKept() throws {
        let rare = HotKeyCombo(keyCode: UInt32(kVK_F12), modifiers: [.control, .option, .shift, .command])
        let other = HotKeyCombo(keyCode: UInt32(kVK_F11), modifiers: [.control, .option, .shift, .command])
        let holder = try CarbonHotKeyRegistrar().register(rare) { _ in }
        let name = "hotkey-carbon-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name); _ = holder }

        let binding = HotKeyBinding(defaults: defaults) { _ in }
        XCTAssertEqual(binding.record(other), .bound(other))
        XCTAssertEqual(binding.record(rare), .conflict(rare, kept: other))
        XCTAssertEqual(binding.combo, other)
        binding.clear()
    }
}
