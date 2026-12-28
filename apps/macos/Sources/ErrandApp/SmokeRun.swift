// 开发包的端到端冒烟（B5 完成标准：新建 → 排期 → 完成 → 撤销 → 退出重开数据仍在 → 恢复快照）。
// 分两次启动跑：`--smoke=write` 写入后退出，`--smoke=verify` 重新打开同一个库检查并恢复快照。
// 只该对 ERRAND_DATA_DIR 指向的临时目录用，脚本 scripts/app-smoke.sh 负责这一点。

import ErrandCoreStore
import ErrandList
import ErrandStore
import Foundation

@MainActor
struct SmokeRun {
    let store: CoreTaskStore
    var phase: String = CommandLine.arguments.first { $0.hasPrefix("--smoke=") }.map { String($0.dropFirst(8)) } ?? "write"

    struct Failure: Error, CustomStringConvertible {
        let description: String
    }

    private func check(_ ok: Bool, _ what: String) throws {
        ErrandApplication.log("smoke \(ok ? "ok  " : "FAIL") \(what)")
        if !ok { throw Failure(description: what) }
    }

    func run() throws {
        switch phase {
        case "write": try write()
        case "verify": try verify()
        case "calendar": calendar()
        default: throw Failure(description: "unknown smoke phase \(phase)")
        }
    }

    private func write() throws {
        let launch = try store.notify(.launch)
        try check(launch.snapshot != nil || (try store.snapshots().contains { $0.kind == .daily }), "daily snapshot on launch")
        let id = try store.create(title: "冒烟：买牛奶", notes: "", in: .inbox, after: nil)
        try check(try store.query(.inbox).rows.contains { $0.id == id }, "new to-do is in the inbox")
        try store.setWhen([id], .on(store.today, evening: false))
        try check(try store.query(.today).rows.contains { $0.id == id }, "scheduled for today")
        try store.setStatus([id], .completed)
        try check(try store.task(id).status == .completed, "completed")
        try store.undo()
        try check(try store.task(id).status == .open, "undo reopened it")
        try check(try store.query(.today).rows.contains { $0.id == id && $0.status == .open }, "still in today after undo")
        try organize()
        try reminders()
        try "\(id)\n".write(to: marker, atomically: true, encoding: .utf8)
        ErrandApplication.log("smoke write done id=\(id)")
    }

    /// C3：在磁盘库（已跑第 5 版 heading_versions 迁移）上走一遍清单、标签、分组标题、关闭项目时的剩余子项、搜索。
    private func organize() throws {
        let p = try store.createProject("冒烟：搬家")
        let h = try store.createHeading("打包", in: p)
        let a = try store.create(title: "冒烟：装箱", notes: "", in: .heading(h), after: nil)
        try store.addChecklist(to: a, titles: ["衣服", "电脑"], after: nil)
        try check(try store.task(a).checklist == ChecklistProgress(done: 0, total: 2), "checklist shows 0/2")
        let tag = try store.createTag("冒烟标签")
        try store.editTags([a], add: [tag], remove: [])
        try check(try store.page(.tag(tag), filter: ListFilter()).result.rows.map(\.id) == [a], "tag view lists the tagged to-do")
        try check(try store.openChildren([p]) == 1, "closing the project would leave 1 open to-do")
        try store.close([p], .completed, remaining: .cancelAll)
        try check(try store.task(a).status == .canceled, "remaining to-do canceled with the project")
        try store.undo()
        try check(try store.task(a).status == .open, "one undo reopens both")
        try check(try store.fullSearch("冒烟标签").contains { $0.id == a }, "continue search finds the to-do by its tag")
        try store.moveHeading(h, after: nil, before: nil)
        try check(try store.headings(in: p).first?.version ?? 0 >= 1, "heading has a version (migration 5)")
    }

    /// C4：在磁盘库上走一遍提醒：设置（无日期的同时排到今天）、规划交给假定的系统、关闭后取消、撤销恢复。
    /// 只调核心的规划，不碰通知中心，冒烟不会弹授权请求。
    private func reminders() throws {
        let a = try store.create(title: "冒烟：提醒", notes: "", in: .anytime, after: nil)
        try store.setReminder([a], time: "23:59")
        let row = try store.task(a)
        try check(row.reminderTime == "23:59" && row.when == .on(store.today, evening: false), "reminder set, scheduled for today")
        let now = "\(store.today)T00:00"
        let plan = try store.planReminders(now: now, offsetMinutes: 0, transitions: [], capacity: 64, pending: [])
        try check(plan.add.contains { $0.key == "item:\(a)" && $0.fire == "\(store.today)T23:59" }, "planner books it at 23:59")
        let held = plan.add.map { ReminderPlanEntry(key: $0.key, title: $0.title, fire: $0.fire) }
        try store.setStatus([a], .completed)
        let closed = try store.planReminders(now: now, offsetMinutes: 0, transitions: [], capacity: 64, pending: held)
        try check(closed.remove.contains("item:\(a)"), "completing it cancels the booking")
        try store.undo()
        let back = try store.planReminders(now: now, offsetMinutes: 0, transitions: [], capacity: 64, pending: [])
        try check(back.add.contains { $0.key == "item:\(a)" }, "undo brings the reminder back")
    }

    private func verify() throws {
        let id = try String(contentsOf: marker, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        _ = try store.notify(.launch)
        let row = try store.task(id)
        try check(row.title == "冒烟：买牛奶" && row.status == .open && row.isInToday, "after relaunch the to-do is still there, open, in today")
        try check(!store.history.canUndo, "undo history cleared by the restart")
        let daily = try store.snapshots().filter { $0.kind == .daily }
        try check(!daily.isEmpty, "a daily snapshot is listed")
        // 快照是第一次启动时、新建之前做的：恢复后这条任务就不在了。
        let extra = try store.create(title: "冒烟：恢复前新建", notes: "", in: .inbox, after: nil)
        try store.restore(snapshot: daily.last!)
        try check((try? store.task(id)) == nil, "restored snapshot predates the to-do")
        try check((try? store.task(extra)) == nil, "restore replaced later changes")
        try check(try store.snapshots().contains { $0.kind == .preRestore }, "a pre-restore snapshot was kept")
        ErrandApplication.log("smoke verify done")
    }

    /// N45 的真实日历试用：只有显式 `--smoke=calendar` 才跑，默认的 write/verify 一步系统日历都不碰。
    /// 用真的 EKEventStore：第一次打开开关时系统会问一次日历权限（等最多 20 秒，没人回答就照实记下来）。
    /// 只记数量和形状，不把用户日历里的标题写进日志。跑完把试用库的开关关回去。
    private func calendar() {
        let library = URL(fileURLWithPath: ProcessInfo.processInfo.environment["ERRAND_DATA_DIR"] ?? NSTemporaryDirectory())
        let service = CalendarService(customLibrary: library)
        service.log = { ErrandApplication.log("smoke calendar: \($0)") }
        ErrandApplication.log("smoke calendar: access before = \(service.access.rawValue)")
        service.setEnabled(true)
        let deadline = Date().addingTimeInterval(20)
        while service.isRequesting, Date() < deadline {
            RunLoop.main.run(until: Date().addingTimeInterval(0.2))
        }
        ErrandApplication.log("smoke calendar: access after = \(service.access.rawValue) still_asking=\(service.isRequesting)")
        let calendars = service.calendars()
        ErrandApplication.log("smoke calendar: calendars = \(calendars.count), sources = \(Set(calendars.map(\.sourceTitle)).count)")
        let today = store.today
        let events = service.events(on: today)
        let allDay = events.filter(\.isAllDay).count
        ErrandApplication.log("smoke calendar: today \(today) events = \(events.count) (all-day \(allDay), timed \(events.count - allDay))")
        let tomorrow = service.events(on: today.adding(days: 1))
        ErrandApplication.log("smoke calendar: tomorrow events = \(tomorrow.count)")
        // 往后找一个月，看看真的有事件的那一天摆出来是什么样（不记标题）。
        for offset in 0...30 {
            let day = today.adding(days: offset)
            let list = service.events(on: day)
            guard !list.isEmpty else { continue }
            let spanning = list.filter { !CalendarDay.startsOn($0, day) }.count
            let result = (try? store.query(.day(day))) ?? ViewResult(view: .day(day), title: "", sections: [])
            let model = TaskListModel(result: result, today: today, calendar: CalendarPresentation(events: [day: list]))
            let rows = model.rows.filter { $0.kind == .event }
            ErrandApplication.log("smoke calendar: first day with events = +\(offset) days, events = \(list.count) "
                + "(all-day \(list.filter(\.isAllDay).count), continuing \(spanning)), rows = \(rows.count), "
                + "first row time = \(rows.first?.eventTime ?? "(bar)"), above tasks = \(model.rows.first?.kind == .event)")
            break
        }
        var foundTimed = false
        for offset in 0...90 {
            let day = today.adding(days: offset)
            guard let timed = service.events(on: day).first(where: { !$0.isAllDay && CalendarDay.startsOn($0, day) })
            else { continue }
            foundTimed = true
            let page = TaskListModel(result: ViewResult(view: .day(day), title: "", sections: []), today: today,
                                     calendar: CalendarPresentation(events: [day: [timed]]))
            let row = page.rows.first
            ErrandApplication.log("smoke calendar: first timed event = +\(offset) days, time = \(row?.eventTime ?? "-"), "
                + "length_minutes = \(Int(timed.end.timeIntervalSince(timed.start) / 60)), spoken = \(row?.eventSpoken?.isEmpty == false)")
            break
        }
        if !foundTimed { ErrandApplication.log("smoke calendar: no timed event in the next 90 days") }
        // 试用库的开关关回去：不给用户留下开着的日历。
        service.setEnabled(false)
        ErrandApplication.log("smoke calendar: done, enabled = \(service.isEnabled)")
    }

    private var marker: URL {
        URL(fileURLWithPath: ProcessInfo.processInfo.environment["ERRAND_DATA_DIR"] ?? NSTemporaryDirectory())
            .appendingPathComponent("smoke-id.txt")
    }
}
