// 屏幕不可用（锁屏或熄屏）时 AppKit 不推进窗口动画、没有窗口能成为 key、真鼠标跟踪也不跑：
// 等展开动画到位再量行高/像素的用例会拿到没到位的界面而假红（N47 第一轮 12 个用例就是这么红的，
// 行视图停在 28pt、表格给它的行已经是 215pt）。契约和原来的鼠标用例一样：屏幕不可用就**跳过**
// （报告成 skipped），不是失败，也不是把断言放宽。
//
// 这段检查原来在六个测试文件里各抄了一份（CardLayoutTests、ChecklistInteractionTests、
// NewTaskUserPathTests、GetInfoTests、PopoverAnchorTests、QuickEntryLayoutTests），
// N47 收进 ErrandTestSupport，所有量显示的用例共用同一份。

import AppKit
import XCTest

public enum DisplayGuard {
    /// 屏幕亮着而且没锁屏。两个标记都要看：锁屏时屏幕可能还亮着，熄屏时也可能没锁屏。
    public static var isAvailable: Bool {
        let session = CGSessionCopyCurrentDictionary() as? [String: Any] ?? [:]
        let locked = (session["CGSSessionScreenIsLocked"] as? Bool) ?? false
        return !locked && CGDisplayIsAsleep(CGMainDisplayID()) == 0
    }
}

/// 屏幕不可用就跳过这个用例。`reason` 说清这个用例为什么要真屏幕，跳过信息里带着它。
public func requireAwakeDisplay(_ reason: String = "window animations do not run otherwise",
                                file: StaticString = #filePath, line: UInt = #line) throws {
    try XCTSkipIf(!DisplayGuard.isAvailable, "needs an awake, unlocked display: \(reason)",
                  file: file, line: line)
}
