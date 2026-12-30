// N68：应用把面板成员的偏好接到设置窗口上——注入的 defaults（测试不落用户真偏好）＋
// 试用库按库前缀（ERRAND_DATA_DIR 起的第二个库不该继承正式库的面板）。照 N66 的秘密注入守卫。
// 全部用替身：不出网、不碰系统日历、不碰用户的钥匙串和偏好。

import AppKit
import ErrandCommands
import ErrandCoreStore
import ErrandList
import ErrandPlatform
import ErrandStore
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

    private func launched(defaults: UserDefaults) throws -> SettingsWindowController {
        let t = TestApp(directory: try directory(), defaults: defaults)
        apps.append(t)
        t.launch()
        t.app.main?.onSettings?()
        return try XCTUnwrap(t.app.settings)
    }

    /// 设置窗口读的就是应用注入的那份偏好：在里面移除一个，注入的 defaults 里看得见，
    /// 用户的 UserDefaults.standard 一个键都不多。
    func testTheApplicationHandsItsDefaultsToThePanel() throws {
        let defaults = scratchDefaults()
        let settings = try launched(defaults: defaults)
        XCTAssertEqual(settings.integrationRegistry.members.map(\.id), ["calendar", "jira", "teams", "external_add"])
        XCTAssertTrue(settings.integrationRegistry.remove(id: "teams"))
        XCTAssertEqual(defaults.stringArray(forKey: "integrations.panel"), ["calendar", "jira", "external_add"],
                       "面板成员落在应用注入的偏好里")
    }

    /// 同一个库再开一次设置（新窗口）读回来还是少了那一个。
    func testThePanelSurvivesANewSettingsWindowOnTheSameLibrary() throws {
        let defaults = scratchDefaults()
        let first = try launched(defaults: defaults)
        XCTAssertTrue(first.integrationRegistry.remove(id: "jira"))
        let second = try launched(defaults: defaults)
        XCTAssertEqual(second.integrationRegistry.members.map(\.id), ["calendar", "teams", "external_add"])
    }

    /// 试用库（非默认库）另存一份：正式库把面板改成两个，试用库还是默认四个。
    func testATrialLibraryKeepsItsOwnPanel() throws {
        let defaults = scratchDefaults()
        let standard = try launched(defaults: defaults)
        XCTAssertTrue(standard.integrationRegistry.remove(id: "teams"))
        XCTAssertTrue(standard.integrationRegistry.remove(id: "external_add"))
        XCTAssertEqual(standard.integrationRegistry.members.map(\.id), ["calendar", "jira"])

        let trialDir = try directory()
        let t = TestApp(directory: trialDir, defaults: defaults)
        apps.append(t)
        t.launch()
        t.app.main?.onSettings?()
        let trial = try XCTUnwrap(t.app.settings)
        // 这个 TestApp 的目录不是 AppPaths.standard，所以走按库前缀那一份。
        XCTAssertEqual(trial.integrationRegistry.members.map(\.id), ["calendar", "jira", "teams", "external_add"],
                       "试用库不继承正式库的面板")
        XCTAssertTrue(trial.integrationRegistry.remove(id: "calendar"))
        XCTAssertEqual(standard.integrationRegistry.members.map(\.id), ["calendar", "jira"], "试用库改不动正式库")
    }
}