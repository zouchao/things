// 绑定测试：在 Swift 侧重放 core/fixtures/contract/*.json，和 Rust 的
// contract_fixtures.rs、C# 的 ContractFixtureTests.cs 读同一批文件。样例只用稳定字符串
// （命令 ID、视图名、错误码）。步骤类型见 contract_fixtures.rs 的文件头。

import Foundation
import XCTest
@testable import ErrandCore

final class ContractFixtureTests: XCTestCase {
    func testEveryContractFixtureReplays() throws {
        let dir = try XCTUnwrap(Bundle.module.url(forResource: "Fixtures", withExtension: nil))
        let files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
        XCTAssertFalse(files.isEmpty, "no fixtures in \(dir.path)")

        for file in files {
            let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as! [String: Any]
            try Replayer(name: file.lastPathComponent, fixture: fixture).run()
        }
    }
}

/// 收集回调。UniFFI 可能在任意线程调用，所以用锁保护。
private final class Recorder: ChangeListener, @unchecked Sendable {
    private let lock = NSLock()
    private var changes: [FfiChange] = []

    func onChange(change: FfiChange) {
        lock.withLock { changes.append(change) }
    }

    var count: Int { lock.withLock { changes.count } }

    func since(_ n: Int) -> [FfiChange] {
        lock.withLock { Array(changes[n...]) }
    }
}

private final class Replayer {
    let name: String
    let fixture: [String: Any]
    var aliases: [String: String] = [:]
    /// 模拟的系统待触发预约（C4 的 plan_reminders 步骤）。
    var system: [FfiPendingReminder] = []

    init(name: String, fixture: [String: Any]) {
        self.name = name
        self.fixture = fixture
    }

    func run() throws {
        let clock = fixture["clock"] as! [String: String]
        let core = try ErrandCore.openInMemory(day: clock["day"]!, time: clock["time"]!)
        let recorder = Recorder()
        _ = core.subscribe(listener: recorder)

        for (n, step) in (fixture["steps"] as! [[String: Any]]).enumerated() {
            let at = "\(name) step \(n)"
            let before = recorder.count
            var failed = false
            if let action = step["do"] as? [String: Any] {
                do {
                    let outcome = try perform(action, on: core, at: at)
                    XCTAssertNil(step["expect_error"], "\(at): expected an error, command succeeded")
                    if let alias = step["save_created_as"] as? String {
                        aliases[alias] = try XCTUnwrap(outcome.createdId, "\(at): command created nothing")
                    }
                    if step["expect_no_change"] != nil { XCTAssertTrue(outcome.unchanged, "\(at): expected no change") }
                } catch let FfiError.Failed(code, _, retryable) {
                    failed = true
                    let expected = try XCTUnwrap(step["expect_error"] as? [String: Any], "\(at): unexpected error \(code)")
                    XCTAssertEqual(code, expected["code"] as? String, at)
                    XCTAssertEqual(retryable, expected["retryable"] as? Bool, at)
                }
            } else if let view = step["query"] as? String {
                let rows = try core.query(view: systemView(view))
                let expected = step["expect_rows"] as! [[String: Any]]
                XCTAssertEqual(rows.count, expected.count, "\(at): row count")
                for (got, want) in zip(rows, expected) {
                    XCTAssertEqual(got.id, resolve(want["id"] as! String), at)
                    XCTAssertEqual(got.title, want["title"] as? String, at)
                    XCTAssertEqual(Self.spelling(got.status), want["status"] as? String, at)
                    XCTAssertEqual(got.closedDay, want["closed_day"] as? String, at)
                }
            } else if let key = step["view"] as? String {
                // 「有截止日期」（N17）、「明天」、某一天、「笔记」、「已归档项目」（N34）不是视图键：前者有自己的查询，后几个走列表页。
                let sections = switch key {
                case "deadlines": try core.deadlines()
                case "tomorrow", "notes", "logged_projects": try core.listPage(key: pageKey(key), tags: [], hideLater: false).sections
                case _ where key.hasPrefix("day:"): try core.listPage(key: pageKey(key), tags: [], hideLater: false).sections
                default: try core.view(key: viewKey(resolve(key)))
                }
                if let filter = step["expect_rows_where"] as? [String: Any] {
                    try checkDates(sections, filter, step, at)
                } else {
                    checkSections(sections, step["expect_sections"] as! [[String: Any]], at)
                }
            } else if let input = step["reschedule_question"] as? [String: Any] {
                let q = try core.rescheduleQuestion(ids: strings(input["ids"]), to: rescheduleTo(input))
                if let want = step["expect_question"] as? [String: String] {
                    let got = q.map { ["template_id": $0.templateId, "title": $0.title, "from": $0.from, "to": $0.to,
                                       "occurrence_after": $0.occurrenceAfter] }
                    XCTAssertEqual(got, want.mapValues(resolve), "\(at): question")
                } else {
                    XCTAssertNil(q, "\(at): question")
                }
            } else if let id = step["item"] as? String {
                let got = Self.json(try core.item(id: resolve(id)))
                for (field, want) in step["expect_item"] as! [String: Any] {
                    let want = (want as? String).map(resolve) ?? want
                    XCTAssertTrue(same(got[field] ?? NSNull(), want), "\(at): item \(field) = \(String(describing: got[field])), expected \(want)")
                }
            } else if let want = step["expect_history"] as? [String: Any] {
                let h = core.history()
                XCTAssertEqual(h.canUndo, want["can_undo"] as? Bool, at)
                XCTAssertEqual(h.canRedo, want["can_redo"] as? Bool, at)
                XCTAssertEqual(h.undoLabel, want["undo_label"] as? String, at)
                XCTAssertEqual(h.redoLabel, want["redo_label"] as? String, at)
            } else if let want = step["sidebar"] as? [String: Any] {
                let sidebar = try core.sidebar()
                for (field, value) in want {
                    let got = field == "today_due" ? sidebar.todayDue : field == "inbox_due" ? sidebar.inboxDue : sidebar.counts.first { $0.view == field }?.count ?? 0
                    XCTAssertEqual(got, (value as? NSNumber)?.uint64Value, "\(at): sidebar \(field)")
                }
            } else if let list = step["open_children"] as? [String: Any] {
                let got = try core.openChildren(ids: strings(list["ids"]))
                XCTAssertEqual(got, (step["expect"] as? NSNumber)?.uint64Value, "\(at): open_children")
            } else if let input = step["plan_reminders"] as? [String: Any] {
                let plan = try core.planReminders(now: input["now"] as! String, zone: FfiTimeZone(offsetMinutes: 0, transitions: []),
                                                  capacity: (input["capacity"] as! NSNumber).uint64Value, pending: system)
                try checkPlan(plan, step, at)
                handToSystem(plan, accept: (input["accept"] as? NSNumber)?.intValue ?? .max)
            } else if let input = step["date_candidates"] as? [String: Any] {
                let list = try core.parseDateCandidates(text: input["text"] as! String, mode: try candidateMode(input["mode"] as! String),
                                                        dayFirst: input["day_first"] as? Bool ?? false)
                checkCandidates(list.map(Self.json), step, at)
            } else if let windows = step["save_window_layout"] as? [[String: Any]] {
                try core.saveWindowLayout(windows: windows.map { w in
                    func f(_ k: String) -> Double { (w[k] as! NSNumber).doubleValue }
                    return FfiWindowState(view: resolve(w["view"] as! String), x: f("x"), y: f("y"), width: f("width"),
                                          height: f("height"), screen: w["screen"] as? String,
                                          sidebarHidden: w["sidebar_hidden"] as! Bool, sidebarWidth: f("sidebar_width"))
                })
            } else if step["window_layout"] != nil {
                let got = try core.windowLayout()
                let want = step["expect_windows"] as! [[String: Any]]
                XCTAssertEqual(got.count, want.count, "\(at): windows \(got.map(\.view))")
                for (i, (g, w)) in zip(got, want).enumerated() {
                    let json: [String: Any] = [
                        "view": g.view, "x": g.x, "y": g.y, "width": g.width, "height": g.height,
                        "screen": g.screen ?? NSNull(), "sidebar_hidden": g.sidebarHidden, "sidebar_width": g.sidebarWidth,
                    ]
                    for (field, value) in w {
                        let ok = if let n = value as? NSNumber, let d = json[field] as? Double { n.doubleValue == d }
                            else { same(json[field], value) }
                        XCTAssertTrue(ok, "\(at): window \(i) \(field) = \(String(describing: json[field])), expected \(value)")
                    }
                }
            } else if let on = step["set_group_today"] as? Bool {
                try core.setGroupToday(on: on)
            } else if let want = step["sidebar_order"] as? [String] {
                let sidebar = try core.sidebar()
                func projects(_ area: String?) -> [String] { sidebar.projects.filter { $0.areaId == area }.map(\.id) }
                var got = projects(nil)
                for a in sidebar.areas { got += [a.id] + projects(a.id) }
                XCTAssertEqual(got, want.map(resolve), "\(at): sidebar order")
            } else if let area = step["sidebar_area"] as? String {
                let got = try core.sidebar().areas.first { $0.id == resolve(area) }?.tagIds
                XCTAssertEqual(got, strings(step["expect_tag_ids"]), "\(at): area tags")
            } else if let input = step["list_page"] as? [String: Any] {
                // N44：`ids` 是特殊列表的成员（按给定顺序）；`tags` 是几个标签的交集，`tag` 是一个。
                let key: FfiPageKey
                if let ids = input["ids"] as? [String] {
                    key = .items(ids: ids.map(resolve))
                } else {
                    key = try pageKey(resolve(input["key"] as! String))
                }
                let tags = (input["tags"] as? [String])?.map(resolve) ?? (input["tag"] as? String).map { [resolve($0)] } ?? []
                let page = try core.listPage(key: key, tags: tags, hideLater: false)
                if let want = step["expect_titles"] as? [String] {
                    XCTAssertEqual(page.sections.flatMap(\.rows).map(\.title), want, "\(at): page rows")
                }
                if step["expect_tags"] != nil { XCTAssertEqual(page.tags, strings(step["expect_tags"]), "\(at): page tags") }
            } else if let mode = step["set_log_mode"] as? String {
                try core.setLogMode(mode: try logMode(mode))
            } else if let day = step["set_today"] as? String {
                try core.setToday(day: day)
            } else if let event = step["system_event"] as? String {
                let report = try core.notifySystemEvent(event: try systemEvent(event))
                let got: [String: Any] = [
                    "day_changed": report.dayChanged, "previous_day": report.previousDay ?? NSNull(),
                    "today": report.today, "archived": report.archived,
                    "generated": report.generated, "generated_count": report.generated.count,
                ]
                for (field, want) in step["expect_report"] as? [String: Any] ?? [:] {
                    XCTAssertTrue(same(got[field], want), "\(at): report \(field) \(String(describing: got[field])), expected \(want)")
                }
            } else if let input = step["find"] as? [String: Any] {
                let got = try core.findItems(query: try findQuery(input))
                XCTAssertEqual(got, strings(step["expect_ids"]), "\(at): find")
            } else {
                XCTFail("\(at): unknown step")
            }
            checkChanges(step, recorder.since(before), failed: failed, at)
        }
    }

    /// 模拟的系统：先取消、再按同一标识符更新、再补；新增超过 `accept` 的被拒（权限被拒时为 0）。
    private func handToSystem(_ plan: FfiReminderPlan, accept: Int) {
        system.removeAll { plan.remove.contains($0.key) }
        for e in plan.update {
            if let i = system.firstIndex(where: { $0.key == e.key }) {
                system[i] = FfiPendingReminder(key: e.key, fire: e.fire, title: e.title)
            }
        }
        for e in plan.add.prefix(accept) { system.append(FfiPendingReminder(key: e.key, fire: e.fire, title: e.title)) }
    }

    private func checkPlan(_ plan: FfiReminderPlan, _ step: [String: Any], _ at: String) throws {
        func opt(_ s: String?) -> Any { s ?? NSNull() }
        let got: [String: Any] = [
            "remove": plan.remove, "desired_count": Int(plan.desiredCount), "covered": Int(plan.covered),
            "uncovered_count": Int(plan.uncoveredCount), "earliest_uncovered": opt(plan.earliestUncovered),
            "beyond_capacity": Int(plan.beyondCapacity), "earliest_beyond_capacity": opt(plan.earliestBeyondCapacity),
            "missed_count": Int(plan.missedCount), "earliest_missed": opt(plan.earliestMissed),
        ]
        for (field, want) in step["expect_plan"] as! [String: Any] {
            switch field {
            case "add", "update":
                let entries = field == "add" ? plan.add : plan.update
                let want = want as! [[String: Any]]
                XCTAssertEqual(entries.count, want.count, "\(at): plan \(field) \(entries.map(\.key))")
                for (i, (e, w)) in zip(entries, want).enumerated() {
                    let json: [String: Any] = [
                        "key": e.key, "item_id": opt(e.itemId), "template_id": opt(e.templateId), "rule_id": opt(e.ruleId),
                        "occurrence_date": opt(e.occurrenceDate), "title": e.title, "fire": e.fire, "fire_utc": e.fireUtc,
                    ]
                    for (k, v) in w {
                        XCTAssertTrue(same(json[k], v), "\(at): plan \(field)[\(i)].\(k) = \(String(describing: json[k])), expected \(v)")
                    }
                }
            case "beyond_capacity_at_least":
                XCTAssertGreaterThanOrEqual(Int(plan.beyondCapacity), (want as! NSNumber).intValue, at)
            default:
                XCTAssertTrue(same(got[field], want), "\(at): plan \(field) = \(String(describing: got[field])), expected \(want)")
            }
        }
        for (name, e) in zip(step["save_added_keys_as"] as? [String] ?? [], plan.add) { aliases[name] = e.key }
    }

    /// 失败的命令不广播；`expect_change` 恰好一次；`expect_no_change` 一次都没有。
    private func checkChanges(_ step: [String: Any], _ got: [FfiChange], failed: Bool, _ at: String) {
        if failed || step["expect_no_change"] != nil {
            XCTAssertEqual(got.count, 0, "\(at): unexpected change notification")
            return
        }
        guard let expected = step["expect_change"] as? [String: Any] else { return }
        guard got.count == 1, let change = got.first else {
            XCTFail("\(at): \(got.count) change notifications, expected 1")
            return
        }
        if let revision = expected["revision"] as? NSNumber {
            XCTAssertEqual(change.revision, revision.uint64Value, at)
        }
        if expected["ids"] != nil { XCTAssertEqual(change.ids, strings(expected["ids"]), "\(at): ids") }
        // N59：views/lists 类型化了，样例仍是字符串基：投影回原来的拼写再比（derived 是新字段，样例里没有）。
        XCTAssertEqual(change.views.map(Self.spelling), strings(expected["views"]), "\(at): views")
        if expected["lists"] != nil {
            XCTAssertEqual(change.lists.map(Self.spelling), strings(expected["lists"]), "\(at): lists")
        }
    }

    private func checkSections(_ sections: [FfiSection], _ expected: [[String: Any]], _ at: String) {
        XCTAssertEqual(sections.count, expected.count, "\(at): section count")
        for (i, (section, want)) in zip(sections, expected).enumerated() {
            let flat = Self.flat(section.kind)
            XCTAssertEqual(flat.kind, want["kind"] as? String, "\(at): section \(i) kind")
            XCTAssertEqual(flat.date, want["date"] as? String, "\(at): section \(i) date")
            // F1：领域、项目分组带 container_id / container_title。
            if let id = want["container_id"] as? String { XCTAssertEqual(flat.containerId, resolve(id), "\(at): section \(i) container_id") }
            if let title = want["container_title"] as? String { XCTAssertEqual(flat.containerTitle, title, "\(at): section \(i) container_title") }
            if let evening = want["container_evening"] as? Bool { XCTAssertEqual(flat.containerEvening, evening, "\(at): section \(i) container_evening") }
            let rows = want["rows"] as! [[String: Any]]
            XCTAssertEqual(section.rows.count, rows.count, "\(at): section \(i) rows \(section.rows.map(\.id))")
            for (row, fields) in zip(section.rows, rows) {
                let got = Self.json(row)
                for (field, value) in fields {
                    let value = (value as? String).map(resolve) ?? value
                    XCTAssertTrue(same(got[field] ?? NSNull(), value), "\(at): row \(row.id) \(field) = \(String(describing: got[field])), expected \(value)")
                }
            }
        }
    }

    /// 按字段筛出的行，按显示顺序比较开始日；可把第一行的 ID 存成别名。
    private func checkDates(_ sections: [FfiSection], _ filter: [String: Any], _ step: [String: Any], _ at: String) throws {
        let rows = sections.flatMap(\.rows).filter { row in
            let got = Self.json(row)
            return filter.allSatisfy { same(got[$0.key] ?? NSNull(), $0.value) }
        }
        let want = (step["expect_dates"] as? [String]) ?? []
        XCTAssertEqual(rows.map { $0.startDate ?? "" }, want, "\(at): rows where \(filter)")
        if let alias = step["save_first_id_as"] as? String {
            aliases[alias] = try XCTUnwrap(rows.first?.id, "\(at): no row to save")
        }
    }

    /// 行字段的名字与 FfiItemRow / 样例一致。
    private static func json(_ r: FfiItemRow) -> [String: Any] {
        func opt(_ s: String?) -> Any { s ?? NSNull() }
        return [
            "id": r.id, "kind": spelling(r.kind), "title": r.title, "notes": r.notes, "status": spelling(r.status),
            "start_bucket": spelling(r.startBucket), "start_date": opt(r.startDate), "evening": r.evening,
            "deadline": opt(r.deadline), "reminder_time": opt(r.reminderTime), "area_id": opt(r.areaId), "project_id": opt(r.projectId),
            "heading_id": opt(r.headingId), "container_title": opt(r.containerTitle),
            "closed_day": opt(r.closedDay), "logged": r.logged, "trashed": r.trashed,
            "in_today": r.inToday, "overdue": r.overdue,
            "repeat_kind": r.repeatKind.map { spelling($0) } ?? NSNull(), "repeat_rule_id": opt(r.repeatRuleId),
            "repeat_template_id": opt(r.repeatTemplateId), "occurrence_date": opt(r.occurrenceDate),
            "tag_ids": r.tagIds, "inherited_tag_ids": r.inheritedTagIds,
            "checklist_done": r.checklistDone, "checklist_total": r.checklistTotal,
        ]
    }

    /// I3：候选的字段，和 Rust 重放器的 candidate_json 一致。
    private static func json(_ c: FfiDateCandidate) -> [String: Any] {
        let (when, day) = flat(c.when)
        let (label, _, _) = flat(c.label)
        return ["when": when, "day": day ?? NSNull(), "time": c.time ?? NSNull(), "label": label,
                "text": c.text, "time_ignored": c.timeIgnored]
    }

    /// `expect` 逐个比较（个数相同），`expect_first` 只比较第一个列出的字段。
    private func checkCandidates(_ got: [[String: Any]], _ step: [String: Any], _ at: String) {
        func matches(_ want: [String: Any], _ got: [String: Any]) -> Bool {
            want.allSatisfy { same(got[$0.key], $0.value) }
        }
        if let want = step["expect"] as? [[String: Any]] {
            XCTAssertTrue(want.count == got.count && zip(want, got).allSatisfy(matches),
                          "\(at): candidates \(got), expected \(want)")
        }
        if let want = step["expect_first"] as? [String: Any] {
            XCTAssertTrue(got.first.map { matches(want, $0) } ?? false, "\(at): first candidate \(String(describing: got.first)), expected \(want)")
        }
    }

    private func same(_ got: Any?, _ want: Any) -> Bool {
        switch (got, want) {
        case (nil, is NSNull), (is NSNull, is NSNull): true
        case let (g as String, w as String): g == resolve(w)
        case let (g as Bool, w as Bool): g == w
        case let (g as Bool, w as NSNumber): g == w.boolValue
        case let (g as [String], w as [Any]): g == strings(w)
        case let (g as Int, w as NSNumber): g == w.intValue
        case let (g as UInt64, w as NSNumber): g == w.uint64Value
        default: false
        }
    }

    /// 按稳定命令 ID 分派到 `execute`。
    private func perform(_ a: [String: Any], on core: ErrandCore, at: String) throws -> FfiOutcome {
        func text(_ key: String) -> String { (a[key] as? String).map(resolve) ?? "" }
        func opt(_ key: String) -> String? { (a[key] as? String).map(resolve) }
        let ids = strings(a["ids"])
        let command: FfiCommand
        let entryKeys = ["parse_title", "when", "deadline", "list", "ignored", "tags"]
        switch a["command"] as! String {
        case "todo.create" where entryKeys.contains { a[$0] != nil }:
            // C2：带自然语言或外部入口字段的新建走 QuickEntry。
            command = .quickEntry(title: text("title"), notes: text("notes"), when: opt("when"), deadline: opt("deadline"),
                                  list: opt("list"), parseTitle: a["parse_title"] as? Bool ?? false,
                                  ignored: (a["ignored"] as? [String]) ?? [], tags: strings(a["tags"]), newTags: [], checklist: [])
        case "todo.create":
            // A0：没有目标时走收件箱新建。
            guard let target = opt("target") else {
                let id = try core.createTodo(title: text("title"))
                return FfiOutcome(createdId: id, unchanged: false,
                                  change: FfiChange(revision: 0, ids: [id], views: [], lists: [], derived: []))
            }
            command = .create(title: text("title"), notes: text("notes"), target: try createTarget(target), after: opt("after"))
        case "note.create": command = .createNote(title: text("title"), notes: text("notes"), target: try createTarget(text("target")), after: opt("after"))
        case "project.create" where a["ids"] != nil: command = .createProjectWith(title: text("title"), ids: ids)
        case "project.create": command = .createProject(title: text("title"), notes: text("notes"), area: opt("area"))
        case "todo.complete" where a.keys.contains("remaining"), "todo.cancel" where a.keys.contains("remaining"):
            // 带剩余子项处理的关闭（requirements §2.3 末尾）；`remaining` 为 null 表示没选。
            let status = a["command"] as! String == "todo.cancel" ? "canceled" : "completed"
            command = .close(ids: ids, status: try itemStatus(status), remaining: try remaining(a["remaining"] as? String))
        case "todo.complete": command = .complete(ids: ids)
        case "todo.cancel": command = .cancel(ids: ids)
        case "checklist.add": command = .addChecklist(item: text("item"), after: opt("after"), titles: a["titles"] as! [String])
        case "checklist.toggle": command = .toggleChecklist(id: text("id"))
        case "tag.create" where a["ids"] != nil: command = .createTagOn(title: text("title"), ids: ids)
        case "tag.create": command = .createTag(title: text("title"), parent: opt("parent"))
        case "tags.edit": command = .setTags(ids: ids, add: strings(a["add"]), remove: strings(a["remove"]))
        case "todo.reopen": command = .reopen(ids: ids)
        case "reminder.set": command = .setReminder(ids: ids, time: text("time"))
        case "reminder.clear": command = .clearReminder(ids: ids)
        case "repeat.materialise": command = .materialiseOccurrence(id: text("id"), date: text("date"))
        case "repeat.reschedule": command = .rescheduleRule(ids: ids, to: try rescheduleTo(a))
        case "when.next_day": command = .shiftWhen(ids: ids, step: .nextDay)
        case "when.today": command = .setWhen(ids: ids, when: .today)
        case "when.evening": command = .setWhen(ids: ids, when: .evening)
        case "when.anytime": command = .setWhen(ids: ids, when: .anytime)
        case "when.someday": command = .setWhen(ids: ids, when: .someday)
        case "area.create": command = .createArea(title: text("title"))
        case "heading.move": command = .moveHeading(id: text("id"), project: text("project"))
        case "area.rename": command = .renameArea(id: text("id"), title: text("title"))
        case "area.delete": command = .deleteArea(id: text("id"))
        case "area.reorder": command = .reorderArea(id: text("id"), after: opt("after"), before: opt("before"))
        case "project.reorder":
            command = .reorderProject(id: text("id"), area: opt("area"), after: opt("after"), before: opt("before"))
        case "project.duplicate": command = .duplicateProject(id: text("id"))
        case "todo.convert": command = .convertTodo(ids: ids)
        case "todo.convert_to_note": command = .convertToNote(ids: ids)
        case "note.convert_to_todo": command = .convertToTodo(ids: ids)
        case "todo.duplicate": command = .duplicate(ids: ids)
        case "todo.delete_forever": command = .deleteForever(ids: ids)
        case "todo.set_completion_date":
            command = .setCompletionDate(ids: ids, at: (a["at"] as! NSNumber).int64Value, day: text("day"))
        case "todo.set_creation_date":
            command = .setCreationDate(ids: ids, at: (a["at"] as! NSNumber).int64Value)
        case "heading.create": command = .createHeading(project: text("project"), title: text("title"))
        case "todo.reorder": command = .reorder(ids: ids, list: try orderList(text("list")), after: opt("after"), before: opt("before"))
        case "todo.delete": command = .delete(ids: ids)
        case "todo.restore": command = .restore(ids: ids, to: try opt("to").map(listTarget))
        case "todo.log_completed": command = .logCompleted
        case "when.set":
            guard let day = opt("date") else { throw unknown("when.set date", "nil") }
            command = .setWhen(ids: ids, when: .on(date: day))
        case "repeat.set", "repeat.edit":
            let spec = FfiRepeatSpec(mode: try repeatMode(text("mode")), rrule: text("rrule"), anchor: opt("anchor"),
                                     leadDays: (a["lead_days"] as? NSNumber)?.int64Value, reminderTime: opt("reminder_time"))
            command = a["command"] as? String == "repeat.set" ? .setRepeat(id: text("id"), spec: spec) : .editRepeat(id: text("id"), spec: spec)
        case "repeat.pause": command = .pauseRepeat(ids: ids)
        case "repeat.resume": command = .resumeRepeat(ids: ids, next: opt("next"))
        case "repeat.stop": command = .stopRepeat(ids: ids)
        case "repeat.create_next": command = .createNextOccurrence(id: text("id"))
        case "repeat.skip": command = .skipOccurrence(id: text("id"), date: text("date"))
        case "repeat.complete_occurrence": command = .completeOccurrence(id: text("id"), date: text("date"))
        case "when.jump_start": command = .jumpStart(ids: ids, text: text("text"))
        case "edit.paste": command = .createTodos(text: text("text"), target: try createTarget(text("target")), after: opt("after"))
        case "edit.undo": command = .undo
        case "edit.redo": command = .redo
        case let other:
            XCTFail("\(at): unknown command id `\(other)`")
            throw FfiError.Failed(code: "unknown_command", message: other, retryable: false)
        }
        XCTAssertEqual(try commandId(command: command), a["command"] as? String, "\(at): command id")
        return try core.execute(command: command, expected: [])
    }

    /// N27：改到哪一天，`date`、`text`、`step` 或 `when`。
    private func rescheduleTo(_ a: [String: Any]) throws -> FfiRescheduleTo {
        if let day = a["date"] as? String { return .when(when: .on(date: day)) }
        if let text = a["text"] as? String { return .text(text: text) }
        if let step = a["step"] as? String { return .step(step: try dayStep(step)) }
        return .when(when: try whenInput(a["when"] as? String ?? "", nil))
    }


    // MARK: 字符串 → 类型化入参（N57）
    // JSON fixture 保持字符串基不动；映射只在这一层。认不出的值直接让测试失败，
    // 不静默兜底：fixture 里出现新写法必须在这里补一条，否则这条测试红。

    private func unknown(_ what: String, _ value: String) -> Error {
        XCTFail("\(name): unknown \(what) `\(value)`")
        return FfiError.Failed(code: "unknown_fixture_value", message: "\(what): \(value)", retryable: false)
    }

    private func createTarget(_ s: String) throws -> FfiCreateTarget {
        switch s {
        case "inbox": return .inbox
        case "today": return .today
        case "evening": return .evening
        case "upcoming": return .upcoming
        case "anytime": return .anytime
        case "someday": return .someday
        default:
            if s.hasPrefix("day:") { return .on(date: String(s.dropFirst(4))) }
            switch try container(s) {
            case .area(let id): return .area(id: id)
            case .project(let id): return .project(id: id)
            case .heading(let id): return .heading(id: id)
            }
        }
    }

    private func listTarget(_ s: String) throws -> FfiListTarget {
        switch s {
        case "inbox": return .inbox
        case "no_list": return .noList
        default:
            switch try container(s) {
            case .area(let id): return .area(id: id)
            case .project(let id): return .project(id: id)
            case .heading(let id): return .heading(id: id)
            }
        }
    }

    private func orderList(_ s: String) throws -> FfiOrderList {
        switch s {
        case "today": return .today
        case "evening": return .evening
        case "inbox": return .inbox
        case "anytime": return .anytime
        case "someday": return .someday
        default:
            if s.hasPrefix("day:") { return .on(date: String(s.dropFirst(4))) }
            // 随时、某天里的一个分组（F1）：`anytime:none`、`someday:project:<id>`。
            for (prefix, anytime) in [("anytime:", true), ("someday:", false)] where s.hasPrefix(prefix) {
                let rest = String(s.dropFirst(prefix.count))
                let group: FfiListKey? = rest == "none" ? nil : try listKey(rest)
                return anytime ? .anytimeGroup(group: group) : .somedayGroup(group: group)
            }
            switch try container(s) {
            case .area(let id): return .area(id: id)
            case .project(let id): return .project(id: id)
            case .heading(let id): return .heading(id: id)
            }
        }
    }

    // MARK: 视图键（N60）
    // 样例 JSON 保持字符串基不动，字符串 → 类型化键的映射只在这一层。
    // 认不出的写法直接抛（测试红），不静默兜底：样例里出现新写法必须在这里补一条。

    private func systemView(_ s: String) throws -> FfiView {
        switch s {
        case "inbox": return .inbox
        case "today": return .today
        case "upcoming": return .upcoming
        case "anytime": return .anytime
        case "someday": return .someday
        case "logbook": return .logbook
        case "trash": return .trash
        default: throw unknown("view", s)
        }
    }

    private func listKey(_ s: String) throws -> FfiListKey {
        switch try container(s) {
        case .area(let id): return .area(id: id)
        case .project(let id): return .project(id: id)
        case .heading(let id): return .heading(id: id)
        }
    }

    private func viewKey(_ s: String) throws -> FfiViewKey {
        // 先按拼写分流，不用 `try? systemView`：`unknown()` 会当场 XCTFail，
        // 容器键走那条路会留下一条假失败（吞掉 error 也吞不掉已经记下的失败）。
        switch s {
        case "inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash":
            return .system(view: try systemView(s))
        default:
            return .list(key: try listKey(s))
        }
    }

    private func pageKey(_ s: String) throws -> FfiPageKey {
        if s.hasPrefix("tag:") {
            let id = String(s.dropFirst(4))
            guard !id.isEmpty else { throw unknown("view", s) }
            return .tag(id: id)
        }
        switch s {
        case "deadlines": return .deadlines
        case "tomorrow": return .tomorrow
        case "notes": return .notes
        case "logged_projects": return .loggedProjects
        default: break
        }
        if s.hasPrefix("day:") { return .on(date: String(s.dropFirst(4))) }
        if s.hasPrefix("items:") {
            return .items(ids: s.dropFirst(6).split(separator: ",").map(String.init).filter { !$0.isEmpty })
        }
        return .view(key: try viewKey(s))
    }

    /// `area:<id>` / `project:<id>` / `heading:<id>`：三个封闭变体，映射到各入参枚举时 switch 穷尽。
    private enum Container {
        case area(String), project(String), heading(String)
    }

    private func container(_ s: String) throws -> Container {
        let parts = s.split(separator: ":", maxSplits: 1).map(String.init)
        guard parts.count == 2, !parts[1].isEmpty else { throw unknown("container key", s) }
        switch parts[0] {
        case "area": return .area(parts[1])
        case "project": return .project(parts[1])
        case "heading": return .heading(parts[1])
        default: throw unknown("container key", s)
        }
    }

    private func whenInput(_ when: String, _ date: String?) throws -> FfiWhenInput {
        switch (when, date) {
        case ("today", _): return .today
        case ("evening", _): return .evening
        case ("anytime", _): return .anytime
        case ("someday", _): return .someday
        case ("on", let day?): return .on(date: day)
        default: throw unknown("when", when)
        }
    }

    private func dayStep(_ s: String) throws -> FfiDayStep {
        switch s {
        case "next_day": return .nextDay
        case "prev_day": return .prevDay
        case "next_week": return .nextWeek
        case "prev_week": return .prevWeek
        default: throw unknown("day step", s)
        }
    }

    private func itemStatus(_ s: String) throws -> FfiItemStatus {
        switch s {
        case "open": return .open
        case "completed": return .completed
        case "canceled": return .canceled
        default: throw unknown("item status", s)
        }
    }

    private func remaining(_ s: String?) throws -> FfiRemaining? {
        guard let s else { return nil }
        switch s {
        case "complete_all": return .completeAll
        case "cancel_all": return .cancelAll
        default: throw unknown("remaining choice", s)
        }
    }

    private func repeatMode(_ s: String) throws -> FfiRepeatMode {
        switch s {
        case "schedule": return .schedule
        case "after_completion": return .afterCompletion
        default: throw unknown("repeat mode", s)
        }
    }

    private func candidateMode(_ s: String) throws -> FfiCandidateMode {
        switch s {
        case "when": return .when
        case "deadline": return .deadline
        default: throw unknown("candidate mode", s)
        }
    }

    private func logMode(_ s: String) throws -> FfiLogMode {
        switch s {
        case "immediate": return .immediate
        case "next_day": return .nextDay
        case "manual": return .manual
        default: throw unknown("log mode", s)
        }
    }

    private func systemEvent(_ s: String) throws -> FfiSystemEvent {
        switch s {
        case "launch": return .launch
        case "tick": return .tick
        case "wake": return .wake
        case "time_zone_changed": return .timeZoneChanged
        default: throw unknown("system event", s)
        }
    }

    /// N43 的 Find Items：字段同 `FfiFindQuery`，`*_from` / `*_to` 是区间两端。
    /// N58：四个筛选在绑定上是枚举，样例仍是字符串，映射只在这里（认不出的写法直接抛）。
    private func findQuery(_ a: [String: Any]) throws -> FfiFindQuery {
        func opt(_ key: String) -> String? { (a[key] as? String).map(resolve) }
        func stamp(_ key: String) -> Int64? { (a[key] as? NSNumber)?.int64Value }
        return FfiFindQuery(
            kind: try opt("kind").map(findKind), title: opt("title"), notes: opt("notes"), parentId: opt("parent_id"),
            isInbox: a["is_inbox"] as? Bool, start: try opt("start").map(findStart), startDate: opt("start_date"),
            evening: a["evening"] as? Bool, reminderFrom: opt("reminder_from"), reminderTo: opt("reminder_to"),
            deadline: opt("deadline"), tag: opt("tag"), allMatchingTags: opt("all_matching_tags"),
            status: try opt("status").map(itemStatus), completionFrom: stamp("completion_from"), completionTo: stamp("completion_to"),
            isLogged: a["is_logged"] as? Bool, creationFrom: stamp("creation_from"), creationTo: stamp("creation_to"),
            modificationFrom: stamp("modification_from"), modificationTo: stamp("modification_to"),
            id: opt("id"), sort: try opt("sort").map(findSort), limit: (a["limit"] as? NSNumber)?.uint32Value ?? 500)
    }

    // MARK: 字符串 ↔ 枚举（N58）：样例保持字符串基，映射只在这一层。

    private func findKind(_ s: String) throws -> FfiFindKind {
        switch s {
        case "todo": return .todo
        case "heading": return .heading
        case "project": return .project
        case "area": return .area
        default: throw unknown("find kind", s)
        }
    }

    private func findStart(_ s: String) throws -> FfiFindStart {
        switch s {
        case "on_date": return .onDate
        case "anytime": return .anytime
        case "someday": return .someday
        default: throw unknown("find start", s)
        }
    }

    private func findSort(_ s: String) throws -> FfiFindSort {
        switch s {
        case "title": return .title
        case "start": return .start
        case "reminder": return .reminder
        case "deadline": return .deadline
        case "completion": return .completion
        case "creation": return .creation
        case "modification": return .modification
        case "random": return .random
        default: throw unknown("find sort", s)
        }
    }

    /// 输出枚举回到样例的字符串写法：穷尽 switch，绑定加变体这里就编译报错。
    private static func spelling(_ k: FfiItemKind) -> String {
        switch k {
        case .todo: return "todo"
        case .project: return "project"
        case .note: return "note"
        }
    }

    private static func spelling(_ s: FfiItemStatus) -> String {
        switch s {
        case .open: return "open"
        case .completed: return "completed"
        case .canceled: return "canceled"
        }
    }

    private static func spelling(_ s: FfiStatus) -> String {
        switch s {
        case .open: return "open"
        case .completed: return "completed"
        }
    }

    private static func spelling(_ b: FfiStartBucket) -> String {
        switch b {
        case .inbox: return "inbox"
        case .anytime: return "anytime"
        case .someday: return "someday"
        case .dated: return "dated"
        }
    }

    /// N58 3b：分组种类回到样例的扁平字段（穷尽 switch，绑定加变体这里就编译报错）。
    private static func flat(_ k: FfiSectionKind)
        -> (kind: String, date: String?, headingId: String?, headingTitle: String?,
            containerId: String?, containerTitle: String?, containerEvening: Bool) {
        switch k {
        case .plain: return ("plain", nil, nil, nil, nil, nil, false)
        case .evening: return ("evening", nil, nil, nil, nil, nil, false)
        case .day(let d): return ("day", d, nil, nil, nil, nil, false)
        case .month(let d): return ("month", d, nil, nil, nil, nil, false)
        case .closedOn(let d): return ("closed_on", d, nil, nil, nil, nil, false)
        case .heading(let id, let title): return ("heading", nil, id, title, nil, nil, false)
        case .paused: return ("paused", nil, nil, nil, nil, nil, false)
        case .later(let area): return ("later", nil, nil, nil, area, nil, false)
        case .logged: return ("logged", nil, nil, nil, nil, nil, false)
        case .activeProjects: return ("active_projects", nil, nil, nil, nil, nil, false)
        case .upcoming: return ("upcoming", nil, nil, nil, nil, nil, false)
        case .someday: return ("someday", nil, nil, nil, nil, nil, false)
        case .overdue: return ("overdue", nil, nil, nil, nil, nil, false)
        case .year(let d): return ("year", d, nil, nil, nil, nil, false)
        case .container(let kind, let id, let title, let isEvening):
            return (spelling(kind), nil, nil, nil, id, title, isEvening)
        }
    }

    /// N58 3b：When / 建议行写法回到样例的扁平字段。
    private static func flat(_ w: FfiParsedWhen) -> (when: String, day: String?) {
        switch w {
        case .on(let date): return ("on", date)
        case .evening: return ("evening", nil)
        case .someday: return ("someday", nil)
        case .anytime: return ("anytime", nil)
        }
    }

    private static func flat(_ l: FfiCandidateLabel) -> (label: String, count: Int64?, unit: String?) {
        switch l {
        case .today: return ("today", nil, nil)
        case .tomorrow: return ("tomorrow", nil, nil)
        case .evening: return ("evening", nil, nil)
        case .someday: return ("someday", nil, nil)
        case .anytime: return ("anytime", nil, nil)
        case .date: return ("date", nil, nil)
        case .offset(let count, let unit): return ("offset", count, spelling(unit))
        }
    }

    private static func spelling(_ u: FfiOffsetUnit) -> String {
        switch u {
        case .day: return "day"
        case .week: return "week"
        case .month: return "month"
        case .year: return "year"
        }
    }

    /// N59：变更通知的视图键回到样例的字符串（穷尽 switch，绑定加变体这里就编译报错）。
    private static func spelling(_ v: FfiView) -> String {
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

    private static func spelling(_ l: FfiListKey) -> String {
        switch l {
        case .area(let id): return "area:\(id)"
        case .project(let id): return "project:\(id)"
        case .heading(let id): return "heading:\(id)"
        }
    }

    private static func spelling(_ k: FfiContainerKind) -> String {
        switch k {
        case .area: return "area"
        case .project: return "project"
        }
    }

    private static func spelling(_ k: FfiRepeatKind) -> String {
        switch k {
        case .template: return "template"
        case .copy: return "copy"
        case .forecast: return "forecast"
        }
    }

    private func strings(_ tokens: Any?) -> [String] {
        ((tokens as? [Any]) ?? []).map { resolve($0 as! String) }
    }

    /// `$a` 换成保存的 ID；`project:$p` 这类键里的别名也换。
    private func resolve(_ token: String) -> String {
        if let range = token.range(of: ":$"), let id = aliases[String(token[range.upperBound...])] {
            return token[..<range.lowerBound] + ":" + id
        }
        if token.hasPrefix("$"), let id = aliases[String(token.dropFirst())] { return id }
        return token
    }
}
