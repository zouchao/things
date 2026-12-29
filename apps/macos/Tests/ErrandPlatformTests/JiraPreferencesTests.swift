// N50 Task 3：Jira 的本机偏好（非秘密）。API token 不在这里——它在 Keychain（SecretStore）。
// 模式逐字照 CalendarPreferences：UserDefaults ＋ 试用库的 SHA256 前缀，不建套件（N40）。

import ErrandPlatform
import ErrandTestSupport
import Foundation
import XCTest

final class JiraPreferencesTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = scratchDefaults()
    }

    func testEnabledDefaultsFalse() {
        XCTAssertFalse(JiraPreferences(defaults: defaults).enabled)
    }

    func testStringsDefaultEmpty() {
        let p = JiraPreferences(defaults: defaults)
        XCTAssertEqual(p.site, "")
        XCTAssertEqual(p.email, "")
        XCTAssertEqual(p.jql, "")
    }

    func testRoundTrip() {
        var p = JiraPreferences(defaults: defaults)
        p.enabled = true
        p.site = "x.atlassian.net"
        p.email = "me@example.com"
        p.jql = "assignee = currentUser() AND resolution = Unresolved"
        let again = JiraPreferences(defaults: defaults)
        XCTAssertTrue(again.enabled)
        XCTAssertEqual(again.site, "x.atlassian.net")
        XCTAssertEqual(again.email, "me@example.com")
        XCTAssertEqual(again.jql, "assignee = currentUser() AND resolution = Unresolved")
    }

    func testNonMutatingSetWorksThroughALet() {
        let p = JiraPreferences(defaults: defaults)
        p.site = "y.atlassian.net"
        XCTAssertEqual(JiraPreferences(defaults: defaults).site, "y.atlassian.net")
    }

    func testLibraryPrefixIsolation() {
        let mine = JiraPreferences(defaults: defaults, library: URL(fileURLWithPath: "/tmp/errand-mine"))
        let trial = JiraPreferences(defaults: defaults, library: URL(fileURLWithPath: "/tmp/errand-trial"))
        mine.enabled = true
        mine.site = "mine.atlassian.net"
        XCTAssertFalse(trial.enabled)
        XCTAssertEqual(trial.site, "")
        // 同一个库路径再建一次读得回来（前缀是路径算出来的，不是随机的）。
        let same = JiraPreferences(defaults: defaults, library: URL(fileURLWithPath: "/tmp/errand-mine"))
        XCTAssertTrue(same.enabled)
        XCTAssertEqual(same.site, "mine.atlassian.net")
        // 默认库（无前缀）不受试用库影响。
        XCTAssertFalse(JiraPreferences(defaults: defaults).enabled)
    }

    func testTokenIsNeverWrittenToDefaults() {
        var p = JiraPreferences(defaults: defaults)
        p.enabled = true
        p.site = "x.atlassian.net"
        p.email = "me@example.com"
        p.jql = "project = PROJ"
        let all = defaults.dictionaryRepresentation()
        XCTAssertTrue(all.keys.allSatisfy { !$0.contains("token") }, "偏好里没有 token 这个键")
        XCTAssertTrue(all.values.allSatisfy { "\($0)".contains("secret") == false })
    }

    func testSiteHostStripsSchemeAndTrailingSlash() {
        var p = JiraPreferences(defaults: defaults)
        p.site = " https://x.atlassian.net/ "
        XCTAssertEqual(p.siteHost, "x.atlassian.net")
        p.site = "x.atlassian.net///"
        XCTAssertEqual(p.siteHost, "x.atlassian.net")
        p.site = "  "
        XCTAssertEqual(p.siteHost, "")
    }
}
