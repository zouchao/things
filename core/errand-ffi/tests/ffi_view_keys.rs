//! N60 Stage 4b：视图键入参的行为钉子。
//!
//! 四个边界（`query` / `view` / `list_page` / `FfiOrderList` 的组）在类型化**之前**先在这里
//! 逐条钉住：合法的键给什么行、非法的键给什么错误码。类型化之后同一批断言必须逐条不变，
//! 只有「值本身在类型里写不出来」的那几条才允许按 N57/N58 的原则处理（就地注释＋报告逐条列出）。
//!
//! 键的构造走本文件自己的 `legacy` 拼写函数（和 ViewID.description 一致），所以类型化后
//! 只换调用点的表示，断言一个字不动。

use std::sync::Arc;

use errand_ffi::{ErrandCore, FfiCommand, FfiCreateTarget, FfiError, FfiOrderList};

const TODAY: &str = "2026-12-18";

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap()
}

fn code(err: FfiError) -> String {
    match err {
        FfiError::Failed { code, .. } => code,
    }
}

fn run(core: &ErrandCore, command: FfiCommand) -> String {
    core.execute(command, vec![])
        .unwrap()
        .created_id
        .expect("command created something")
}

fn create(core: &ErrandCore, title: &str, target: FfiCreateTarget) -> String {
    run(
        core,
        FfiCommand::Create {
            title: title.into(),
            notes: String::new(),
            target,
            after: None,
        },
    )
}

fn project(core: &ErrandCore, title: &str, area: Option<String>) -> String {
    run(
        core,
        FfiCommand::CreateProject {
            title: title.into(),
            notes: String::new(),
            area,
        },
    )
}

fn area(core: &ErrandCore, title: &str) -> String {
    run(
        core,
        FfiCommand::CreateArea {
            title: title.into(),
        },
    )
}

fn heading(core: &ErrandCore, project: &str, title: &str) -> String {
    run(
        core,
        FfiCommand::CreateHeading {
            project: project.into(),
            title: title.into(),
        },
    )
}

fn tag(core: &ErrandCore, title: &str) -> String {
    run(
        core,
        FfiCommand::CreateTag {
            title: title.into(),
            parent: None,
        },
    )
}

/// 一套固定的容器：领域、领域下的项目、项目里的分组标题、标签，各带一项。
struct Fixture {
    core: Arc<ErrandCore>,
    area: String,
    project: String,
    heading: String,
    tag: String,
    inbox: String,
    in_project: String,
    in_heading: String,
}

fn fixture() -> Fixture {
    let core = core();
    let a = area(&core, "生活");
    let p = project(&core, "搬家", Some(a.clone()));
    let h = heading(&core, &p, "打包");
    let t = tag(&core, "急");
    let inbox = create(&core, "买猫粮", FfiCreateTarget::Inbox);
    let in_project = create(&core, "找房子", FfiCreateTarget::Project { id: p.clone() });
    let in_heading = create(&core, "买纸箱", FfiCreateTarget::Heading { id: h.clone() });
    core.execute(
        FfiCommand::SetTags {
            ids: vec![inbox.clone()],
            add: vec![t.clone()],
            remove: vec![],
        },
        vec![],
    )
    .unwrap();
    Fixture {
        core,
        area: a,
        project: p,
        heading: h,
        tag: t,
        inbox,
        in_project,
        in_heading,
    }
}

fn page_ids(core: &ErrandCore, key: &str) -> Vec<String> {
    core.list_page(key.into(), vec![], false)
        .unwrap()
        .sections
        .into_iter()
        .flat_map(|s| s.rows.into_iter().map(|r| r.id))
        .collect()
}

fn view_ids(core: &ErrandCore, key: &str) -> Vec<String> {
    core.view(key.into())
        .unwrap()
        .into_iter()
        .flat_map(|s| s.rows.into_iter().map(|r| r.id))
        .collect()
}

// ---------------------------------------------------------------------------
// query：只认七个系统视图
// ---------------------------------------------------------------------------

#[test]
fn query_accepts_the_seven_system_views() {
    let f = fixture();
    for view in [
        "inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash",
    ] {
        assert!(f.core.query(view.into()).is_ok(), "{view} is a system view");
    }
    let rows = f.core.query("inbox".into()).unwrap();
    assert_eq!(
        rows.iter().map(|r| r.id.clone()).collect::<Vec<_>>(),
        vec![f.inbox.clone()]
    );
}

/// 现状：`query` 用 `View::parse`，容器键和列表页键一律 `invalid_argument`。
/// 类型化后这些值在 `FfiView` 里写不出来（七个变体之外没有别的），本用例按 N57 原则处理。
#[test]
fn query_rejects_every_key_that_is_not_a_system_view() {
    let f = fixture();
    for key in [
        format!("project:{}", f.project),
        format!("area:{}", f.area),
        format!("heading:{}", f.heading),
        format!("tag:{}", f.tag),
        format!("items:{}", f.inbox),
        "deadlines".into(),
        "tomorrow".into(),
        "day:2026-12-20".into(),
        "notes".into(),
        "logged_projects".into(),
        "repeating".into(),
        "all_projects".into(),
        "jira".into(),
        "project:".into(),
        String::new(),
        "no-such-view".into(),
        "TODAY".into(),
    ] {
        assert_eq!(
            code(f.core.query(key.clone()).unwrap_err()),
            "invalid_argument",
            "{key}"
        );
    }
}

// ---------------------------------------------------------------------------
// view：七个系统视图＋三种容器
// ---------------------------------------------------------------------------

#[test]
fn view_accepts_system_and_container_keys() {
    let f = fixture();
    for view in [
        "inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash",
    ] {
        assert!(f.core.view(view.into()).is_ok(), "{view}");
    }
    assert_eq!(
        view_ids(&f.core, &format!("project:{}", f.project)),
        vec![f.in_project.clone(), f.in_heading.clone()]
    );
    // 领域页列的是它下面的项目，不是任务。
    assert_eq!(
        view_ids(&f.core, &format!("area:{}", f.area)),
        vec![f.project.clone()]
    );
    assert_eq!(
        view_ids(&f.core, &format!("heading:{}", f.heading)),
        vec![f.in_heading.clone()]
    );
    assert_eq!(view_ids(&f.core, "inbox"), vec![f.inbox.clone()]);
}

/// 现状：`view` 的 `view_key` 只认系统视图和容器；列表页专属的键走 `unknown("view")`。
#[test]
fn view_rejects_page_only_and_unknown_keys() {
    let f = fixture();
    for key in [
        format!("tag:{}", f.tag),
        format!("items:{}", f.inbox),
        "deadlines".into(),
        "tomorrow".into(),
        "day:2026-12-20".into(),
        "notes".into(),
        "logged_projects".into(),
        "repeating".into(),
        "all_projects".into(),
        "jira".into(),
        String::new(),
        "nope".into(),
    ] {
        assert_eq!(
            code(f.core.view(key.clone()).unwrap_err()),
            "invalid_argument",
            "{key}"
        );
    }
}

/// 空 ID 是**合法输入校验**，不是「不认识的值」：类型化后 payload 仍可空，必须继续拒绝。
#[test]
fn view_rejects_an_empty_container_id() {
    let f = fixture();
    for key in ["project:", "area:", "heading:"] {
        assert_eq!(
            code(f.core.view(key.into()).unwrap_err()),
            "invalid_argument",
            "{key}"
        );
    }
    // 只有**空** ID 被拒。`project::` 的 ID 是 `":"`，是个合法键，核心去找这个不存在的项：not_found。
    assert_eq!(
        code(f.core.view("project::".into()).unwrap_err()),
        "not_found"
    );
    assert_eq!(
        code(f.core.view(":".into()).unwrap_err()),
        "invalid_argument"
    );
}

// ---------------------------------------------------------------------------
// list_page：视图键＋七种页面键
// ---------------------------------------------------------------------------

#[test]
fn list_page_accepts_view_keys_and_page_keys() {
    let f = fixture();
    assert_eq!(page_ids(&f.core, "inbox"), vec![f.inbox.clone()]);
    assert_eq!(
        page_ids(&f.core, &format!("project:{}", f.project)),
        vec![f.in_project.clone(), f.in_heading.clone()]
    );
    assert_eq!(
        page_ids(&f.core, &format!("tag:{}", f.tag)),
        vec![f.inbox.clone()]
    );
    assert_eq!(
        page_ids(&f.core, &format!("items:{},{}", f.in_heading, f.inbox)),
        vec![f.in_heading.clone(), f.inbox.clone()],
        "特殊列表按给定顺序"
    );
    for key in [
        "deadlines",
        "tomorrow",
        "notes",
        "logged_projects",
        "day:2026-12-20",
    ] {
        assert!(f.core.list_page(key.into(), vec![], false).is_ok(), "{key}");
    }
}

#[test]
fn list_page_rejects_an_empty_tag_id() {
    let f = fixture();
    assert_eq!(
        code(f.core.list_page("tag:".into(), vec![], false).unwrap_err()),
        "invalid_argument"
    );
}

#[test]
fn list_page_rejects_an_empty_container_id() {
    let f = fixture();
    for key in ["project:", "area:", "heading:"] {
        assert_eq!(
            code(f.core.list_page(key.into(), vec![], false).unwrap_err()),
            "invalid_argument",
            "{key}"
        );
    }
}

#[test]
fn list_page_rejects_an_unknown_key() {
    let f = fixture();
    for key in ["repeating", "all_projects", "jira", "", "nope", "tagx"] {
        assert_eq!(
            code(f.core.list_page(key.into(), vec![], false).unwrap_err()),
            "invalid_argument",
            "{key}"
        );
    }
}

/// 日期本身写错是核心拒的（`PageKey::On` → `parse_day`），不是 FFI 的键兜底：
/// 类型化后 `On{date}` 仍是 String，这条路必须一模一样。
#[test]
fn list_page_passes_a_bad_day_through_to_the_core() {
    let f = fixture();
    for day in ["day:bad", "day:", "day:2026-13-01", "day:2026-12-1"] {
        assert_eq!(
            code(f.core.list_page(day.into(), vec![], false).unwrap_err()),
            "invalid_argument",
            "{day}"
        );
    }
}

/// `items:` 的空段被过滤（`a,,b` == `a,b`）；全空就是空列表。核心对空 ID 数组也给一个空分组。
#[test]
fn list_page_drops_empty_item_segments() {
    let f = fixture();
    let both = format!("items:{},{}", f.inbox, f.in_heading);
    let spaced = format!("items:{},,{},", f.inbox, f.in_heading);
    assert_eq!(page_ids(&f.core, &both), page_ids(&f.core, &spaced));
    for key in ["items:", "items:,,", "items:,,,"] {
        let page = f.core.list_page(key.into(), vec![], false).unwrap();
        assert_eq!(page.sections.len(), 1, "{key} 仍给一个分组");
        assert!(page.sections[0].rows.is_empty(), "{key}");
    }
    assert!(page_ids(&f.core, "items:no-such-id").is_empty());
}

// ---------------------------------------------------------------------------
// FfiOrderList 的组：只接受领域和项目
// ---------------------------------------------------------------------------

fn reorder_group(core: &ErrandCore, id: &str, group: Option<String>) -> Result<(), FfiError> {
    core.execute(
        FfiCommand::Reorder {
            ids: vec![id.into()],
            list: FfiOrderList::AnytimeGroup { group },
            after: None,
            before: None,
        },
        vec![],
    )
    .map(|_| ())
}

#[test]
fn order_group_accepts_an_area_or_a_project() {
    let f = fixture();
    let loose = create(&f.core, "散项", FfiCreateTarget::Anytime);
    for group in [
        None,
        Some(format!("area:{}", f.area)),
        Some(format!("project:{}", f.project)),
    ] {
        assert!(
            reorder_group(&f.core, &loose, group.clone()).is_ok(),
            "{group:?}"
        );
    }
}

#[test]
fn order_group_rejects_a_heading_an_empty_id_and_nonsense() {
    let f = fixture();
    let loose = create(&f.core, "散项", FfiCreateTarget::Anytime);
    for group in [
        format!("heading:{}", f.heading),
        "area:".into(),
        "project:".into(),
        "heading:".into(),
        "nonsense".into(),
        String::new(),
        format!("tag:{}", f.tag),
    ] {
        assert_eq!(
            code(reorder_group(&f.core, &loose, Some(group.clone())).unwrap_err()),
            "invalid_argument",
            "{group}"
        );
    }
}
