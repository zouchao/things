// N38：Things 官方截图里的那份数据（侧边栏、今天、随时、计划、收件箱的卡片），给量尺寸的测试和截图探针用。
// 用同样的英文标题，两边的字宽、行距才能直接比。

import AppKit
import ErrandCoreStore
import ErrandStore
import XCTest
@testable import ErrandApp
@testable import ErrandList

@MainActor
struct ThingsSample {
    let store: CoreTaskStore
    let inboxCard: TaskID
    let passport: TaskID
    let rome: TaskID
    let guide: TaskID

    init(today: LocalDay) throws {
        let store = try CoreTaskStore.inMemory(today: today)
        self.store = store
        func task(_ title: String, _ view: ViewID, notes: String = "") throws -> TaskID {
            try store.create(title: title, notes: notes, in: view, after: store.query(view).rows.last?.id)
        }
        let important = try store.createTag("Important"), errand = try store.createTag("Errand"), phone = try store.createTag("Phone")
        let family = try store.createArea("Family")
        rome = try store.createProject("Vacation in Rome", area: family)
        let party = try store.createProject("Throw Party for Eve", area: family)
        _ = try store.createProject("Buy a New Bike", area: family)
        let work = try store.createArea("Work")
        let presentation = try store.createProject("Prepare Presentation", area: work)
        let julia = try store.createProject("Onboard Julia", area: work)
        for title in ["Write User Guide", "Order Team T-Shirts"] { _ = try store.createProject(title, area: work) }
        let hobbies = try store.createArea("Hobbies")
        for title in ["Learn Basic Italian", "Run a Marathon"] { _ = try store.createProject(title, area: hobbies) }

        inboxCard = try task("Notify Kindergarten about vacay dates", .inbox, notes: "info@kindergarten.com")
        try store.setWhen([inboxCard], .on(today.adding(days: 1), evening: false))
        try store.setReminder([inboxCard], time: "19:00")
        try store.setDeadline([inboxCard], today.adding(days: 17))
        _ = try task("Check with IT", .inbox, notes: "n")
        _ = try task("Buy groceries for dinner", .inbox, notes: "n")

        let haircut = try task("Get a haircut", .anytime)
        try store.editTags([haircut], add: [errand], remove: [])
        passport = try task("Renew passport", .area(family))
        try store.addChecklist(to: passport, titles: ["Collect required documents", "Schedule an appointment", "Visit agency",
                                                      "Track processing", "Pick up passport"], after: nil)
        for item in try store.checklist(of: passport).prefix(2) { try store.toggleChecklist(item.id) }
        _ = try task("Call the plumber", .area(family), notes: "n")
        guide = try task("Borrow Emma's travel guide", .project(rome))
        for title in ["Book flights", "Book a hotel room", "Add trip dates to calendar"] { _ = try task(title, .project(rome), notes: "n") }
        let report = try task("Finish expense report", .area(work))
        try store.setDeadline([report], today)
        let call = try task("Confirm conference call for Friday", .area(work))
        let lunch = try task("Organize team lunch", .project(julia))
        let review = try task("Review milestones from last quarter", .project(presentation))
        try store.editTags([review], add: [important], remove: [])
        for id in [guide, report, call, lunch, review] { try store.setWhen([id], .on(today, evening: false)) }
        let dinner = try task("Make dinner reservation", .project(party))
        let bag = try task("Pack bag for Olivia's field trip", .area(family))
        for id in [dinner, bag] { try store.setWhen([id], .on(today, evening: true)) }
        for (title, container, days) in [("Check out restaurants", ViewID.project(party), 1), ("Resubmit design proposal", .area(work), 1),
                                         ("Buy a gift for Eve", .project(party), 2), ("Plan weekend hiking trip", .area(family), 2)] {
            let id = try task(title, container)
            try store.setWhen([id], .on(today.adding(days: days), evening: false))
        }
        try store.editTags([dinner], add: [phone], remove: [])
        // 只在快速查找里出现（quickfind-mac-poster.jpg）：某天的项目，不进上面几页。
        let weekly = try store.createProject("Weekly Review", area: hobbies)
        _ = try task("Review most important areas and projects", .project(weekly))
        try store.setWhen([weekly], .someday)
    }

    /// 摆出 Things 截图里的一页。
    func show(_ shot: String, in main: MainWindowController) throws {
        switch shot {
        case "today": main.show(.today)
        case "anytime": main.show(.anytime)
        case "upcoming": main.show(.upcoming)
        case "card":
            main.show(.upcoming)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            main.list.expandCard(inboxCard)
        case "checklist":
            main.show(.anytime)
            RunLoop.main.run(until: Date().addingTimeInterval(0.1))
            main.list.expandCard(passport)
        case "when":
            main.show(.project(rome))
            main.list.selectIDs([guide])
            main.handler.perform("when.jump_start")
        case "quickfind":
            main.show(.today)
            main.openQuickFind(typing: nil)
            let panel = try XCTUnwrap(main.popoverControllerForTesting as? QuickFindPanelController)
            let editor = try XCTUnwrap(panel.fieldForTesting.currentEditor() as? NSTextView)
            editor.insertText("impo", replacementRange: editor.selectedRange())
        default: XCTFail(shot)
        }
    }
}
