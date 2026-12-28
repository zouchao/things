// N47：屏幕守卫本身的契约。屏幕不可用（锁屏或熄屏）时量显示的用例要**跳过**，不是失败；
// 屏幕可用时照跑，断言一点不放宽。这条契约在两种屏幕状态下都测得出来，所以不管机器锁没锁都跑。

import AppKit
import ErrandTestSupport
import XCTest

@MainActor
final class DisplayGuardTests: XCTestCase {
    /// 判据就是那两个系统标记：锁屏时屏幕可能还亮着，熄屏时也可能没锁屏，两个都要看。
    func testIsAvailableIsExactlyAwakeAndUnlocked() {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        let asleep = CGDisplayIsAsleep(CGMainDisplayID()) != 0
        XCTAssertEqual(DisplayGuard.isAvailable, !locked && !asleep,
                       "locked=\(locked) asleep=\(asleep)")
    }

    /// 不可用就抛 XCTSkip（XCTest 记成 skipped），可用就正常返回——不是抛别的错，也不是悄悄放宽。
    func testRequireAwakeDisplaySkipsExactlyWhenTheDisplayIsUnavailable() {
        if DisplayGuard.isAvailable {
            XCTAssertNoThrow(try requireAwakeDisplay("a probe"))
        } else {
            XCTAssertThrowsError(try requireAwakeDisplay("a probe")) { error in
                XCTAssertTrue(error is XCTSkip, "it must skip, not fail: \(error)")
            }
        }
    }

    /// 跳过信息里带着「为什么这个用例要真屏幕」，看报告就知道缺的是什么条件。
    func testTheSkipCarriesTheReason() throws {
        try XCTSkipIf(DisplayGuard.isAvailable, "only checkable while the display is unavailable")
        XCTAssertThrowsError(try requireAwakeDisplay("mouse tracking does not run otherwise")) { error in
            let message = (error as? XCTSkip)?.message ?? "\(error)"
            XCTAssertTrue(message.contains("needs an awake, unlocked display"), message)
            XCTAssertTrue(message.contains("mouse tracking does not run otherwise"), message)
        }
    }
}
