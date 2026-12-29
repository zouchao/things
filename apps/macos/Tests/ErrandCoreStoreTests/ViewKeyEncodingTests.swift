// N60：三个编码点（query 的 view 键、page 的列表页键、随时／某天排序的组）从
// `ViewID.description` 字符串改成类型化的 FFI 枚举。这里钉住**产品行为零变化**：
// 把新枚举投影回旧拼写（拼写在本文件独立写一遍，不复用适配器），与 `ViewID.description`
// 逐字节对照。映射错一个变体、日期格式变了、items 顺序变了，这里就红。
//
// 不可达的 case 显式抛 `invalid_argument`——和类型化前把那个字符串交给核心解析得到的
// 错误码一样（核心那时返回 `unknown view \`…\`` → invalid_argument），不静默兜底。

import ErrandCore
import ErrandStore
import XCTest
@testable import ErrandCoreStore

@MainActor
final class ViewKeyEncodingTests: XCTestCase {
    private let d = LocalDay(year: 2026, month: 12, day: 18)

    // MARK: 枚举 → 旧拼写（独立写一遍）

    private func spelling(_ v: FfiView) -> String {
        switch v {
        case .inbox: return "inbox"
        case .today: return "today"
        case .upcoming: return "upcoming"
        case .anytime: return "anytime"
        case .someday: return "someday"
        case .logbook: return "logbook"
        case .trash: return "trash"
        }
    }

    private func spelling(_ l: FfiListKey) -> String {
        switch l {
        case .area(let id): return "area:\(id)"
        case .project(let id): return "project:\(id)"
        case .heading(let id): return "heading:\(id)"
        }
    }

    private func spelling(_ k: FfiViewKey) -> String {
        switch k {
        case .system(let view): return spelling(view)
        case .list(let key): return spelling(key)
        }
    }

    private func spelling(_ k: FfiPageKey) -> String {
        switch k {
        case .view(let key): return spelling(key)
        case .tag(let id): return "tag:\(id)"
        case .deadlines: return "deadlines"
        case .tomorrow: return "tomorrow"
        case .on(let date): return "day:\(date)"
        case .notes: return "notes"
        case .loggedProjects: return "logged_projects"
        case .items(let ids): return "items:\(ids.joined(separator: ","))"
        }
    }

    // MARK: 用例表

    /// `query()` 里会走到 `core.view(key:)` 的十个 ViewID。
    private var viewKeyCases: [ViewID] {
        [.inbox, .today, .upcoming, .anytime, .someday, .logbook, .trash,
         .project("p1"), .area("a1"), .heading("h1")]
    }

    /// `page()` 里会走到 `core.listPage(key:)` 的十七个 ViewID（重复、所有项目在上一行短路）。
    private var pageKeyCases: [ViewID] {
        viewKeyCases + [.tag("t1"), .deadlines, .tomorrow, .day(d), .notes, .loggedProjects,
                        .items(["i1", "i2"]), .items([]), .items(["only"])]
    }

    // MARK: view 键

    func testViewKeySpellsExactlyWhatTheCoreUsedToParse() throws {
        for view in viewKeyCases {
            XCTAssertEqual(spelling(try CoreTaskStore.viewKey(view)), view.description, "\(view)")
        }
    }

    func testViewKeyRejectsTheViewsThatNeverReachIt() {
        let unreachable: [ViewID] = [.tag("t1"), .repeating, .deadlines, .allProjects, .loggedProjects,
                                     .tomorrow, .day(d), .notes, .items(["i1"]), .jira]
        for view in unreachable {
            XCTAssertThrowsError(try CoreTaskStore.viewKey(view), "\(view)") { error in
                XCTAssertEqual((error as? StoreError)?.code, "invalid_argument", "\(view)")
            }
        }
    }

    // MARK: 列表页键

    func testPageKeySpellsExactlyWhatTheCoreUsedToParse() throws {
        for view in pageKeyCases {
            XCTAssertEqual(spelling(try CoreTaskStore.pageKey(view)), view.description, "\(view)")
        }
    }

    /// 「明天」仍是核心的 Tomorrow（随日子走），不是固定的一天：类型化前后同一条路。
    func testTomorrowStaysTheCoresTomorrowRatherThanAFixedDay() throws {
        XCTAssertEqual(spelling(try CoreTaskStore.pageKey(.tomorrow)), "tomorrow")
        XCTAssertEqual(spelling(try CoreTaskStore.pageKey(.day(d))), "day:2026-12-18")
    }

    func testPageKeyRejectsRepeatingAllProjectsAndJira() {
        for view in [ViewID.repeating, .allProjects, .jira] {
            XCTAssertThrowsError(try CoreTaskStore.pageKey(view), "\(view)") { error in
                XCTAssertEqual((error as? StoreError)?.code, "invalid_argument", "\(view)")
            }
        }
    }

    // MARK: 排序的组

    func testOrderGroupSpellsTheContainerKey() {
        XCTAssertEqual(spelling(CoreTaskStore.orderGroup(.area, id: "a1")), "area:a1")
        XCTAssertEqual(spelling(CoreTaskStore.orderGroup(.project, id: "p1")), "project:p1")
    }
}
