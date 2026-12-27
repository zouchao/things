// 控制器：Type Travel 打开、真异步搜索、旧查询的结果晚到（UX21）。

import XCTest
import ErrandCommands
@testable import ErrandQuickFind

/// 可以控制每次搜索何时返回的假搜索：模拟旧查询最后返回。
private actor GatedSearch {
    private var waiting: [String: CheckedContinuation<[TaskHit], Never>] = [:]
    private var started: [String] = []

    func search(_ query: String) async -> [TaskHit] {
        started.append(query)
        return await withCheckedContinuation { waiting[query] = $0 }
    }

    func release(_ query: String, with hits: [TaskHit]) {
        waiting.removeValue(forKey: query)?.resume(returning: hits)
    }

    func startedQueries() -> [String] { started }
}

@MainActor
final class QuickFindControllerTests: XCTestCase {
    private func hit(_ id: String, _ title: String) -> TaskHit {
        TaskHit(id: id, kind: .todo, title: title, isOpen: true, inTitle: true)
    }

    private func waitUntil(_ condition: @escaping () async -> Bool) async {
        for _ in 0..<200 {
            if await condition() { return }
            await Task.yield()
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        XCTFail("condition not reached")
    }

    func testTypeTravelOpensWithTheFirstCharacter() async {
        let controller = QuickFindController(localizer: .init(languages: ["en"]), search: { q in
            [TaskHit(id: "a", kind: .todo, title: "m\(q)", isOpen: true, inTitle: true)]
        })
        XCTAssertFalse(controller.isOpen)
        controller.open(typing: "m")
        XCTAssertTrue(controller.isOpen)
        XCTAssertEqual(controller.model.query, "m")
        await controller.settle()
        XCTAssertEqual(controller.model.sections.first { $0.kind == .todos }?.items.map(\.destination), [.todo("a")])
    }

    /// N34：每次输入都问一遍是不是日期；组字期间不问。
    func testTheControllerAsksForATypedDate() {
        var asked: [String] = []
        let controller = QuickFindController(localizer: .init(languages: ["en"]), search: { _ in [] }, typedDay: {
            asked.append($0)
            return $0 == "1/1" ? .page("2027-01-01", title: "Friday, Jan 1") : nil
        })
        controller.open(typing: nil)
        controller.textDidChange("1/", composing: true)
        XCTAssertEqual(asked, [""])
        controller.textDidChange("1/1", composing: false)
        XCTAssertEqual(controller.model.confirm(), .day("2027-01-01"))
    }

    func testCommandFOpensEmpty() {
        let controller = QuickFindController(localizer: .init(languages: ["en"]), search: { _ in [] })
        controller.open(typing: nil)
        XCTAssertEqual(controller.model.query, "")
        XCTAssertEqual(controller.model.sections.map(\.kind), [.lists, .quickJump])
    }

    func testOldQueryReturningLastDoesNotOverwriteTheNewOne() async {
        let gate = GatedSearch()
        let controller = QuickFindController(localizer: .init(languages: ["en"]), search: { await gate.search($0) })
        controller.open(typing: nil)
        controller.textDidChange("mi", composing: false)
        controller.textDidChange("milk", composing: false)
        await waitUntil { await gate.startedQueries() == ["mi", "milk"] }

        await gate.release("milk", with: [hit("n", "milk")])
        await waitUntil { controller.model.sections.contains { $0.kind == .todos } }
        await gate.release("mi", with: [hit("o", "mint"), hit("n", "milk")])
        await controller.settle()

        XCTAssertEqual(controller.model.query, "milk")
        XCTAssertEqual(controller.model.sections.first { $0.kind == .todos }?.items.map(\.destination), [.todo("n")])
    }

    func testCompositionDoesNotSearchAndReturnDoesNotJump() async {
        let gate = GatedSearch()
        var jumped: [QuickFindDestination] = []
        let controller = QuickFindController(localizer: .init(languages: ["zh-CN"]),
                                             search: { await gate.search($0) },
                                             jump: { jumped.append($0) })
        controller.open(typing: nil)
        controller.textDidChange("mai", composing: true)
        XCTAssertFalse(controller.returnPressed(composing: true))
        await controller.settle()
        let startedWhileComposing = await gate.startedQueries()
        XCTAssertEqual(startedWhileComposing, [])
        XCTAssertEqual(jumped, [])
        XCTAssertTrue(controller.isOpen)

        controller.textDidChange("买", composing: false)
        await waitUntil { await gate.startedQueries() == ["买"] }
        await gate.release("买", with: [hit("a", "买猫粮")])
        await controller.settle()
        XCTAssertTrue(controller.returnPressed(composing: false))
        XCTAssertEqual(jumped, [.todo("a")])
        XCTAssertFalse(controller.isOpen, "jumping closes Quick Find")
    }

    func testSearchErrorKeepsLocalSectionsAndContinueSearch() async {
        struct Boom: Error {}
        let controller = QuickFindController(localizer: .init(languages: ["en"]), search: { _ in throw Boom() })
        controller.open(typing: "inb")
        await controller.settle()
        XCTAssertEqual(controller.model.items.map(\.destination), [.list(.inbox), .continueSearch("inb")])
    }
}
