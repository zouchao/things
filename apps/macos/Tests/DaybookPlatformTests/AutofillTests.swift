// C5 · 快速添加并自动填充（T18 ⌃⌥Space）：浏览器取标题和网址，其他应用取选中文字，都读不到时写应用名；
// 权限失败退回空面板加一行提示。读系统的部分是替身：测试从不发 Apple Event、不读辅助功能。

import XCTest
@testable import DaybookPlatform

@MainActor
final class AutofillTests: XCTestCase {
    final class FakeReader: AutofillReading {
        var app: FrontmostApp?
        var page: Result<(title: String, url: String), AutofillFailure> = .failure(.unavailable)
        var selection: Result<String, AutofillFailure> = .failure(.notPermitted)
        private(set) var pageRequests: [String] = []
        func frontmostApp() -> FrontmostApp? { app }
        func browserPage(bundleID: String) -> Result<(title: String, url: String), AutofillFailure> {
            pageRequests.append(bundleID)
            return page
        }
        func selectedText() -> Result<String, AutofillFailure> { selection }
    }

    private func resolve(_ reader: FakeReader) -> AutofillContent {
        AutofillResolver(reader: reader, ownBundleID: "app.daybook.dev").resolve()
    }

    func testBrowsersGiveThePageTitleAndURL() {
        for (id, name) in [("com.apple.Safari", "Safari"), ("com.google.Chrome", "Google Chrome"), ("com.microsoft.edgemac", "Microsoft Edge")] {
            let r = FakeReader()
            r.app = FrontmostApp(bundleID: id, name: name)
            r.page = .success(("Daybook 设计", "https://example.com/daybook"))
            XCTAssertEqual(resolve(r), AutofillContent(title: "Daybook 设计", notes: "https://example.com/daybook"), id)
            XCTAssertEqual(r.pageRequests, [id])
        }
    }

    func testAnUntitledPageUsesTheURLAsTitle() {
        let r = FakeReader()
        r.app = FrontmostApp(bundleID: "com.apple.Safari", name: "Safari")
        r.page = .success(("  ", "https://example.com"))
        XCTAssertEqual(resolve(r).title, "https://example.com")
    }

    func testADeniedBrowserDegradesToAnEmptyPanelWithAHint() {
        let r = FakeReader()
        r.app = FrontmostApp(bundleID: "com.google.Chrome", name: "Google Chrome")
        r.page = .failure(.notPermitted)
        let c = resolve(r)
        XCTAssertEqual(c.title, "")
        XCTAssertEqual(c.notes, "")
        XCTAssertEqual(c.hint, "没有权限读取 Google Chrome 的网页：在 系统设置 › 隐私与安全性 › 自动化 中允许 Daybook")
        r.page = .failure(.unavailable)
        XCTAssertEqual(resolve(r).hint, "没有读到 Google Chrome 的当前网页")
    }

    func testOtherAppsGiveTheSelectedText() {
        let r = FakeReader()
        r.app = FrontmostApp(bundleID: "com.apple.TextEdit", name: "文本编辑")
        r.selection = .success("  回复王经理的邮件  ")
        XCTAssertEqual(resolve(r), AutofillContent(title: "回复王经理的邮件", notes: "来自 文本编辑"))
        XCTAssertEqual(r.pageRequests, [], "no Apple Events to apps that are not browsers")
        r.selection = .success("第一行\n第二行\n第三行")
        XCTAssertEqual(resolve(r), AutofillContent(title: "第一行", notes: "第二行\n第三行\n\n来自 文本编辑"))
    }

    func testUnreadableSelectionFallsBackToTheAppName() {
        let r = FakeReader()
        r.app = FrontmostApp(bundleID: "com.apple.mail", name: "邮件")
        for selection: Result<String, AutofillFailure> in [.failure(.notPermitted), .failure(.unavailable), .success("   ")] {
            r.selection = selection
            XCTAssertEqual(resolve(r), AutofillContent(notes: "来自 邮件"))
        }
    }

    func testNothingFromDaybookItselfOrWithNoFrontmostApp() {
        let r = FakeReader()
        XCTAssertEqual(resolve(r), AutofillContent())
        r.app = FrontmostApp(bundleID: "app.daybook.dev", name: "Daybook")
        r.selection = .success("自己")
        XCTAssertEqual(resolve(r), AutofillContent())
    }
}
