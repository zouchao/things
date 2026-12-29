// N52 Task 3：Teams 的本机偏好（只有非秘密的总开关）。token 不在这里——它在 Keychain（SecretStore）。
// 模式逐字照 CalendarPreferences / JiraPreferences：UserDefaults ＋ 试用库 SHA256 前缀，不建套件（N40）。

import ErrandPlatform
import ErrandTestSupport
import Foundation
import XCTest

final class TeamsPreferencesTests: XCTestCase {
    private var defaults: UserDefaults!

    override func setUp() {
        super.setUp()
        defaults = scratchDefaults()
    }

    func testTeamsEnabledDefaultsFalse() {
        XCTAssertFalse(TeamsPreferences(defaults: defaults).enabled)
    }

    func testRoundTrip() {
        var p = TeamsPreferences(defaults: defaults)
        p.enabled = true
        XCTAssertTrue(TeamsPreferences(defaults: defaults).enabled)
        p.enabled = false
        XCTAssertFalse(TeamsPreferences(defaults: defaults).enabled)
    }

    func testNonMutatingSetWorksThroughALet() {
        let p = TeamsPreferences(defaults: defaults)
        p.enabled = true
        XCTAssertTrue(TeamsPreferences(defaults: defaults).enabled)
    }

    func testLibraryPrefixIsolation() {
        let mine = TeamsPreferences(defaults: defaults, library: URL(fileURLWithPath: "/tmp/errand-mine"))
        let trial = TeamsPreferences(defaults: defaults, library: URL(fileURLWithPath: "/tmp/errand-trial"))
        mine.enabled = true
        XCTAssertTrue(mine.enabled)
        XCTAssertFalse(trial.enabled, "试用库不能继承正式库的开关")
        XCTAssertFalse(TeamsPreferences(defaults: defaults).enabled)
    }

    func testKeyIsTeamsEnabled() {
        let p = TeamsPreferences(defaults: defaults)
        p.enabled = true
        XCTAssertEqual(defaults.object(forKey: "teams.enabled") as? Bool, true)
    }

    func testNoSecretsInDefaults() {
        let p = TeamsPreferences(defaults: defaults)
        p.enabled = true
        let keys = defaults.dictionaryRepresentation().keys.sorted()
        XCTAssertEqual(keys, ["teams.enabled"], "偏好里只有开关，没有 token")
    }

    func testDoesNotTouchCalendarOrJiraKeys() {
        let p = TeamsPreferences(defaults: defaults)
        p.enabled = true
        XCTAssertNil(defaults.object(forKey: "calendar.enabled"))
        XCTAssertNil(defaults.object(forKey: "jira.enabled"))
    }
}
