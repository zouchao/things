//! N60 Stage 4b：视图键入参的行为钉子。
//!
//! 四个边界（`query` / `view` / `list_page` / `FfiOrderList` 的组）在类型化**之前**先在这里
//! 逐条钉住：合法的键给什么行、非法的键给什么错误码。类型化只换键的表示，断言逐条不变；
//! 「值本身在类型里写不出来」的那几条按 N57/N58 的原则就地注释，并在 N60-REPORT.md 里逐条列出。
//!
//! 每个变体到核心枚举的映射对照在 `ffi_typed_view_keys.rs`（旧解析器原样抄在那里）。

use std::sync::Arc;

use errand_ffi::{
    ErrandCore, FfiCommand, FfiCreateTarget, FfiError, FfiListKey, FfiOrderList, FfiPageKey,
    FfiView, FfiViewKey,
};

const TODAY: &str = "2026-12-18";

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap()
}

fn code(err: FfiError) -> String {
    match err {
        FfiError::Failed { code, .. } => code,
    }
}

/// 七个系统视图，顺序与 `FfiView` 的声明一致。
const SYSTEM: [FfiView; 7] = [
    FfiView::Inbox,
    FfiView::Today,
    FfiView::Upcoming,
    FfiView::Anytime,
    FfiView::Someday,
    FfiView::Logbook,
    FfiView::Trash,
];

fn sys(view: FfiView) -> FfiViewKey {
    FfiViewKey::System { view }
}

fn container(list: FfiListKey) -> FfiViewKey {
    FfiViewKey::List { key: list }
}

fn page_of_view(key: FfiViewKey) -> FfiPageKey {
    FfiPageKey::View { key }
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

fn page_ids(core: &ErrandCore, key: FfiPageKey) -> Vec<String> {
    core.list_page(key, vec![], false)
        .unwrap()
        .sections
        .into_iter()
        .flat_map(|s| s.rows.into_iter().map(|r| r.id))
        .collect()
}

fn view_ids(core: &ErrandCore, key: FfiViewKey) -> Vec<String> {
    core.view(key)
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
    for view in SYSTEM {
        assert!(f.core.query(view).is_ok(), "{view:?} is a system view");
    }
    let rows = f.core.query(FfiView::Inbox).unwrap();
    assert_eq!(
        rows.iter().map(|r| r.id.clone()).collect::<Vec<_>>(),
        vec![f.inbox.clone()]
    );
}

// N60：原来这里有 `query_rejects_every_key_that_is_not_a_system_view`，钉住 17 个写法
// （`project:<id>` / `area:<id>` / `heading:<id>` / `tag:<id>` / `items:<id>` / `deadlines` /
// `tomorrow` / `day:<日期>` / `notes` / `logged_projects` / `repeating` / `all_projects` /
// `jira` / `project:` / 空串 / `no-such-view` / `TODAY`）都返回 invalid_argument。
// `query` 现在收 `FfiView`，这 17 个值在类型里一个都写不出来，整条运行时兜底已删。
// 七个合法变体到核心 `View` 的逐个对照在 ffi_typed_view_keys.rs。

// ---------------------------------------------------------------------------
// view：七个系统视图＋三种容器
// ---------------------------------------------------------------------------

#[test]
fn view_accepts_system_and_container_keys() {
    let f = fixture();
    for view in SYSTEM {
        assert!(f.core.view(sys(view)).is_ok(), "{view:?}");
    }
    assert_eq!(
        view_ids(
            &f.core,
            container(FfiListKey::Project {
                id: f.project.clone()
            })
        ),
        vec![f.in_project.clone(), f.in_heading.clone()]
    );
    // 领域页列的是它下面的项目，不是任务。
    assert_eq!(
        view_ids(&f.core, container(FfiListKey::Area { id: f.area.clone() })),
        vec![f.project.clone()]
    );
    assert_eq!(
        view_ids(
            &f.core,
            container(FfiListKey::Heading {
                id: f.heading.clone()
            })
        ),
        vec![f.in_heading.clone()]
    );
    assert_eq!(
        view_ids(&f.core, sys(FfiView::Inbox)),
        vec![f.inbox.clone()]
    );
}

// N60：原来这里有 `view_rejects_page_only_and_unknown_keys`（`tag:` / `items:` / `deadlines` /
// `tomorrow` / `day:` / `notes` / `logged_projects` / `repeating` / `all_projects` / `jira` /
// 空串 / `nope` 共 12 个写法 → invalid_argument）。`view` 现在收 `FfiViewKey`，
// 这些值都写不出来；十个合法键的逐个对照在 ffi_typed_view_keys.rs。

/// 空 ID 是**合法输入校验**，不是「不认识的值」：类型化后 payload 仍可空，必须继续拒绝。
#[test]
fn view_rejects_an_empty_container_id() {
    let f = fixture();
    for list in [
        FfiListKey::Project { id: String::new() },
        FfiListKey::Area { id: String::new() },
        FfiListKey::Heading { id: String::new() },
    ] {
        assert_eq!(
            code(f.core.view(container(list.clone())).unwrap_err()),
            "invalid_argument",
            "{list:?}"
        );
    }
    // 只有**空** ID 被拒。`project::` 的 ID 是 `":"`，是个合法键，核心去找这个不存在的项：not_found。
    assert_eq!(
        code(
            f.core
                .view(container(FfiListKey::Project { id: ":".into() }))
                .unwrap_err()
        ),
        "not_found"
    );
    // N60：原来还有一条裸 `":"` → invalid_argument；`FfiViewKey` 里没有「只有前缀」这种值。
}

// ---------------------------------------------------------------------------
// list_page：视图键＋七种页面键
// ---------------------------------------------------------------------------

#[test]
fn list_page_accepts_view_keys_and_page_keys() {
    let f = fixture();
    assert_eq!(
        page_ids(&f.core, page_of_view(sys(FfiView::Inbox))),
        vec![f.inbox.clone()]
    );
    assert_eq!(
        page_ids(
            &f.core,
            page_of_view(container(FfiListKey::Project {
                id: f.project.clone()
            }))
        ),
        vec![f.in_project.clone(), f.in_heading.clone()]
    );
    assert_eq!(
        page_ids(&f.core, FfiPageKey::Tag { id: f.tag.clone() }),
        vec![f.inbox.clone()]
    );
    assert_eq!(
        page_ids(
            &f.core,
            FfiPageKey::Items {
                ids: vec![f.in_heading.clone(), f.inbox.clone()]
            }
        ),
        vec![f.in_heading.clone(), f.inbox.clone()],
        "特殊列表按给定顺序"
    );
    for key in [
        FfiPageKey::Deadlines,
        FfiPageKey::Tomorrow,
        FfiPageKey::Notes,
        FfiPageKey::LoggedProjects,
        FfiPageKey::On {
            date: "2026-12-20".into(),
        },
    ] {
        assert!(
            f.core.list_page(key.clone(), vec![], false).is_ok(),
            "{key:?}"
        );
    }
}

#[test]
fn list_page_rejects_an_empty_tag_id() {
    let f = fixture();
    assert_eq!(
        code(
            f.core
                .list_page(FfiPageKey::Tag { id: String::new() }, vec![], false)
                .unwrap_err()
        ),
        "invalid_argument"
    );
}

#[test]
fn list_page_rejects_an_empty_container_id() {
    let f = fixture();
    for list in [
        FfiListKey::Project { id: String::new() },
        FfiListKey::Area { id: String::new() },
        FfiListKey::Heading { id: String::new() },
    ] {
        assert_eq!(
            code(
                f.core
                    .list_page(page_of_view(container(list.clone())), vec![], false)
                    .unwrap_err()
            ),
            "invalid_argument",
            "{list:?}"
        );
    }
}

// N60：原来这里有 `list_page_rejects_an_unknown_key`（`repeating` / `all_projects` / `jira` /
// 空串 / `nope` / `tagx` → invalid_argument）。`list_page` 现在收 `FfiPageKey`，这些值都写不出来；
// 八个变体到核心 `PageKey` 的逐个对照在 ffi_typed_view_keys.rs。
// 「重复」「所有项目」从来不是 list_page 的键，它们有自己的方法（repeating_list / all_projects）。

/// 日期本身写错是核心拒的（`PageKey::On` → `parse_day`），不是 FFI 的键兜底：
/// 类型化后 `On{date}` 仍是 String，这条路必须一模一样。
#[test]
fn list_page_passes_a_bad_day_through_to_the_core() {
    let f = fixture();
    for date in ["bad", "", "2026-13-01", "2026-12-1"] {
        assert_eq!(
            code(
                f.core
                    .list_page(FfiPageKey::On { date: date.into() }, vec![], false)
                    .unwrap_err()
            ),
            "invalid_argument",
            "{date}"
        );
    }
}

/// 旧的 `items:` 字符串解析会过滤空段（`a,,b` == `a,b`）。类型化后直接收数组：
/// 空串是个不存在的 ID，核心照样跳过，所以行完全一样——编码侧（ViewID.items）本就不含空段。
#[test]
fn an_empty_member_id_changes_nothing() {
    let f = fixture();
    let both = vec![f.inbox.clone(), f.in_heading.clone()];
    let with_blanks = vec![f.inbox.clone(), String::new(), f.in_heading.clone()];
    assert_eq!(
        page_ids(&f.core, FfiPageKey::Items { ids: both.clone() }),
        page_ids(&f.core, FfiPageKey::Items { ids: with_blanks })
    );
    for ids in [
        vec![],
        vec![String::new()],
        vec![String::new(), String::new()],
    ] {
        let page = f
            .core
            .list_page(FfiPageKey::Items { ids: ids.clone() }, vec![], false)
            .unwrap();
        assert_eq!(page.sections.len(), 1, "{ids:?} 仍给一个分组");
        assert!(page.sections[0].rows.is_empty(), "{ids:?}");
    }
    assert!(page_ids(
        &f.core,
        FfiPageKey::Items {
            ids: vec!["no-such-id".into()]
        }
    )
    .is_empty());
}

// ---------------------------------------------------------------------------
// FfiOrderList 的组：只接受领域和项目
// ---------------------------------------------------------------------------

fn reorder_group(core: &ErrandCore, id: &str, group: Option<FfiListKey>) -> Result<(), FfiError> {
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
        Some(FfiListKey::Area { id: f.area.clone() }),
        Some(FfiListKey::Project {
            id: f.project.clone(),
        }),
    ] {
        assert!(
            reorder_group(&f.core, &loose, group.clone()).is_ok(),
            "{group:?}"
        );
    }
}

#[test]
fn order_group_rejects_a_heading_and_an_empty_id() {
    let f = fixture();
    let loose = create(&f.core, "散项", FfiCreateTarget::Anytime);
    for group in [
        FfiListKey::Heading {
            id: f.heading.clone(),
        },
        FfiListKey::Area { id: String::new() },
        FfiListKey::Project { id: String::new() },
        FfiListKey::Heading { id: String::new() },
    ] {
        assert_eq!(
            code(reorder_group(&f.core, &loose, Some(group.clone())).unwrap_err()),
            "invalid_argument",
            "{group:?}"
        );
    }
    // N60：原来这里还有 `"nonsense"` / 空串 / `tag:<id>` 三个写法 → invalid_argument。
    // `FfiListKey` 只有领域、项目、分组标题三个变体，那三个值写不出来。
}
