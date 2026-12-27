//! 拷贝为纯文本、JSON（N30，Things 3.26 的 Edit › Copy As）。JSON 的样子照 Things URL scheme 的 `json` 命令
//! （文章 2803573「Describing Things objects in JSON」），纯文本的样子见 `copy_as.rs`。D = 2026-12-18（星期五）。

mod support;

use errand_core::quick_entry::UrlOutcome;
use errand_core::{
    Command, Core, CreateTarget, ErrorCode, ListTarget, ManualClock, RepeatMode, RepeatSpec,
    WhenInput,
};
use rusqlite::Connection;
use serde_json::{json, Value};
use support::*;

struct Lib {
    _dir: tempfile::TempDir,
    path: std::path::PathBuf,
    core: Core,
}

/// 库在文件里：测试把创建、完成时间写成固定的值。
fn lib() -> Lib {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("errand.sqlite");
    let core = Core::open(&path, ManualClock::new(D)).unwrap();
    Lib {
        _dir: dir,
        path,
        core,
    }
}

impl Lib {
    /// 全部项的创建时间 2026-12-01T08:30:00Z，关闭时间 2026-12-02T09:00:05Z。
    fn stamp(&self) {
        Connection::open(&self.path)
            .unwrap()
            .execute_batch(
                "UPDATE items SET created_at = 1796113800000;
                 UPDATE items SET closed_at = 1796202005000 WHERE closed_at IS NOT NULL;",
            )
            .unwrap();
    }

    fn json(&self, ids: &[&String]) -> Value {
        self.stamp();
        serde_json::from_str(&self.core.copy_as_json(&support::ids(ids)).unwrap()).unwrap()
    }

    fn text(&self, ids: &[&String]) -> String {
        self.core
            .copy_as_text(&support::ids(ids), "Deadline: ")
            .unwrap()
    }
}

const CREATED: &str = "2026-12-01T08:30:00Z";
const CLOSED: &str = "2026-12-02T09:00:05Z";

fn notes(core: &Core, id: &str, notes: &str) {
    run(
        core,
        Command::Edit {
            id: id.into(),
            title: None,
            notes: Some(notes.into()),
        },
    );
}

fn checklist(core: &Core, id: &str, titles: &[&str]) {
    run(
        core,
        Command::AddChecklist {
            item: id.into(),
            after: None,
            titles: titles.iter().map(|t| t.to_string()).collect(),
        },
    );
}

fn check_off(core: &Core, id: &str, n: usize) {
    let item = core.checklist(id).unwrap()[n].id.clone();
    run(core, Command::ToggleChecklist { id: item });
}

fn tag(core: &Core, title: &str, on: &[&String]) {
    let tag = run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    run(
        core,
        Command::SetTags {
            ids: ids(on),
            add: vec![tag],
            remove: vec![],
        },
    );
}

fn repeat(core: &Core, id: &str, rrule: &str, lead_days: Option<i64>) {
    run(
        core,
        Command::SetRepeat {
            id: id.into(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: rrule.into(),
                anchor: None,
                lead_days,
                reminder_time: Some("09:00".into()),
            },
        },
    );
}

/// 罗马度假：项目自己的备注、标签、截止日，不在分组里的任务，两个分组（空的也在），勾掉的和取消的任务。
fn rome(core: &Core) -> String {
    let family = area(core, "家庭");
    let p = project(core, "罗马度假");
    move_to(core, &[&p], ListTarget::Area(family));
    notes(core, &p, "八月的某个时候。");
    deadline(core, &[&p], "2027-08-01");
    tag(core, "旅行", &[&p]);
    let ask = new_in(
        core,
        "借 Sarah 的旅行指南",
        CreateTarget::Project(p.clone()),
    );
    let sights = heading(core, &p, "景点");
    heading(core, &p, "空分组");
    let colosseum = new_in(core, "斗兽场", CreateTarget::Heading(sights.clone()));
    notes(core, &colosseum, "12€\n\n提前订");
    let research = new_in(core, "查资料", CreateTarget::Heading(sights));
    checklist(core, &research, &["酒店", "机场交通"]);
    check_off(core, &research, 0);
    deadline(core, &[&research], "2026-12-25");
    complete(core, &[&ask]);
    cancel(core, &[&colosseum]);
    p
}

// ---- JSON ----

#[test]
fn a_bare_inbox_todo_has_only_its_title_and_creation_date() {
    let l = lib();
    let a = inbox_todo(&l.core, "买牛奶 🥛 \"两盒\"");
    assert_eq!(
        l.json(&[&a]),
        json!([{ "type": "to-do", "attributes": {
            "title": "买牛奶 🥛 \"两盒\"", "creation-date": CREATED } }])
    );
}

#[test]
fn a_todo_carries_every_field_things_has_a_name_for() {
    let l = lib();
    let work = area(&l.core, "工作");
    let a = new_in(&l.core, "交报告", CreateTarget::Area(work));
    notes(&l.core, &a, "第一行\n第二行");
    on(&l.core, &[&a], "2026-12-21");
    set_reminder(&l.core, &a, "14:00");
    deadline(&l.core, &[&a], "2026-12-25");
    tag(&l.core, "急", &[&a]);
    tag(&l.core, "写作", &[&a]);
    checklist(&l.core, &a, &["草稿", "校对"]);
    check_off(&l.core, &a, 0);
    assert_eq!(
        l.json(&[&a]),
        json!([{ "type": "to-do", "attributes": {
            "title": "交报告",
            "notes": "第一行\n第二行",
            "when": "2026-12-21@14:00",
            "deadline": "2026-12-25",
            "tags": ["急", "写作"],
            "checklist-items": [
                { "type": "checklist-item", "attributes": { "title": "草稿", "completed": true } },
                { "type": "checklist-item", "attributes": { "title": "校对" } },
            ],
            "list": "工作",
            "creation-date": CREATED,
        } }])
    );
}

/// 收件箱不写 `when`（Things：没有 when 也没有 list 的进收件箱）；其余都写，今晚是 `evening`，日期写成那一天。
#[test]
fn when_uses_things_words() {
    let l = lib();
    let [inbox, any, some, today, evening, bell] =
        ["a", "b", "c", "d", "e", "f"].map(|t| inbox_todo(&l.core, t));
    set_when(&l.core, &[&any], WhenInput::Anytime);
    set_when(&l.core, &[&some], WhenInput::Someday);
    on(&l.core, &[&today], D);
    set_when(&l.core, &[&evening, &bell], WhenInput::Evening);
    set_reminder(&l.core, &bell, "18:30");
    let got = l.json(&[&inbox, &any, &some, &today, &evening, &bell]);
    let whens: Vec<&Value> = got
        .as_array()
        .unwrap()
        .iter()
        .map(|o| &o["attributes"]["when"])
        .collect();
    assert_eq!(
        whens,
        [
            &Value::Null,
            &json!("anytime"),
            &json!("someday"),
            &json!("2026-12-18"),
            &json!("evening"),
            &json!("evening@18:30")
        ]
    );
}

#[test]
fn a_project_has_its_todos_and_headings_in_page_order() {
    let l = lib();
    let p = rome(&l.core);
    assert_eq!(
        l.json(&[&p]),
        json!([{ "type": "project", "attributes": {
            "title": "罗马度假",
            "notes": "八月的某个时候。",
            "when": "anytime",
            "deadline": "2027-08-01",
            "tags": ["旅行"],
            "area": "家庭",
            "creation-date": CREATED,
            "items": [
                { "type": "to-do", "attributes": { "title": "借 Sarah 的旅行指南", "when": "anytime",
                    "completed": true, "creation-date": CREATED, "completion-date": CLOSED } },
                { "type": "heading", "attributes": { "title": "景点" } },
                { "type": "to-do", "attributes": { "title": "斗兽场", "notes": "12€\n\n提前订", "when": "anytime",
                    "canceled": true, "creation-date": CREATED, "completion-date": CLOSED } },
                { "type": "to-do", "attributes": { "title": "查资料", "when": "anytime", "deadline": "2026-12-25",
                    "checklist-items": [
                        { "type": "checklist-item", "attributes": { "title": "酒店", "completed": true } },
                        { "type": "checklist-item", "attributes": { "title": "机场交通" } },
                    ],
                    "creation-date": CREATED } },
                { "type": "heading", "attributes": { "title": "空分组" } },
            ],
        } }])
    );
}

/// 单独拷贝项目里的任务：写它的项目和分组；项目里的任务（`items`）不写，Things 忽略它们。
#[test]
fn a_todo_from_a_project_names_its_project_and_heading() {
    let l = lib();
    let p = project(&l.core, "罗马度假");
    let h = heading(&l.core, &p, "景点");
    let a = new_in(&l.core, "斗兽场", CreateTarget::Heading(h));
    let got = l.json(&[&a]);
    let attributes = &got[0]["attributes"];
    assert_eq!(attributes["list"], "罗马度假");
    assert_eq!(attributes["heading"], "景点");
}

/// 日志里的任务、已归档的分组也在（Things 的 heading 有 `archived`）；垃圾箱里的不在；以后的项排在现在的后面。
#[test]
fn a_project_includes_logged_todos_and_archived_headings_but_not_the_trash() {
    let l = lib();
    let p = project(&l.core, "装修");
    let later = new_in(&l.core, "以后", CreateTarget::Project(p.clone()));
    let logged = new_in(&l.core, "量尺寸", CreateTarget::Project(p.clone()));
    let gone = new_in(&l.core, "删掉的", CreateTarget::Project(p.clone()));
    let h = heading(&l.core, &p, "厨房");
    let tiles = new_in(&l.core, "选瓷砖", CreateTarget::Heading(h.clone()));
    set_when(&l.core, &[&later], WhenInput::Someday);
    complete(&l.core, &[&logged, &tiles]);
    run(
        &l.core,
        Command::ArchiveHeading {
            id: h,
            remaining: None,
        },
    );
    run(&l.core, Command::LogCompleted);
    delete(&l.core, &[&gone]);
    let got = l.json(&[&p]);
    let items: Vec<(&str, &Value)> = got[0]["attributes"]["items"]
        .as_array()
        .unwrap()
        .iter()
        .map(|o| {
            (
                o["attributes"]["title"].as_str().unwrap(),
                &o["attributes"]["archived"],
            )
        })
        .collect();
    assert_eq!(
        items,
        [
            ("量尺寸", &Value::Null),
            ("以后", &Value::Null),
            ("厨房", &json!(true)),
            ("选瓷砖", &Value::Null)
        ]
    );
}

#[test]
fn several_items_are_one_array_in_the_given_order() {
    let l = lib();
    let a = inbox_todo(&l.core, "a");
    let p = project(&l.core, "p");
    let b = inbox_todo(&l.core, "b");
    let got = l.json(&[&b, &p, &a]);
    let kinds: Vec<(&str, &str)> = got
        .as_array()
        .unwrap()
        .iter()
        .map(|o| {
            (
                o["type"].as_str().unwrap(),
                o["attributes"]["title"].as_str().unwrap(),
            )
        })
        .collect();
    assert_eq!(kinds, [("to-do", "b"), ("project", "p"), ("to-do", "a")]);
    assert!(got[1]["attributes"].get("items").is_none(), "empty project");
}

/// 分行缩进，字段的先后和文章里的例子一样；中文照原样写，不转义。
#[test]
fn the_json_text_is_indented_and_keeps_unicode() {
    let l = lib();
    let a = inbox_todo(&l.core, "买牛奶");
    l.stamp();
    assert_eq!(
        l.core.copy_as_json(&ids(&[&a])).unwrap(),
        format!(
            "[\n  {{\n    \"type\": \"to-do\",\n    \"attributes\": {{\n      \"title\": \"买牛奶\",\n      \"creation-date\": \"{CREATED}\"\n    }}\n  }}\n]"
        )
    );
}

// ---- 纯文本 ----

#[test]
fn a_todo_as_text_is_its_title_notes_checklist_and_deadline() {
    let l = lib();
    let a = inbox_todo(&l.core, "交报告");
    assert_eq!(l.text(&[&a]), "交报告");
    notes(&l.core, &a, "第一行\n第二行");
    checklist(&l.core, &a, &["草稿", "校对"]);
    check_off(&l.core, &a, 0);
    deadline(&l.core, &[&a], "2026-12-25");
    assert_eq!(
        l.text(&[&a]),
        "交报告\n第一行\n第二行\n- [x] 草稿\n- [ ] 校对\nDeadline: 2026-12-25"
    );
}

#[test]
fn a_project_as_text_lists_its_todos_under_their_headings() {
    let l = lib();
    let p = rome(&l.core);
    assert_eq!(
        l.text(&[&p]),
        "罗马度假\n八月的某个时候。\nDeadline: 2027-08-01\n\n\
         - [x] 借 Sarah 的旅行指南\n\n\
         景点\n\
         - [x] 斗兽场\n  12€\n\n  提前订\n\
         - [ ] 查资料\n  - [x] 酒店\n  - [ ] 机场交通\n  Deadline: 2026-12-25\n\n\
         空分组"
    );
}

/// 几项之间空一行；没有标题的项只写有的那些行。
#[test]
fn several_items_as_text_are_blocks_with_a_blank_line_between() {
    let l = lib();
    let a = inbox_todo(&l.core, "买面包");
    let b = inbox_todo(&l.core, "交报告");
    let blank = inbox_todo(&l.core, "x");
    notes(&l.core, &a, "全麦");
    run(
        &l.core,
        Command::Edit {
            id: blank.clone(),
            title: Some(String::new()),
            notes: Some("只有备注".into()),
        },
    );
    assert_eq!(
        l.text(&[&b, &a, &blank]),
        "交报告\n\n买面包\n全麦\n\n只有备注"
    );
}

// ---- 列表里的注（N31）----

/// 「准备」分组里一条注、一个任务，分组外一条注。
fn project_with_notes(core: &Core) -> (String, String) {
    let p = project(core, "搬家");
    let note = |title: &str, body: &str, target| {
        run(
            core,
            Command::CreateNote(errand_core::NewTodo {
                title: title.into(),
                notes: body.into(),
                target,
                after: None,
            }),
        )
        .created_id()
        .unwrap()
    };
    note("先看这里", "", CreateTarget::Project(p.clone()));
    let h = run(
        core,
        Command::CreateHeading {
            project: p.clone(),
            title: "准备".into(),
        },
    )
    .created_id()
    .unwrap();
    new_in(core, "打包", CreateTarget::Heading(h.clone()));
    let n = note(
        "搬家公司",
        "电话 123\n\n周末不上班",
        CreateTarget::Heading(h),
    );
    (p, n)
}

/// Things 公布的 JSON 只有任务、项目、分组标题、清单项；它的解码器遇到别的 `type` 会拒收整个数组，不认识的
/// 字段则略过。所以注写成 `to-do`，另加 `note: true`。
#[test]
fn a_note_as_json_is_a_todo_marked_as_a_note() {
    let l = lib();
    let (p, n) = project_with_notes(&l.core);
    assert_eq!(
        l.json(&[&n]),
        json!([{ "type": "to-do", "attributes": {
            "title": "搬家公司", "note": true, "notes": "电话 123\n\n周末不上班", "when": "anytime",
            "list": "搬家", "heading": "准备", "creation-date": CREATED } }])
    );
    let project = l.json(&[&p]);
    let items = project[0]["attributes"]["items"].as_array().unwrap();
    let marks: Vec<_> = items
        .iter()
        .map(|i| {
            let a = &i["attributes"];
            (a["title"].as_str().unwrap(), a.get("note").is_some())
        })
        .collect();
    assert_eq!(
        marks,
        [
            ("先看这里", true),
            ("准备", false),
            ("打包", false),
            ("搬家公司", true)
        ]
    );
}

/// 注没有勾选框；项目里用 `- ` 开头，和任务、分组标题都分得开。
#[test]
fn a_note_as_text_has_no_checkbox() {
    let l = lib();
    let (p, n) = project_with_notes(&l.core);
    assert_eq!(l.text(&[&n]), "搬家公司\n电话 123\n\n周末不上班");
    assert_eq!(
        l.text(&[&p]),
        "搬家\n\n- 先看这里\n\n准备\n- [ ] 打包\n- 搬家公司\n  电话 123\n\n  周末不上班"
    );
}

// ---- 重复 ----

/// 计划里的预测行（`模板ID@期次`）是那一期的日子；模板是它下一期的日子（「重复」列表里写的那一天）。
/// 更新说明：「Fixed an issue where an incorrect deadline date could be included when copying a repeating to-do as text」。
#[test]
fn repeating_items_carry_the_dates_of_their_occurrence() {
    let l = lib();
    let t = anytime(&l.core, "例会");
    repeat(&l.core, &t, "FREQ=WEEKLY;BYDAY=MO", Some(2));
    let second = format!("{t}@2026-12-28");
    let got = l.json(&[&t, &second]);
    let dates: Vec<(&Value, &Value)> = got
        .as_array()
        .unwrap()
        .iter()
        .map(|o| (&o["attributes"]["when"], &o["attributes"]["deadline"]))
        .collect();
    assert_eq!(
        dates,
        [
            (&json!("2026-12-19@09:00"), &json!("2026-12-21")),
            (&json!("2026-12-26@09:00"), &json!("2026-12-28"))
        ]
    );
    assert_eq!(l.text(&[&second]), "例会\nDeadline: 2026-12-28");
    run(&l.core, Command::PauseRepeat { ids: ids(&[&t]) });
    let paused = &l.json(&[&t])[0]["attributes"];
    assert_eq!(paused["when"], "anytime", "no next day while it is paused");
    assert_eq!(paused.get("deadline"), None);
}

#[test]
fn an_unknown_or_erased_item_is_not_found() {
    let l = lib();
    let a = inbox_todo(&l.core, "a");
    let gone = inbox_todo(&l.core, "b");
    delete(&l.core, &[&gone]);
    assert_eq!(
        l.text(&[&gone]),
        "b",
        "still there while it is in the trash"
    );
    run(&l.core, Command::EmptyTrash);
    for id in ["nope", "nope@2026-12-28", gone.as_str()] {
        let ids = vec![a.clone(), id.to_owned()];
        let err = l.core.copy_as_json(&ids).unwrap_err();
        assert_eq!(err.code(), ErrorCode::NotFound, "{id}");
        let err = l.core.copy_as_text(&ids, "").unwrap_err();
        assert_eq!(err.code(), ErrorCode::NotFound, "{id}");
    }
}

// ---- errand://copy（N37，`errand copy`）----

const LABEL: &str = "Deadline: ";

fn copy(core: &Core, format: &str, id: &str) -> String {
    let url = format!("errand://copy?as={format}&id={id}");
    match core.answer_url(&url, LABEL) {
        Ok(UrlOutcome::Text { text }) => text,
        other => panic!("{url}: {other:?}"),
    }
}

/// 和「拷贝为」同一段文字；只读，不用打开「允许外部添加」。
#[test]
fn the_copy_url_gives_what_copy_as_gives() {
    let l = lib();
    let p = project(&l.core, "罗马度假");
    let a = new_in(&l.core, "订机票", CreateTarget::Project(p.clone()));
    deadline(&l.core, &[&a], "2026-12-25");
    for id in [&a, &p] {
        let ids = ids(&[id]);
        assert_eq!(
            copy(&l.core, "text", id),
            l.core.copy_as_text(&ids, LABEL).unwrap()
        );
        assert_eq!(
            copy(&l.core, "json", id),
            l.core.copy_as_json(&ids).unwrap()
        );
        assert_eq!(copy(&l.core, "link", id), format!("errand://show?id={id}"));
    }
    assert_eq!(copy(&l.core, "text", &a), "订机票\nDeadline: 2026-12-25");
}

/// `id` 和 `show?id=` 一样，也可以是一个列表：里面的每一项，按显示的顺序，和全选再拷贝一样。
#[test]
fn a_list_copies_every_item_in_it_in_order() {
    let l = lib();
    let core = &l.core;
    let work = area(core, "工作");
    let today = new_in(core, "今天的", CreateTarget::Today);
    let evening = new_in(core, "今晚的", CreateTarget::Evening);
    let day = inbox_todo(core, "24 号的");
    on(core, &[&day], "2026-12-24");
    let tomorrow = inbox_todo(core, "明天的");
    on(core, &[&tomorrow], "2026-12-19");
    let p = project(core, "搬家");
    let packed = new_in(core, "打包", CreateTarget::Project(p.clone()));
    let in_area = new_in(core, "写周报", CreateTarget::Area(work.clone()));
    let tag = run(
        core,
        Command::CreateTag {
            title: "急".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    run(
        core,
        Command::SetTags {
            ids: ids(&[&today, &packed]),
            add: vec![tag.clone()],
            remove: vec![],
        },
    );
    let done = project(core, "修好的");
    complete(core, &[&done]);
    run(core, Command::LogCompleted);
    let gone = inbox_todo(core, "不要的");
    delete(core, &[&gone]);
    let repeating = anytime(core, "例会");
    repeat(core, &repeating, "FREQ=YEARLY;BYMONTH=6;BYMONTHDAY=1", None);

    let cases: [(&str, Vec<&str>); 11] = [
        ("inbox", vec![]),
        ("today", vec![&today, &evening]),
        ("tomorrow", vec![&tomorrow]),
        ("2026-12-24", vec![&day]),
        ("trash", vec![&gone]),
        ("repeating", vec![&repeating]),
        ("all-projects", vec![&p, &done]),
        ("logged-projects", vec![&done]),
        ("notes", vec![]),
        (&work, vec![&in_area]),
        (&tag, vec![&today, &packed]),
    ];
    for (id, items) in &cases {
        let ids: Vec<String> = items.iter().map(|s| s.to_string()).collect();
        let text = l.core.copy_as_text(&ids, LABEL).unwrap();
        assert_eq!(copy(core, "text", id), text, "{id}");
        let json = l.core.copy_as_json(&ids).unwrap();
        assert_eq!(copy(core, "json", id), json, "{id}");
    }
    assert_eq!(copy(core, "text", "inbox"), "");
    assert_eq!(copy(core, "json", "inbox"), "[]");
    // 每个内置列表都能拷贝。
    for id in ["upcoming", "anytime", "someday", "logbook", "deadlines"] {
        copy(core, "text", id);
    }
    for (id, link) in [
        ("today", "today"),
        ("all_projects", "all-projects"),
        ("logged-projects", "logged-projects"),
        ("day:2026-12-24", "2026-12-24"),
        (work.as_str(), work.as_str()),
        (tag.as_str(), tag.as_str()),
    ] {
        let url = copy(core, "link", id);
        assert_eq!(url, format!("errand://show?id={link}"));
        core.open_url(&url).unwrap();
    }
}

/// 领域里「隐藏以后的项」打开时，拷贝到的和看到的一样。
#[test]
fn an_area_leaves_out_the_later_items_the_app_hides() {
    let l = lib();
    let work = area(&l.core, "工作");
    new_in(&l.core, "现在的", CreateTarget::Area(work.clone()));
    let later = new_in(&l.core, "以后的", CreateTarget::Area(work.clone()));
    set_when(&l.core, &[&later], WhenInput::Someday);
    assert_eq!(copy(&l.core, "text", &work), "现在的\n\n以后的");
    l.core.set_hide_later(true).unwrap();
    assert_eq!(copy(&l.core, "text", &work), "现在的");
}

/// 计划里的一期：文字是那一期的日子，链接是它的模板，和界面里的「拷贝链接」一样。
#[test]
fn a_forecast_row_copies_its_dates_and_links_to_the_template() {
    let l = lib();
    let t = anytime(&l.core, "例会");
    repeat(&l.core, &t, "FREQ=WEEKLY;BYDAY=MO", Some(2));
    let second = format!("{t}@2026-12-28");
    assert_eq!(copy(&l.core, "text", &second), "例会\nDeadline: 2026-12-28");
    let link = format!("errand://show?id={t}");
    assert_eq!(copy(&l.core, "link", &second), link);
    // 普通任务没有期次，写错的日子也不是一期。
    let plain = anytime(&l.core, "a");
    for id in [format!("{plain}@2026-12-28"), format!("{t}@someday")] {
        let url = format!("errand://copy?as=link&id={id}");
        let err = l.core.answer_url(&url, LABEL).unwrap_err();
        assert_eq!(err.code(), ErrorCode::NotFound, "{id}");
    }
}

#[test]
fn a_bad_copy_url_says_what_is_wrong() {
    let l = lib();
    let gone = inbox_todo(&l.core, "b");
    delete(&l.core, &[&gone]);
    run(&l.core, Command::EmptyTrash);
    for (query, code) in [
        ("as=text&id=nope", ErrorCode::NotFound),
        ("as=link&id=nope", ErrorCode::NotFound),
        ("as=json&id=2026-12-01", ErrorCode::InvalidArgument),
        ("as=html&id=today", ErrorCode::InvalidArgument),
        ("id=today", ErrorCode::InvalidArgument),
        ("as=text", ErrorCode::InvalidArgument),
        ("as=text&id=today&when=fri", ErrorCode::InvalidArgument),
    ] {
        let err = l
            .core
            .answer_url(&format!("errand://copy?{query}"), LABEL)
            .unwrap_err();
        assert_eq!(err.code(), code, "{query}: {err}");
    }
    for format in ["text", "json", "link"] {
        let url = format!("errand://copy?as={format}&id={gone}");
        let err = l.core.answer_url(&url, LABEL).unwrap_err();
        assert_eq!(
            err.code(),
            ErrorCode::NotFound,
            "{format} of an erased item"
        );
    }
    // 从网页、备注里点开的链接没有地方放这段文字：不认。
    let err = l
        .core
        .open_url("errand://copy?as=text&id=today")
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
}
