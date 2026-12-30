// N68：应用把面板成员的偏好接到设置窗口上——注入的 defaults（测试不落用户真偏好）＋
// 试用库按库前缀（ERRAND_DATA_DIR 起的第二个库不该继承正式库的面板）。照 N66 的秘密注入守卫。
// 全部用替身：不出网、不碰系统日历、不碰用户的钥匙串和偏好。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
import CryptoKit
import ErrandTestSupport
import XCTest
@testable import ErrandApp

@MainActor
final class IntegrationPanelWiringTests: XCTestCase {
    private var apps: [TestApp] = []
    private var dirs: [URL] = []

    override func setUp() {
        super.setUp()
        _ = NSApplication.shared
        L10n.current = Localizer(languages: ["zh-Hans"])
    }

    override func tearDown() {
        for t in apps { t.app.shutdown() }
        apps.removeAll()
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    private func directory() throws -> URL {
        let dir = URL(fileURLWithPath: "/tmp/n68-\(UUID().uuidString.prefix(8))", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    /// 同一个库再开一次就传同一个目录：面板成员按库路径前缀存，换目录就是换库。
    private func launched(defaults: UserDefaults, directory dir: URL? = nil) throws -> SettingsWindowController {
        let t = TestApp(directory: try dir ?? directory(), defaults: defaults)
        apps.append(t)
        t.launch()
        t.app.main?.onSettings?()
        return try XCTUnwrap(t.app.settings)
    }

    /// 这些临时库都不是默认库，所以偏好键带库前缀（照 TeamsPreferences）。
    private func panelKey(library: URL) -> String {
        let digest = SHA256.hash(data: Data(library.standardizedFileURL.resolvingSymlinksInPath().path.utf8))
            .prefix(12).map { String(format: "%02x", $0) }.joined()
        return "lib-\(digest)/integrations.panel"
    }

    /// 设置窗口读的就是应用注入的那份偏好：在里面移除一个，注入的 defaults 里看得见，
    /// 用户的 UserDefaults.standard 一个键都不多。
    func testTheApplicationHandsItsDefaultsToThePanel() throws {
        let defaults = scratchDefaults()
        let dir = try directory()
        let settings = try launched(defaults: defaults, directory: dir)
        XCTAssertEqual(settings.integrationRegistry.members.map(\.id), ["calendar", "jira", "teams", "external_add"])
        XCTAssertTrue(settings.integrationRegistry.remove(id: "teams"))
        XCTAssertEqual(defaults.stringArray(forKey: panelKey(library: AppPaths(directory: dir).library)),
                       ["calendar", "jira", "external_add"], "面板成员落在应用注入的偏好里（这个库的前缀下）")
        XCTAssertNil(defaults.stringArray(forKey: "integrations.panel"), "非默认库不写不带前缀的那份")
    }

    /// 同一个库再开一次设置（新窗口）读回来还是少了那一个。
    func testThePanelSurvivesANewSettingsWindowOnTheSameLibrary() throws {
        let defaults = scratchDefaults()
        let dir = try directory()
        let first = try launched(defaults: defaults, directory: dir)
        XCTAssertTrue(first.integrationRegistry.remove(id: "jira"))
        // 同一个库不能同时开两个实例（库锁）：先关掉这一个，再当作「重启」开一次。
        for t in apps { t.app.shutdown() }
        apps.removeAll()
        let second = try launched(defaults: defaults, directory: dir)
        XCTAssertEqual(second.integrationRegistry.members.map(\.id), ["calendar", "teams", "external_add"])
    }

    /// 两个库各存各的面板（同一份 defaults，不同库路径前缀）：一个改成两个，另一个还是默认四个。
    func testTwoLibrariesKeepTheirOwnPanels() throws {
        let defaults = scratchDefaults()
        let mine = try launched(defaults: defaults)
        XCTAssertTrue(mine.integrationRegistry.remove(id: "teams"))
        XCTAssertTrue(mine.integrationRegistry.remove(id: "external_add"))
        XCTAssertEqual(mine.integrationRegistry.members.map(\.id), ["calendar", "jira"])

        let trial = try launched(defaults: defaults)
        XCTAssertEqual(trial.integrationRegistry.members.map(\.id), ["calendar", "jira", "teams", "external_add"],
                       "另一个库不继承这一个的面板")
        XCTAssertTrue(trial.integrationRegistry.remove(id: "calendar"))
        XCTAssertEqual(mine.integrationRegistry.members.map(\.id), ["calendar", "jira"], "另一个库改不动这一个")
        XCTAssertEqual(trial.integrationRegistry.members.map(\.id), ["jira", "teams", "external_add"])
    }
}