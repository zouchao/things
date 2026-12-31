// N65：快速查找里 Jira／Teams／日历各有单独一页（用户拍板：侧边栏不放图标，搜索里各占一页）。
// 三项**只在启用时显示**（N73，用户拍板；模型默认全显示，启用态由应用注入），中英文名和别名都参与匹配，折叠照原来那套（全角、大小写、重音）。
// 原来的七个快速跳转一个不动。

import XCTest
import ErrandCommands
@testable import ErrandQuickFind

final class QuickFindExternalPagesTests: XCTestCase {
    private let en = Localizer(languages: ["en"])
    private let zh = Localizer(languages: ["zh-CN"])

    private func jump(_ raw: String) throws -> QuickJump {
        try XCTUnwrap(QuickJump(rawValue: raw), "快速跳转里要有 \(raw)")
    }

    private func destinations(_ query: String, _ localizer: Localizer) -> [QuickFindDestination] {
        var model = QuickFindModel(localizer: localizer)
        _ = model.setQuery(query, composing: false)
        return model.sections.first { $0.kind == .lists }?.items.map(\.destination) ?? []
    }

    /// 空查询：三项接在「笔记」后面、「设置」前面（设置仍是最后一项）。
    func testEmptyQueryListsTheThreePagesAfterNotesAndBeforeSettings() throws {
        let model = QuickFindModel(localizer: zh)
        let jumps = model.sections.first { $0.kind == .quickJump }?.items.map(\.destination) ?? []
        XCTAssertEqual(jumps, [
            .quickJump(.tomorrow), .quickJump(.deadlines), .quickJump(.repeating),
            .quickJump(.allProjects), .quickJump(.loggedProjects), .quickJump(.notes),
            .quickJump(try jump("jira")), .quickJump(try jump("teams")), .quickJump(try jump("calendar")),
            .quickJump(.settings),
        ])
        // 名字两种语言都有（漏翻会显示资源键本身）。
        for localizer in [zh, en] {
            let m = QuickFindModel(localizer: localizer)
            let items = m.sections.first { $0.kind == .quickJump }?.items ?? []
            for raw in ["jira", "teams", "calendar"] {
                let key = try jump(raw).resourceKey
                XCTAssertEqual(key, "jump.\(raw)")
                let item = try XCTUnwrap(items.first { $0.title == localizer[key] }, "\(raw) 在 \(localizer.chain) 里有名字")
                XCTAssertNotEqual(item.title, key, "\(key) 两种语言都翻了")
                XCTAssertFalse(item.title.isEmpty)
            }
        }
        XCTAssertEqual(Localizer(languages: ["zh-CN"])["jump.calendar"], "日历")
        XCTAssertEqual(Localizer(languages: ["en"])["jump.calendar"], "Calendar")
    }

    /// 输名字就出对应的 quickJump：中文界面输英文、英文界面输中文都行。
    func testTypingEachNameFindsItsOwnPage() throws {
        let cases: [(String, String)] = [("jira", "jira"), ("Jira", "jira"), ("teams", "teams"), ("Teams", "teams"),
                                         ("日历", "calendar"), ("calendar", "calendar"), ("Calendar", "calendar")]
        for localizer in [zh, en] {
            for (query, raw) in cases {
                let expected = QuickFindDestination.quickJump(try jump(raw))
                XCTAssertTrue(destinations(query, localizer).contains(expected),
                              "\(query) → \(raw)（\(localizer.chain)），得到 \(destinations(query, localizer))")
            }
        }
    }

    /// 别名：中英文名都不含的说法（工单／会议／事件）。
    func testTheAliasesFindThemInBothUILanguages() throws {
        let cases: [(String, String)] = [("工单", "jira"), ("会议", "teams"), ("事件", "calendar"),
                                         ("issue", "jira"), ("meeting", "teams"), ("event", "calendar")]
        for localizer in [zh, en] {
            for (query, raw) in cases {
                let expected = QuickFindDestination.quickJump(try jump(raw))
                XCTAssertTrue(destinations(query, localizer).contains(expected),
                              "\(query) → \(raw)（\(localizer.chain)），得到 \(destinations(query, localizer))")
            }
        }
        // 别名本身不能是名字里已经有的一段（否则这条别名什么也没加）。
        for raw in ["jira", "teams", "calendar"] {
            let j = try jump(raw)
            for alias in j.aliases {
                for localizer in [zh, en] {
                    XCTAssertFalse(fold(localizer[j.resourceKey]).contains(fold(alias)),
                                   "\(raw) 的别名「\(alias)」已经含在名字里了")
                }
            }
        }
    }

    /// 折叠照旧：全角、大小写、首尾空白都不影响。
    func testTheNewNamesFoldLikeTheOldOnes() throws {
        for localizer in [zh, en] {
            for (query, raw) in [("ＪＩＲＡ", "jira"), ("  Teams  ", "teams"), ("ＣＡＬＥＮＤＡＲ", "calendar")] {
                let expected = QuickFindDestination.quickJump(try jump(raw))
                XCTAssertTrue(destinations(query, localizer).contains(expected), "\(query) → \(raw)")
            }
        }
    }

    /// 回车去的就是那一页（destination 是 quickJump，不是继续搜索）。
    func testReturnConfirmsThePageItself() throws {
        var model = QuickFindModel(localizer: zh)
        _ = model.setQuery("会议", composing: false)
        let item = try XCTUnwrap(model.items.first { $0.destination == .quickJump(try jump("teams")) })
        XCTAssertEqual(item.title, Localizer(languages: ["zh-CN"])["jump.teams"])
        model.moveSelection(by: try XCTUnwrap(model.items.firstIndex(of: item)))
        XCTAssertEqual(model.confirm(), .quickJump(try jump("teams")))
        XCTAssertEqual(model.confirmIfNotComposing(composing: true), nil, "组字期间不跳转")
    }

    /// 原来的七项一个没动：名字、别名、顺序照旧。
    func testTheExistingJumpsAreUntouched() throws {
        let cases: [(String, QuickFindDestination)] = [
            ("明天", .quickJump(.tomorrow)), ("Tomo", .quickJump(.tomorrow)), ("ddl", .quickJump(.deadlines)),
            ("截止", .quickJump(.deadlines)), ("重复", .quickJump(.repeating)), ("所有项目", .quickJump(.allProjects)),
            ("已归档", .quickJump(.loggedProjects)), ("笔记", .quickJump(.notes)), ("设置", .quickJump(.settings)),
        ]
        for (query, expected) in cases {
            XCTAssertTrue(destinations(query, zh).contains(expected), "\(query) → \(expected)")
        }
        XCTAssertEqual(Array(QuickJump.allCases.prefix(6)),
                       [.tomorrow, .deadlines, .repeating, .allProjects, .loggedProjects, .notes])
        XCTAssertEqual(QuickJump.allCases.last, .settings)
        XCTAssertEqual(QuickJump.deadlines.aliases, ["ddl"])
    }

    // MARK: N73 关闭即隐藏

    private func jumps(_ model: QuickFindModel) -> [QuickJump] {
        model.items.compactMap { if case .quickJump(let j) = $0.destination { j } else { nil } }
    }

    /// 关掉的来源：空查询、名字、别名都找不到；别的一项不少；打开又回来。
    func testHiddenJumpsAreNotListedOrMatched() throws {
        for hidden in [QuickJump.jira, .teams, .calendar] {
            var model = QuickFindModel(localizer: zh)
            model.setHiddenJumps([hidden])
            XCTAssertEqual(jumps(model), QuickJump.allCases.filter { $0 != hidden })
            for query in [zh[hidden.resourceKey], hidden.rawValue] + hidden.aliases {
                _ = model.setQuery(query, composing: false)
                XCTAssertFalse(jumps(model).contains(hidden), "\(query) 找不到 \(hidden)")
                model.setHiddenJumps([])
                XCTAssertTrue(jumps(model).contains(hidden), "\(query) 打开后立刻回来")
                model.setHiddenJumps([hidden])
            }
        }
    }

    /// 输入日期时「明天」仍是第一项（隐藏外部页不能错位）。
    func testTypedTomorrowStillWorksWithHiddenJumps() {
        var model = QuickFindModel(localizer: zh)
        model.setHiddenJumps([.jira, .teams, .calendar])
        _ = model.setQuery("12/31", composing: false, day: .tomorrow)
        XCTAssertEqual(model.items.first?.destination, .quickJump(.tomorrow))
    }

    /// 控制器每次打开、每次换字都问一次启用态；开着面板时也能即时重算。
    @MainActor
    func testTheControllerAsksTheProvider() {
        var on: Set<QuickJump> = []
        let controller = QuickFindController(localizer: zh, search: { _ in [] },
                                             isJumpAvailable: { ![.jira, .teams, .calendar].contains($0) || on.contains($0) })
        controller.open(typing: nil)
        XCTAssertFalse(jumps(controller.model).contains(.jira))
        on = [.jira]
        controller.refreshJumps()
        XCTAssertTrue(jumps(controller.model).contains(.jira), "开着面板时打开集成，立刻出现")
        controller.close()
        on = [.teams]
        controller.open(typing: nil)
        XCTAssertTrue(jumps(controller.model).contains(.teams))
        XCTAssertFalse(jumps(controller.model).contains(.jira))
    }
}
