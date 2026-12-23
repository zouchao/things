// 用户报告：系统是深色模式时，主窗口一部分仍是白的（列表外围和顶部）。
// 内容区的根视图在加载时设一次 `Theme.bg.cgColor`：动态颜色在那一刻按当时的外观解析成固定值，
// 之后切外观不会更新。这里在浅色下建好视图，再切到深色，看图层的背景是否跟着变。

import AppKit
import XCTest
@testable import DaybookList

@MainActor
final class ThemeBackgroundTests: XCTestCase {
    private func resolved(_ color: NSColor, in appearance: NSAppearance.Name) -> CGColor {
        var out = color.cgColor
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { out = color.cgColor }
        return out
    }

    func testTheBackgroundFollowsAnAppearanceChange() {
        let view = ThemedBackgroundView(color: Theme.bg)
        view.appearance = NSAppearance(named: .aqua)
        view.frame = NSRect(x: 0, y: 0, width: 100, height: 100)
        view.displayIfNeeded()
        XCTAssertEqual(view.layer?.backgroundColor, resolved(Theme.bg, in: .aqua), "light background in light mode")

        view.appearance = NSAppearance(named: .darkAqua)
        view.displayIfNeeded()
        XCTAssertEqual(view.layer?.backgroundColor, resolved(Theme.bg, in: .darkAqua), "dark background after switching to dark")
    }
}
