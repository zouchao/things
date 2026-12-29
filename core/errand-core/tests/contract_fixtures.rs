//! 重放 `core/fixtures/contract/*.json`。样例只用稳定字符串（命令 ID、视图名、错误码），
//! 所以 Swift / C# 绑定可以写同样的重放器、读同一批文件。
//!
//! 步骤类型：
//! - `do`：执行一条命令（字段见 `build_command`），可带 `save_created_as`、`expect_error`、
//!   `expect_change`（`revision`、`ids`、`lists` 可省略）、`expect_no_change`。
//!   `todo.create` 带 `parse_title` / `when` / `deadline` / `list` / `ignored` / `tags` 时是快速添加（QuickEntry）；
//!   `when.jump_start` 带 `ids` 和 `text`；`edit.paste` 带 `text`、`target`、可选的 `after`。
//! - `query`：A0 的扁平查询，`expect_rows` 逐行比较四个字段。
//! - `view`：带分组的查询，`expect_sections` 比较分组的 kind/date 与行数，行里只比较列出的字段。
//!   或者用 `expect_rows_where`（字段 → 值）筛出行，`expect_dates` 按显示顺序比较它们的开始日，
//!   `save_first_id_as` 把第一行的 ID 存成别名（C1）。
//! - `item`：一行的当前值，`expect_item` 只比较列出的字段（字段名同 `view`）。
//! - `expect_history`：撤销/重做菜单状态。
//! - `set_log_mode`、`set_today`：设置入日志模式、把时钟改到另一天。
//! - `system_event`：DayClock 事件，可带 `expect_report`、`expect_change`、`expect_no_change`。
//!   `expect_report` 可比较 `generated`（ID 列表）或 `generated_count`（个数）。
//! - `sidebar`（H2）：侧边栏快照，部分比较；键是系统视图名（未完成数）、`today_due` 或 `inbox_due`。
//! - `date_candidates`（I3）：When / 截止日输入框的候选，`text`、`mode`（`when` / `deadline`）、`day_first`。
//!   `expect` 逐个比较 `when` / `day` / `time` / `label`（个数也要相同）；`expect_first` 只比较第一个列出的字段
//!   （另可比较 `text`、`time_ignored`）。
//! - `open_children`：关闭这些项会留下的未关闭子项合计（只读），`expect` 为数量。
//! - `find`（N43）：Find Items 查询，字段同 `FindQuery`（`kind`、`title`、`notes`、`parent_id`、
//!   `is_inbox`、`start`、`start_date`、`evening`、`reminder_from` / `reminder_to`（本地
//!   `YYYY-MM-DDTHH:MM`）、`deadline`、`tag`、`all_matching_tags`、`status`、`is_logged`、
//!   `completion_from` / `completion_to`、`creation_from` / `creation_to`、
//!   `modification_from` / `modification_to`（毫秒）、`id`、`sort`、`limit`）；
//!   `expect_ids` 按结果顺序逐个比较 ID。
//! - `plan_reminders`（C4）：`now`（本地墙钟）、`capacity`、可选 `accept`（系统接受的新增上限，
//!   0 表示权限被拒）。时区固定 UTC。重放器维护一个模拟的系统待触发集合作为 `pending`，
//!   计划算出后按 先取消 → 更新 → 补 交给它。`expect_plan` 比较列出的字段：`add` / `update`
//!   逐条比较列出的子字段（`key`、`fire`、`title`、`item_id`、`template_id`、`occurrence_date`），
//!   `remove` 是键列表，其余是数量或时刻；`beyond_capacity_at_least` 是下限。
//!   `save_added_keys_as` 把新增的键依次存成别名。
//!
//! - `save_window_layout`（N2）：窗口布局，数组里每个窗口有 `view`、`x`、`y`、`width`、`height`、
//!   `screen`（可为 null）、`sidebar_hidden`、`sidebar_width`；整体替换。通常带 `expect_no_change`。
//! - `window_layout`（N2）：读布局，`expect_windows` 个数相同，逐个只比较列出的字段（数字按数值比）。
//! - `set_group_today`（K4）：「在今天列表中分组」开或关。
//! - `sidebar_area`（K4）：侧边栏里这个领域的 `tag_ids`，和 `expect_tag_ids` 比较。
//! - `sidebar_order`（N6）：侧边栏的显示顺序（ID 列表，整体比较）：不属于领域的项目，然后每个领域和它的项目。
//! - `list_page`（K4）：`key`（视图键或 `tag:<id>`），或 `ids`（N44 的特殊列表：成员就是这几项，按这个顺序）；
//!   可选 `tag`（一个）或 `tags`（N44，几个标签是交集）；`expect_titles` 按显示顺序比较行标题，
//!   `expect_tags` 比较筛选条里的标签。
//! - `view` 的分组可比较 `container_evening`（K4，分组的今天里今晚之后的组）。
//!
//! `tag.create` 带 `ids` 时是标签编辑器里的新建并加到这些项上（G2，`CreateTagOn`）。
//! `project.create` 带 `ids` 时是移动弹窗里的新建项目并移入（I2，`CreateProjectWith`）。
//! `todo.complete` / `todo.cancel` 带 `remaining` 键（`complete_all` / `cancel_all` / `null`）时
//! 走带剩余子项处理的关闭命令（requirements.md §2.3 末尾）。

use std::collections::HashMap;
use std::sync::{Arc, Mutex};

use errand_core::nlp_date::{CandidateLabel, CandidateMode, DateCandidate, ParsedWhen};
use errand_core::quick_entry::EntryInput;
use errand_core::reminder::{PendingReminder, ReminderEntry, ReminderPlan, TimeZoneRules};
use errand_core::{
    ChangeSet, Command, ContainerKind, Core, CoreError, CreateTarget, DayStep, FindKind, FindQuery,
    FindSort, FindStart, ItemRow, ItemStatus, ListKey, ListQuery, ListTarget, LogMode, ManualClock,
    NewTodo, OrderList, Outcome, PageKey, Remaining, ReminderRange, RepeatMode, RepeatSpec,
    RescheduleTo, Section, SectionKind, StampRange, Status, SystemEvent, TodoRow, View, ViewKey,
    ViewResult, When, WhenInput, FIND_LIMIT,
};
use serde_json::Value;

#[test]
fn every_contract_fixture_replays() {
    let dir = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/contract");
    let mut files: Vec<_> = std::fs::read_dir(&dir)
        .expect("fixture dir")
        .map(|e| e.unwrap().path())
        .collect();
    files.sort();
    assert!(!files.is_empty(), "no fixtures in {}", dir.display());
    for file in files {
        let fixture: Value =
            serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
        replay(&fixture).unwrap_or_else(|msg| panic!("{}: {msg}", file.display()));
    }
}

type Aliases = HashMap<String, String>;

fn replay(fixture: &Value) -> Result<(), String> {
    let day = str_of(&fixture["clock"]["day"]);
    // 样例的 `clock.time`：只有时间的 When 候选按它判断今天还来不来得及（K2）。
    let clock = match fixture["clock"]["time"].as_str() {
        Some(time) => ManualClock::at(day, time),
        None => ManualClock::new(day),
    };
    let core = Core::open_in_memory(clock.clone()).map_err(|e| e.to_string())?;
    let changes: Arc<Mutex<Vec<ChangeSet>>> = Arc::default();
    let sink = changes.clone();
    core.subscribe(Box::new(move |c| sink.lock().unwrap().push(c.clone())));
    let mut aliases = Aliases::new();
    let mut system: Vec<PendingReminder> = Vec::new();

    for (n, step) in fixture["steps"].as_array().unwrap().iter().enumerate() {
        let at = |msg: String| format!("step {n}: {msg}");
        let before = changes.lock().unwrap().len();
        if let Some(action) = step.get("do") {
            let command = build_command(action, &aliases).map_err(at)?;
            check_command_id(action, &command).map_err(at)?;
            let result = core.execute(command);
            check_result(step, result, &mut aliases).map_err(at)?;
        } else if let Some(view) = step.get("query") {
            let rows = core
                .query(view_of(str_of(view)).map_err(at)?)
                .map_err(|e| at(e.to_string()))?;
            check_rows(&step["expect_rows"], &rows, &aliases).map_err(at)?;
        } else if let Some(key) = step.get("view") {
            let key = resolve(str_of(key), &aliases);
            // 「有截止日期」（N17）、「明天」、某一天、「笔记」、「已归档项目」（N34）不是视图键：前者有自己的查询，后几个走列表页。
            let result = match page_key(&key) {
                Some(PageKey::Deadlines) => core.deadlines(),
                Some(page) => core
                    .list_page(&ListQuery {
                        key: page,
                        tags: Vec::new(),
                        hide_later: false,
                    })
                    .map(|p| ViewResult {
                        sections: p.sections,
                    }),
                None => core.view(&view_key(&key).map_err(at)?),
            }
            .map_err(|e| at(e.to_string()))?;
            if let Some(filter) = step.get("expect_rows_where") {
                check_dates(step, filter, &result.sections, &mut aliases).map_err(at)?;
            } else {
                check_sections(&step["expect_sections"], &result.sections, &aliases).map_err(at)?;
            }
        } else if let Some(input) = step.get("reschedule_question") {
            let q = core
                .reschedule_question(
                    &ids_of(input, &aliases),
                    &reschedule_to(input, &aliases).map_err(at)?,
                )
                .map_err(|e| at(e.to_string()))?;
            let got = q.map_or(Value::Null, |q| {
                serde_json::json!({
                    "template_id": q.template_id, "title": q.title, "from": q.from, "to": q.to,
                    "occurrence_after": q.occurrence_after,
                })
            });
            let want = resolve_value(&step["expect_question"], &aliases);
            if got != want {
                return Err(at(format!("question {got}, expected {want}")));
            }
        } else if let Some(id) = step.get("item") {
            let row = core
                .item(&resolve(str_of(id), &aliases))
                .map_err(|e| at(e.to_string()))?;
            let got = row_json(&row);
            for (field, want) in step["expect_item"].as_object().unwrap() {
                let want = resolve_value(want, &aliases);
                if got[field] != want {
                    return Err(at(format!("item {field} {}, expected {want}", got[field])));
                }
            }
        } else if let Some(want) = step.get("sidebar") {
            let sidebar = core.sidebar().map_err(|e| at(e.to_string()))?;
            for (field, w) in want.as_object().unwrap() {
                let got = if field == "today_due" {
                    sidebar.today_due
                } else if field == "inbox_due" {
                    sidebar.inbox_due
                } else {
                    let view = view_of(field).map_err(at)?;
                    sidebar
                        .counts
                        .iter()
                        .find(|(v, _)| *v == view)
                        .map_or(0, |c| c.1)
                };
                if Some(got as u64) != w.as_u64() {
                    return Err(at(format!("sidebar {field} {got}, expected {w}")));
                }
            }
        } else if let Some(want) = step.get("expect_history") {
            let h = core.history();
            let got = serde_json::json!({
                "can_undo": h.can_undo(),
                "can_redo": h.can_redo(),
                "undo_label": h.undo_label(),
                "redo_label": h.redo_label(),
            });
            if &got != want {
                return Err(at(format!("history {got}, expected {want}")));
            }
        } else if let Some(list) = step.get("open_children") {
            let got = core
                .open_children(&ids_of(list, &aliases))
                .map_err(|e| at(e.to_string()))?;
            if Some(got as u64) != step["expect"].as_u64() {
                return Err(at(format!(
                    "open_children {got}, expected {}",
                    step["expect"]
                )));
            }
        } else if let Some(input) = step.get("date_candidates") {
            let mode = match str_of(&input["mode"]) {
                "deadline" => CandidateMode::Deadline,
                _ => CandidateMode::When,
            };
            let list = core
                .parse_date_candidates(
                    str_of(&input["text"]),
                    mode,
                    input["day_first"].as_bool().unwrap_or(false),
                )
                .map_err(|e| at(e.to_string()))?;
            check_candidates(step, &list).map_err(at)?;
        } else if let Some(input) = step.get("plan_reminders") {
            let plan = core
                .plan_reminders(
                    str_of(&input["now"]),
                    &TimeZoneRules {
                        offset_minutes: 0,
                        transitions: Vec::new(),
                    },
                    input["capacity"].as_u64().unwrap() as usize,
                    &system,
                )
                .map_err(|e| at(e.to_string()))?;
            check_plan(step, &plan, &mut aliases).map_err(at)?;
            let accept = input
                .get("accept")
                .and_then(Value::as_u64)
                .map_or(usize::MAX, |n| n as usize);
            hand_to_system(&mut system, &plan, accept);
        } else if let Some(windows) = step.get("save_window_layout") {
            let layout = windows
                .as_array()
                .unwrap()
                .iter()
                .map(|w| window_of(&resolve_value(w, &aliases)))
                .collect::<Vec<_>>();
            core.save_window_layout(&layout)
                .map_err(|e| at(e.to_string()))?;
        } else if step.get("window_layout").is_some() {
            let got = core.window_layout().map_err(|e| at(e.to_string()))?;
            let want = step["expect_windows"].as_array().unwrap();
            if got.len() != want.len() {
                return Err(at(format!(
                    "{} windows, expected {}",
                    got.len(),
                    want.len()
                )));
            }
            for (i, (g, w)) in got.iter().zip(want).enumerate() {
                let g = window_json(g);
                for (field, value) in w.as_object().unwrap() {
                    let value = resolve_value(value, &aliases);
                    let same = match (&g[field], &value) {
                        (Value::Number(a), Value::Number(b)) => a.as_f64() == b.as_f64(),
                        (a, b) => a == b,
                    };
                    if !same {
                        return Err(at(format!(
                            "window {i} {field} = {}, expected {value}",
                            g[field]
                        )));
                    }
                }
            }
        } else if let Some(on) = step.get("set_group_today") {
            core.set_group_today(on.as_bool().unwrap())
                .map_err(|e| at(e.to_string()))?;
        } else if let Some(want) = step.get("sidebar_order") {
            let sidebar = core.sidebar().map_err(|e| at(e.to_string()))?;
            let projects_of = |area: Option<&str>| -> Vec<String> {
                sidebar
                    .projects
                    .iter()
                    .filter(|p| p.area_id.as_deref() == area)
                    .map(|p| p.id.clone())
                    .collect()
            };
            let mut got = projects_of(None);
            for a in &sidebar.areas {
                got.push(a.id.clone());
                got.extend(projects_of(Some(&a.id)));
            }
            let want = ids_of(&serde_json::json!({ "ids": want }), &aliases);
            if got != want {
                return Err(at(format!("sidebar order {got:?}, expected {want:?}")));
            }
        } else if let Some(area) = step.get("sidebar_area") {
            let area = resolve(str_of(area), &aliases);
            let sidebar = core.sidebar().map_err(|e| at(e.to_string()))?;
            let got = sidebar
                .areas
                .iter()
                .find(|a| a.id == area)
                .map(|a| a.tag_ids.clone())
                .ok_or_else(|| at(format!("no area {area}")))?;
            let want = ids_of(
                &serde_json::json!({ "ids": step["expect_tag_ids"] }),
                &aliases,
            );
            if got != want {
                return Err(at(format!("area tags {got:?}, expected {want:?}")));
            }
        } else if let Some(input) = step.get("list_page") {
            let key = match input.get("ids") {
                Some(list) => PageKey::Items(ids_of(&serde_json::json!({ "ids": list }), &aliases)),
                None => {
                    let key = resolve(str_of(&input["key"]), &aliases);
                    match key.strip_prefix("tag:") {
                        Some(id) => PageKey::Tag(id.into()),
                        None => PageKey::View(view_key(&key).map_err(at)?),
                    }
                }
            };
            let tags = match input.get("tags") {
                Some(list) => ids_of(&serde_json::json!({ "ids": list }), &aliases),
                None => opt_str(input, "tag", &aliases).into_iter().collect(),
            };
            let page = core
                .list_page(&ListQuery {
                    key,
                    tags,
                    hide_later: false,
                })
                .map_err(|e| at(e.to_string()))?;
            if let Some(want) = step.get("expect_titles") {
                let got: Vec<&str> = page.rows().map(|r| r.title.as_str()).collect();
                let want: Vec<&str> = want.as_array().unwrap().iter().map(str_of).collect();
                if got != want {
                    return Err(at(format!("page rows {got:?}, expected {want:?}")));
                }
            }
            if let Some(want) = step.get("expect_tags") {
                let want = ids_of(&serde_json::json!({ "ids": want }), &aliases);
                if page.tags != want {
                    return Err(at(format!("page tags {:?}, expected {want:?}", page.tags)));
                }
            }
        } else if let Some(mode) = step.get("set_log_mode") {
            let mode = LogMode::parse(str_of(mode)).ok_or_else(|| at(format!("mode {mode}")))?;
            core.set_log_mode(mode).map_err(|e| at(e.to_string()))?;
        } else if let Some(day) = step.get("set_today") {
            clock.set(str_of(day));
        } else if let Some(event) = step.get("system_event") {
            let event = match str_of(event) {
                "launch" => SystemEvent::Launch,
                "tick" => SystemEvent::Tick,
                "wake" => SystemEvent::Wake,
                "time_zone_changed" => SystemEvent::TimeZoneChanged,
                other => return Err(at(format!("unknown system event `{other}`"))),
            };
            let report = core
                .notify_system_event(event)
                .map_err(|e| at(e.to_string()))?;
            if let Some(want) = step.get("expect_report") {
                let got = serde_json::json!({
                    "day_changed": report.day_changed,
                    "previous_day": report.previous_day,
                    "today": report.today,
                    "archived": report.archived,
                    "generated": report.generated,
                    "generated_count": report.generated.len(),
                });
                for (field, w) in want.as_object().unwrap() {
                    let w = resolve_value(w, &aliases);
                    if got[field] != w {
                        return Err(at(format!("report {field} {}, expected {w}", got[field])));
                    }
                }
            }
        } else if let Some(input) = step.get("find") {
            let query = find_query(input, &aliases).map_err(at)?;
            let got = core.find_items(&query).map_err(|e| at(e.to_string()))?;
            let want: Vec<String> = step["expect_ids"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| resolve(str_of(v), &aliases))
                .collect();
            if got != want {
                return Err(at(format!("find {got:?}, expected {want:?}")));
            }
        } else {
            return Err(at("unknown step".into()));
        }
        let got = &changes.lock().unwrap()[before..];
        check_change(step, got, &aliases).map_err(at)?;
    }
    Ok(())
}

fn ids_of(action: &Value, aliases: &Aliases) -> Vec<String> {
    action["ids"]
        .as_array()
        .unwrap()
        .iter()
        .map(|v| resolve(str_of(v), aliases))
        .collect()
}

/// N43 的 Find Items：筛选、排序、上限。`*_from` / `*_to` 是区间两端（都含）。
fn find_query(action: &Value, aliases: &Aliases) -> Result<FindQuery, String> {
    let get = |key: &str| opt_str(action, key, aliases);
    let flag = |key: &str| action.get(key).and_then(Value::as_bool);
    let stamp = |key: &str| action.get(key).and_then(Value::as_i64);
    let range = |name: &str| {
        let (from, to) = (stamp(&format!("{name}_from")), stamp(&format!("{name}_to")));
        (from.is_some() || to.is_some()).then_some(StampRange { from, to })
    };
    let kind = match get("kind") {
        None => None,
        Some(k) => Some(FindKind::parse(&k).ok_or(format!("unknown find kind `{k}`"))?),
    };
    let start = match get("start") {
        None => None,
        Some(k) => Some(FindStart::parse(&k).ok_or(format!("unknown find start `{k}`"))?),
    };
    let sort = match get("sort") {
        None => None,
        Some(k) => Some(FindSort::parse(&k).ok_or(format!("unknown find sort `{k}`"))?),
    };
    let status = match get("status").as_deref() {
        None => None,
        Some("open") => Some(ItemStatus::Open),
        Some("completed") => Some(ItemStatus::Completed),
        Some("canceled") => Some(ItemStatus::Canceled),
        Some(k) => return Err(format!("unknown status `{k}`")),
    };
    let reminder = {
        let (from, to) = (get("reminder_from"), get("reminder_to"));
        (from.is_some() || to.is_some()).then_some(ReminderRange { from, to })
    };
    Ok(FindQuery {
        kind,
        title: get("title"),
        notes: get("notes"),
        parent_id: get("parent_id"),
        is_inbox: flag("is_inbox"),
        start,
        start_date: get("start_date"),
        evening: flag("evening"),
        reminder_date: reminder,
        deadline: get("deadline"),
        tag: get("tag"),
        all_matching_tags: get("all_matching_tags"),
        status,
        completion_date: range("completion"),
        is_logged: flag("is_logged"),
        creation_date: range("creation"),
        modification_date: range("modification"),
        id: get("id"),
        sort,
        limit: action
            .get("limit")
            .and_then(Value::as_u64)
            .map_or(FIND_LIMIT, |n| n as usize),
    })
}

fn opt_str(action: &Value, key: &str, aliases: &Aliases) -> Option<String> {
    action
        .get(key)
        .and_then(Value::as_str)
        .map(|s| resolve(s, aliases))
}

/// N27：改到哪一天，`date`（日期）、`when`（`today` 等）、`step`（`next_day` 等）或 `text`（输入框文字）。
fn reschedule_to(action: &Value, aliases: &Aliases) -> Result<RescheduleTo, String> {
    let get = |key: &str| opt_str(action, key, aliases);
    if let Some(day) = get("date") {
        return Ok(RescheduleTo::When(WhenInput::On(day)));
    }
    if let Some(text) = get("text") {
        return Ok(RescheduleTo::Text(text));
    }
    if let Some(step) = get("step") {
        return Ok(RescheduleTo::Step(match step.as_str() {
            "next_day" => DayStep::NextDay,
            "prev_day" => DayStep::PrevDay,
            "next_week" => DayStep::NextWeek,
            "prev_week" => DayStep::PrevWeek,
            other => return Err(format!("unknown step `{other}`")),
        }));
    }
    Ok(RescheduleTo::When(match get("when").as_deref() {
        Some("today") => WhenInput::Today,
        Some("evening") => WhenInput::Evening,
        Some("anytime") => WhenInput::Anytime,
        Some("someday") => WhenInput::Someday,
        other => return Err(format!("unknown when {other:?}")),
    }))
}

fn build_command(action: &Value, aliases: &Aliases) -> Result<Command, String> {
    let ids = || ids_of(action, aliases);
    let text = |key: &str| opt_str(action, key, aliases).unwrap_or_default();
    let entry_keys = ["parse_title", "when", "deadline", "list", "ignored", "tags"];
    Ok(match str_of(&action["command"]) {
        // C2：带自然语言或外部入口字段的新建走 QuickEntry。
        "todo.create" if entry_keys.iter().any(|k| action.get(k).is_some()) => {
            Command::QuickEntry(EntryInput {
                title: text("title"),
                notes: text("notes"),
                when: opt_str(action, "when", aliases),
                deadline: opt_str(action, "deadline", aliases),
                list: opt_str(action, "list", aliases),
                parse_title: action["parse_title"].as_bool().unwrap_or(false),
                ignored: action
                    .get("ignored")
                    .and_then(Value::as_array)
                    .map(|a| a.iter().map(|v| str_of(v).to_owned()).collect())
                    .unwrap_or_default(),
                // 标签名或 `$别名`（C3）。
                tags: action
                    .get("tags")
                    .and_then(Value::as_array)
                    .map(|a| a.iter().map(|v| resolve(str_of(v), aliases)).collect())
                    .unwrap_or_default(),
                ..EntryInput::default()
            })
        }
        "todo.create" => match opt_str(action, "target", aliases) {
            // A0：没有目标时走收件箱新建。
            None => Command::CreateTodo {
                title: text("title"),
            },
            Some(target) => Command::Create(NewTodo {
                title: text("title"),
                notes: text("notes"),
                target: create_target(&target)?,
                after: opt_str(action, "after", aliases),
            }),
        },
        "project.create" if action.get("ids").is_some() => Command::CreateProjectWith {
            title: text("title"),
            ids: ids(),
        },
        "project.create" => Command::CreateProject {
            title: text("title"),
            notes: text("notes"),
            area: opt_str(action, "area", aliases),
        },
        "todo.complete" | "todo.cancel" if action.get("remaining").is_some() => Command::Close {
            ids: ids(),
            status: if str_of(&action["command"]) == "todo.cancel" {
                ItemStatus::Canceled
            } else {
                ItemStatus::Completed
            },
            remaining: match action["remaining"].as_str() {
                None => None,
                Some("complete_all") => Some(Remaining::CompleteAll),
                Some("cancel_all") => Some(Remaining::CancelAll),
                Some(other) => return Err(format!("unknown remaining `{other}`")),
            },
        },
        "todo.complete" => Command::Complete { ids: ids() },
        "todo.cancel" => Command::Cancel { ids: ids() },
        "checklist.add" => Command::AddChecklist {
            item: text("item"),
            after: opt_str(action, "after", aliases),
            titles: action["titles"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| str_of(v).to_owned())
                .collect(),
        },
        "checklist.toggle" => Command::ToggleChecklist { id: text("id") },
        "tag.create" if action.get("ids").is_some() => Command::CreateTagOn {
            title: text("title"),
            ids: ids(),
        },
        "tag.create" => Command::CreateTag {
            title: text("title"),
            parent: opt_str(action, "parent", aliases),
        },
        "tags.edit" => Command::SetTags {
            ids: ids(),
            add: ids_of(&serde_json::json!({ "ids": action["add"] }), aliases),
            remove: ids_of(&serde_json::json!({ "ids": action["remove"] }), aliases),
        },
        "todo.reopen" => Command::Reopen { ids: ids() },
        "reminder.set" => Command::SetReminder {
            ids: ids(),
            time: text("time"),
        },
        "reminder.clear" => Command::ClearReminder { ids: ids() },
        "repeat.materialise" => Command::MaterialiseOccurrence {
            id: text("id"),
            date: text("date"),
        },
        "repeat.reschedule" => Command::RescheduleRule {
            ids: ids(),
            to: reschedule_to(action, aliases)?,
        },
        "when.next_day" => Command::ShiftWhen {
            ids: ids(),
            step: DayStep::NextDay,
        },
        "when.today" => Command::SetWhen {
            ids: ids(),
            when: WhenInput::Today,
        },
        "when.evening" => Command::SetWhen {
            ids: ids(),
            when: WhenInput::Evening,
        },
        "when.anytime" => Command::SetWhen {
            ids: ids(),
            when: WhenInput::Anytime,
        },
        "when.someday" => Command::SetWhen {
            ids: ids(),
            when: WhenInput::Someday,
        },
        "area.create" => Command::CreateArea {
            title: text("title"),
        },
        "area.rename" => Command::RenameArea {
            id: text("id"),
            title: text("title"),
        },
        "area.delete" => Command::DeleteArea { id: text("id") },
        "area.reorder" => Command::ReorderArea {
            id: text("id"),
            after: opt_str(action, "after", aliases),
            before: opt_str(action, "before", aliases),
        },
        "project.reorder" => Command::ReorderProject {
            id: text("id"),
            area: opt_str(action, "area", aliases),
            after: opt_str(action, "after", aliases),
            before: opt_str(action, "before", aliases),
        },
        "project.duplicate" => Command::DuplicateProject { id: text("id") },
        "todo.convert" => Command::ConvertTodo { ids: ids() },
        "note.create" => Command::CreateNote(NewTodo {
            title: text("title"),
            notes: text("notes"),
            target: create_target(&text("target"))?,
            after: opt_str(action, "after", aliases),
        }),
        "todo.convert_to_note" => Command::ConvertToNote { ids: ids() },
        "note.convert_to_todo" => Command::ConvertToTodo { ids: ids() },
        "todo.duplicate" => Command::Duplicate { ids: ids() },
        "todo.delete_forever" => Command::DeleteForever { ids: ids() },
        "todo.set_completion_date" => Command::SetCompletionDate {
            ids: ids(),
            at: action["at"]
                .as_i64()
                .ok_or("set_completion_date needs `at`")?,
            day: text("day"),
        },
        "todo.set_creation_date" => Command::SetCreationDate {
            ids: ids(),
            at: action["at"]
                .as_i64()
                .ok_or("set_creation_date needs `at`")?,
        },
        "heading.move" => Command::MoveHeading {
            id: text("id"),
            project: text("project"),
        },
        "heading.create" => Command::CreateHeading {
            project: text("project"),
            title: text("title"),
        },
        "todo.reorder" => Command::Reorder {
            ids: ids(),
            list: order_list(&text("list"))?,
            after: opt_str(action, "after", aliases),
            before: opt_str(action, "before", aliases),
        },
        "todo.delete" => Command::Delete { ids: ids() },
        "todo.restore" => Command::Restore {
            ids: ids(),
            to: opt_str(action, "to", aliases)
                .map(|t| list_target(&t))
                .transpose()?,
        },
        "todo.log_completed" => Command::LogCompleted,
        "when.set" => Command::SetWhen {
            ids: ids(),
            when: WhenInput::On(text("date")),
        },
        "repeat.set" | "repeat.edit" => {
            let spec = RepeatSpec {
                mode: RepeatMode::parse(&text("mode")).ok_or("unknown repeat mode")?,
                rrule: text("rrule"),
                anchor: opt_str(action, "anchor", aliases),
                lead_days: action.get("lead_days").and_then(Value::as_i64),
                reminder_time: opt_str(action, "reminder_time", aliases),
            };
            let id = text("id");
            if str_of(&action["command"]) == "repeat.set" {
                Command::SetRepeat { id, spec }
            } else {
                Command::EditRepeat { id, spec }
            }
        }
        "repeat.pause" => Command::PauseRepeat { ids: ids() },
        "repeat.resume" => Command::ResumeRepeat {
            ids: ids(),
            next: opt_str(action, "next", aliases),
        },
        "repeat.stop" => Command::StopRepeat { ids: ids() },
        "repeat.create_next" => Command::CreateNextOccurrence { id: text("id") },
        "repeat.skip" => Command::SkipOccurrence {
            id: text("id"),
            date: text("date"),
        },
        "repeat.complete_occurrence" => Command::CompleteOccurrence {
            id: text("id"),
            date: text("date"),
        },
        "when.jump_start" => Command::JumpStart {
            ids: ids(),
            text: text("text"),
        },
        "edit.paste" => Command::CreateTodos {
            text: text("text"),
            target: create_target(&text("target"))?,
            after: opt_str(action, "after", aliases),
        },
        "edit.undo" => Command::Undo,
        "edit.redo" => Command::Redo,
        other => return Err(format!("unknown command id `{other}`")),
    })
}

fn list_key(s: &str) -> Option<ListKey> {
    let (kind, id) = s.split_once(':')?;
    match kind {
        "area" => Some(ListKey::Area(id.into())),
        "project" => Some(ListKey::Project(id.into())),
        "heading" => Some(ListKey::Heading(id.into())),
        _ => None,
    }
}

fn list_key_str(key: &ListKey) -> String {
    match key {
        ListKey::Area(id) => format!("area:{id}"),
        ListKey::Project(id) => format!("project:{id}"),
        ListKey::Heading(id) => format!("heading:{id}"),
    }
}

fn page_key(s: &str) -> Option<PageKey> {
    match s {
        "deadlines" => Some(PageKey::Deadlines),
        "tomorrow" => Some(PageKey::Tomorrow),
        "notes" => Some(PageKey::Notes),
        "logged_projects" => Some(PageKey::LoggedProjects),
        _ => s.strip_prefix("day:").map(|d| PageKey::On(d.into())),
    }
}

fn view_key(s: &str) -> Result<ViewKey, String> {
    View::parse(s)
        .map(ViewKey::System)
        .or_else(|| list_key(s).map(ViewKey::List))
        .ok_or_else(|| format!("unknown view `{s}`"))
}

fn create_target(s: &str) -> Result<CreateTarget, String> {
    Ok(match s {
        "inbox" => CreateTarget::Inbox,
        "today" => CreateTarget::Today,
        "evening" => CreateTarget::Evening,
        "upcoming" => CreateTarget::Upcoming,
        "anytime" => CreateTarget::Anytime,
        "someday" => CreateTarget::Someday,
        _ if s.starts_with("day:") => CreateTarget::On(s["day:".len()..].into()),
        _ => match list_key(s) {
            Some(ListKey::Area(id)) => CreateTarget::Area(id),
            Some(ListKey::Project(id)) => CreateTarget::Project(id),
            Some(ListKey::Heading(id)) => CreateTarget::Heading(id),
            None => return Err(format!("unknown create target `{s}`")),
        },
    })
}

/// 排序目标（与 FFI 的 `list` 字符串相同）；样例目前只用到随时、某天的分组（F1）。
fn order_list(s: &str) -> Result<OrderList, String> {
    let group = |g: &str| match g {
        "none" => Ok(None),
        g => list_key(g)
            .map(Some)
            .ok_or_else(|| format!("unknown group `{g}`")),
    };
    Ok(match s.split_once(':') {
        Some(("anytime", g)) => OrderList::AnytimeGroup(group(g)?),
        Some(("someday", g)) => OrderList::SomedayGroup(group(g)?),
        _ => match s {
            "anytime" => OrderList::Anytime,
            "someday" => OrderList::Someday,
            // 某一天的页（N34）。
            _ if s.starts_with("day:") => OrderList::On(s["day:".len()..].into()),
            "inbox" => OrderList::Inbox,
            _ => match list_key(s) {
                Some(ListKey::Area(id)) => OrderList::Area(id),
                Some(ListKey::Project(id)) => OrderList::Project(id),
                Some(ListKey::Heading(id)) => OrderList::Heading(id),
                None => return Err(format!("unknown ordered list `{s}`")),
            },
        },
    })
}

fn list_target(s: &str) -> Result<ListTarget, String> {
    Ok(match s {
        "inbox" => ListTarget::Inbox,
        "no_list" => ListTarget::NoList,
        _ => match list_key(s) {
            Some(ListKey::Area(id)) => ListTarget::Area(id),
            Some(ListKey::Project(id)) => ListTarget::Project(id),
            Some(ListKey::Heading(id)) => ListTarget::Heading(id),
            None => return Err(format!("unknown move target `{s}`")),
        },
    })
}

/// 样例里的命令 ID 必须和核心导出的稳定 ID 一致，界面层的菜单和快捷键也靠它。
fn check_command_id(action: &Value, command: &Command) -> Result<(), String> {
    let expected = str_of(&action["command"]);
    if command.id() != expected {
        return Err(format!(
            "Command::id() is `{}`, fixture says `{expected}`",
            command.id()
        ));
    }
    Ok(())
}

fn check_result(
    step: &Value,
    result: Result<Outcome, CoreError>,
    aliases: &mut Aliases,
) -> Result<(), String> {
    match (result, step.get("expect_error")) {
        (Err(err), Some(expected)) => {
            if err.code().as_str() != str_of(&expected["code"]) {
                return Err(format!(
                    "error code `{}`, expected `{}`",
                    err.code().as_str(),
                    str_of(&expected["code"])
                ));
            }
            if err.retryable() != expected["retryable"].as_bool().unwrap() {
                return Err(format!("retryable = {}", err.retryable()));
            }
            Ok(())
        }
        (Err(err), None) => Err(format!("unexpected error: {err}")),
        (Ok(_), Some(_)) => Err("expected an error, command succeeded".into()),
        (Ok(outcome), None) => {
            if let Some(name) = step.get("save_created_as") {
                let id = outcome.created_id().ok_or("command created nothing")?;
                aliases.insert(str_of(name).to_owned(), id);
            }
            if step.get("expect_no_change").is_some() && !outcome.unchanged() {
                return Err("expected no change, command changed something".into());
            }
            Ok(())
        }
    }
}

/// 通知：失败的命令不广播；`expect_change` 恰好一次；`expect_no_change` 一次都没有。
fn check_change(step: &Value, got: &[ChangeSet], aliases: &Aliases) -> Result<(), String> {
    if step.get("expect_error").is_some() || step.get("expect_no_change").is_some() {
        return match got.len() {
            0 => Ok(()),
            n => Err(format!("{n} change notifications, expected none")),
        };
    }
    let Some(expected) = step.get("expect_change") else {
        return Ok(());
    };
    let [change] = got else {
        return Err(format!("{} change notifications, expected 1", got.len()));
    };
    if let Some(rev) = expected.get("revision") {
        if change.revision != rev.as_u64().unwrap() {
            return Err(format!("revision {}, expected {rev}", change.revision));
        }
    }
    let strings = |key: &str| -> Vec<String> {
        expected[key]
            .as_array()
            .unwrap()
            .iter()
            .map(|v| resolve(str_of(v), aliases))
            .collect()
    };
    let got_views: Vec<String> = change.views.iter().map(|v| v.as_str().to_owned()).collect();
    if expected.get("ids").is_some() && change.ids != strings("ids") {
        return Err(format!(
            "change ids {:?}, expected {:?}",
            change.ids,
            strings("ids")
        ));
    }
    if got_views != strings("views") {
        return Err(format!(
            "change views {got_views:?}, expected {:?}",
            strings("views")
        ));
    }
    if expected.get("lists").is_some() {
        let got_lists: Vec<String> = change.lists.iter().map(list_key_str).collect();
        if got_lists != strings("lists") {
            return Err(format!(
                "change lists {got_lists:?}, expected {:?}",
                strings("lists")
            ));
        }
    }
    Ok(())
}

fn check_rows(expected: &Value, rows: &[TodoRow], aliases: &Aliases) -> Result<(), String> {
    let expected = expected.as_array().unwrap();
    if expected.len() != rows.len() {
        return Err(format!("{} rows, expected {}", rows.len(), expected.len()));
    }
    for (want, got) in expected.iter().zip(rows) {
        let status = match got.status {
            Status::Open => "open",
            Status::Completed => "completed",
        };
        let fields = [
            ("id", resolve(str_of(&want["id"]), aliases), got.id.clone()),
            (
                "title",
                str_of(&want["title"]).to_owned(),
                got.title.clone(),
            ),
            (
                "status",
                str_of(&want["status"]).to_owned(),
                status.to_owned(),
            ),
            (
                "closed_day",
                want["closed_day"].as_str().unwrap_or("null").to_owned(),
                got.closed_day.clone().unwrap_or_else(|| "null".into()),
            ),
        ];
        for (name, want, got) in fields {
            if want != got {
                return Err(format!("row {name} `{got}`, expected `{want}`"));
            }
        }
    }
    Ok(())
}

/// 绑定层看到的分组：kind 字符串与 date（与 FfiSection 相同）。
fn section_kind(kind: &SectionKind) -> (&'static str, Option<&str>) {
    match kind {
        SectionKind::Plain => ("plain", None),
        SectionKind::Evening => ("evening", None),
        SectionKind::Day(d) => ("day", Some(d)),
        SectionKind::Month(d) => ("month", Some(d)),
        SectionKind::ClosedOn(d) => ("closed_on", Some(d)),
        SectionKind::Heading { .. } => ("heading", None),
        SectionKind::Paused => ("paused", None),
        SectionKind::Later { .. } => ("later", None),
        SectionKind::Logged => ("logged", None),
        SectionKind::ActiveProjects => ("active_projects", None),
        SectionKind::Upcoming => ("upcoming", None),
        SectionKind::Someday => ("someday", None),
        SectionKind::Overdue => ("overdue", None),
        SectionKind::Year(d) => ("year", Some(d)),
        SectionKind::Container { kind, .. } => match kind {
            ContainerKind::Area => ("area", None),
            ContainerKind::Project => ("project", None),
        },
    }
}

/// 绑定层看到的行（与 FfiItemRow 同名的字段）。
fn row_json(r: &ItemRow) -> Value {
    let (bucket, date, evening) = match &r.when {
        When::Inbox => ("inbox", None, false),
        When::Anytime => ("anytime", None, false),
        When::Someday => ("someday", None, false),
        When::On { date, evening } => ("dated", Some(date.clone()), *evening),
    };
    let repeat = r.repeat.as_ref();
    serde_json::json!({
        "repeat_kind": repeat.map(|x| x.kind.as_str()),
        "repeat_rule_id": repeat.map(|x| x.rule_id.clone()),
        "repeat_template_id": repeat.map(|x| x.template_id.clone()),
        "occurrence_date": repeat.and_then(|x| x.occurrence_date.clone()),
        "id": r.id, "kind": r.kind.as_str(), "title": r.title, "notes": r.notes,
        "status": r.status.as_str(), "start_bucket": bucket, "start_date": date,
        "evening": evening, "deadline": r.deadline, "reminder_time": r.reminder_time,
        "area_id": r.area_id,
        "project_id": r.project_id, "heading_id": r.heading_id,
        "container_title": r.container_title, "closed_day": r.closed_day,
        "logged": r.logged, "trashed": r.trashed, "in_today": r.in_today,
        "overdue": r.overdue, "tag_ids": r.tag_ids, "inherited_tag_ids": r.inherited_tag_ids,
        "checklist_done": r.checklist_done, "checklist_total": r.checklist_total,
    })
}

fn check_sections(expected: &Value, got: &[Section], aliases: &Aliases) -> Result<(), String> {
    let expected = expected.as_array().unwrap();
    if expected.len() != got.len() {
        return Err(format!(
            "{} sections, expected {}",
            got.len(),
            expected.len()
        ));
    }
    for (i, (want, section)) in expected.iter().zip(got).enumerate() {
        let (kind, date) = section_kind(&section.kind);
        if str_of(&want["kind"]) != kind || want.get("date").and_then(Value::as_str) != date {
            return Err(format!(
                "section {i} is {kind} {date:?}, expected {} {}",
                want["kind"], want["date"]
            ));
        }
        // F1：领域、项目分组带 `container_id`（可用 `$别名`）和 `container_title`。
        if let SectionKind::Container {
            id, title, evening, ..
        } = &section.kind
        {
            if let Some(w) = want.get("container_evening") {
                if w.as_bool() != Some(*evening) {
                    return Err(format!(
                        "section {i} container_evening {evening}, expected {w}"
                    ));
                }
            }
            for (field, got) in [("container_id", id), ("container_title", title)] {
                if let Some(w) = want.get(field) {
                    let w = resolve_value(w, aliases);
                    if w != got.as_str() {
                        return Err(format!("section {i} {field} `{got}`, expected {w}"));
                    }
                }
            }
        }
        let rows = want["rows"].as_array().unwrap();
        let got_ids: Vec<&str> = section.rows.iter().map(|r| r.id.as_str()).collect();
        if rows.len() != section.rows.len() {
            return Err(format!(
                "section {i} has rows {got_ids:?}, expected {} rows",
                rows.len()
            ));
        }
        for (w, r) in rows.iter().zip(&section.rows) {
            let r = row_json(r);
            for (field, value) in w.as_object().unwrap() {
                let value = resolve_value(value, aliases);
                if r[field] != value {
                    return Err(format!(
                        "section {i} row {} field {field} = {}, expected {value}",
                        r["id"], r[field]
                    ));
                }
            }
        }
    }
    Ok(())
}

/// 按字段筛出的行，按显示顺序比较开始日；可把第一行的 ID 存成别名。
fn check_dates(
    step: &Value,
    filter: &Value,
    got: &[Section],
    aliases: &mut Aliases,
) -> Result<(), String> {
    let rows: Vec<Value> = got
        .iter()
        .flat_map(|s| s.rows.iter())
        .map(row_json)
        .filter(|r| {
            filter
                .as_object()
                .unwrap()
                .iter()
                .all(|(k, v)| r[k] == resolve_value(v, aliases))
        })
        .collect();
    let dates: Vec<Value> = rows.iter().map(|r| r["start_date"].clone()).collect();
    let want = step["expect_dates"].as_array().unwrap();
    if &dates != want {
        return Err(format!(
            "rows where {filter} start on {dates:?}, expected {want:?}"
        ));
    }
    if let Some(name) = step.get("save_first_id_as") {
        let id = rows.first().ok_or("no row to save")?["id"]
            .as_str()
            .unwrap();
        aliases.insert(str_of(name).to_owned(), id.to_owned());
    }
    Ok(())
}

fn view_of(name: &str) -> Result<View, String> {
    View::parse(name).ok_or_else(|| format!("unknown view `{name}`"))
}

/// `$a` 换成保存的 ID；`project:$p` 这类键里的别名也换。
fn resolve(token: &str, aliases: &Aliases) -> String {
    if let Some((prefix, alias)) = token.split_once(":$") {
        if let Some(id) = aliases.get(alias) {
            return format!("{prefix}:{id}");
        }
    }
    token
        .strip_prefix('$')
        .and_then(|k| aliases.get(k))
        .cloned()
        .unwrap_or_else(|| token.to_owned())
}

fn resolve_value(v: &Value, aliases: &Aliases) -> Value {
    match v {
        Value::String(s) => Value::String(resolve(s, aliases)),
        Value::Array(a) => Value::Array(a.iter().map(|x| resolve_value(x, aliases)).collect()),
        Value::Object(o) => Value::Object(
            o.iter()
                .map(|(k, v)| (k.clone(), resolve_value(v, aliases)))
                .collect(),
        ),
        other => other.clone(),
    }
}

fn str_of(v: &Value) -> &str {
    v.as_str()
        .unwrap_or_else(|| panic!("expected string, got {v}"))
}

/// 模拟的系统：先取消、再按同一标识符更新、再补；新增超过 `accept` 的被拒（权限被拒时为 0）。
fn hand_to_system(system: &mut Vec<PendingReminder>, plan: &ReminderPlan, accept: usize) {
    system.retain(|p| !plan.remove.contains(&p.key));
    for e in &plan.update {
        if let Some(p) = system.iter_mut().find(|p| p.key == e.key) {
            p.fire = e.fire.clone();
            p.title = e.title.clone();
        }
    }
    for e in plan.add.iter().take(accept) {
        system.push(PendingReminder {
            key: e.key.clone(),
            fire: e.fire.clone(),
            title: e.title.clone(),
        });
    }
}

fn entry_json(e: &ReminderEntry) -> Value {
    serde_json::json!({
        "key": e.key, "item_id": e.item_id, "template_id": e.template_id,
        "rule_id": e.rule_id, "occurrence_date": e.occurrence_date,
        "title": e.title, "fire": e.fire, "fire_utc": e.fire_utc,
    })
}

fn check_plan(step: &Value, plan: &ReminderPlan, aliases: &mut Aliases) -> Result<(), String> {
    let got = serde_json::json!({
        "remove": plan.remove,
        "desired_count": plan.desired_count,
        "covered": plan.covered,
        "uncovered_count": plan.uncovered_count,
        "earliest_uncovered": plan.earliest_uncovered,
        "beyond_capacity": plan.beyond_capacity,
        "earliest_beyond_capacity": plan.earliest_beyond_capacity,
        "missed_count": plan.missed_count,
        "earliest_missed": plan.earliest_missed,
    });
    for (field, want) in step["expect_plan"].as_object().unwrap() {
        let want = resolve_value(want, aliases);
        match field.as_str() {
            "add" | "update" => {
                let entries = if field == "add" {
                    &plan.add
                } else {
                    &plan.update
                };
                let want = want.as_array().unwrap();
                if want.len() != entries.len() {
                    let keys: Vec<&str> = entries.iter().map(|e| e.key.as_str()).collect();
                    return Err(format!(
                        "plan {field} {keys:?}, expected {} entries",
                        want.len()
                    ));
                }
                for (i, (w, e)) in want.iter().zip(entries).enumerate() {
                    let e = entry_json(e);
                    for (k, v) in w.as_object().unwrap() {
                        if &e[k] != v {
                            return Err(format!("plan {field}[{i}].{k} = {}, expected {v}", e[k]));
                        }
                    }
                }
            }
            "beyond_capacity_at_least" => {
                if (plan.beyond_capacity as u64) < want.as_u64().unwrap() {
                    return Err(format!("beyond_capacity {}", plan.beyond_capacity));
                }
            }
            _ => {
                if got[field] != want {
                    return Err(format!("plan {field} {}, expected {want}", got[field]));
                }
            }
        }
    }
    if let Some(names) = step.get("save_added_keys_as") {
        for (name, e) in names.as_array().unwrap().iter().zip(&plan.add) {
            aliases.insert(str_of(name).to_owned(), e.key.clone());
        }
    }
    Ok(())
}

/// 候选的字段，和绑定（FfiDateCandidate）的字符串一致。
fn candidate_json(c: &DateCandidate) -> Value {
    let (when, day) = match &c.when {
        ParsedWhen::On(d) => ("on", Some(d.clone())),
        ParsedWhen::Evening => ("evening", None),
        ParsedWhen::Someday => ("someday", None),
        ParsedWhen::Anytime => ("anytime", None),
    };
    let label = match c.label {
        CandidateLabel::Today => "today",
        CandidateLabel::Tomorrow => "tomorrow",
        CandidateLabel::Evening => "evening",
        CandidateLabel::Someday => "someday",
        CandidateLabel::Anytime => "anytime",
        CandidateLabel::Date => "date",
        CandidateLabel::Offset { .. } => "offset",
    };
    serde_json::json!({
        "when": when, "day": day, "time": c.time, "label": label,
        "text": c.text, "time_ignored": c.time_ignored,
    })
}

fn check_candidates(step: &Value, list: &[DateCandidate]) -> Result<(), String> {
    let got: Vec<Value> = list.iter().map(candidate_json).collect();
    let partial = |want: &Value, got: &Value| {
        want.as_object()
            .unwrap()
            .iter()
            .all(|(k, v)| got.get(k) == Some(v))
    };
    if let Some(want) = step.get("expect").and_then(Value::as_array) {
        if want.len() != got.len() || !want.iter().zip(&got).all(|(w, g)| partial(w, g)) {
            return Err(format!("candidates {got:?}, expected {want:?}"));
        }
    }
    if let Some(want) = step.get("expect_first") {
        if !got.first().is_some_and(|g| partial(want, g)) {
            return Err(format!(
                "first candidate {:?}, expected {want}",
                got.first()
            ));
        }
    }
    Ok(())
}

fn window_of(w: &Value) -> errand_core::WindowState {
    let f = |k: &str| w[k].as_f64().unwrap_or_else(|| panic!("window {k}"));
    errand_core::WindowState {
        view: str_of(&w["view"]).to_owned(),
        x: f("x"),
        y: f("y"),
        width: f("width"),
        height: f("height"),
        screen: w["screen"].as_str().map(str::to_owned),
        sidebar_hidden: w["sidebar_hidden"].as_bool().unwrap(),
        sidebar_width: f("sidebar_width"),
    }
}

fn window_json(w: &errand_core::WindowState) -> Value {
    serde_json::json!({
        "view": w.view, "x": w.x, "y": w.y, "width": w.width, "height": w.height,
        "screen": w.screen, "sidebar_hidden": w.sidebar_hidden, "sidebar_width": w.sidebar_width,
    })
}
