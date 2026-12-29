//! N60 Stage 4b：视图键入参类型化的 revert-check。
//!
//! **类型化之前** ffi/lib.rs 里的字符串解析器原样抄在下面（`legacy_*`，一个字没改，
//! 只把 `FfiError` 换成 `String`）。每个新枚举变体都对照：新枚举经 `From`/`TryFrom` 得到的
//! 核心键，与旧拼写经旧解析器得到的核心键**完全相等**（`PartialEq` 逐字段）。
//!
//! 核心一行没改，所以「键相等」就是「结果相等」；每个键给什么行在 `ffi_view_keys.rs` 里钉着。
//! 空 ID 这类合法输入校验也对照：旧解析器拒的，新 `TryFrom` 必须一样拒。
//! 排序分组（`order_group`）的对照在 `ffi_typed_revert_check.rs`：那里两个库跑同一条命令比行。

use errand_core::{ListKey, PageKey, View, ViewKey};
use errand_ffi::{FfiError, FfiListKey, FfiPageKey, FfiView, FfiViewKey};

// ---------------------------------------------------------------------------
// 类型化前的解析器（原样）
// ---------------------------------------------------------------------------

fn legacy_list_key(s: &str) -> Option<ListKey> {
    let (kind, id) = s.split_once(':')?;
    if id.is_empty() {
        return None;
    }
    match kind {
        "area" => Some(ListKey::Area(id.into())),
        "project" => Some(ListKey::Project(id.into())),
        "heading" => Some(ListKey::Heading(id.into())),
        _ => None,
    }
}

fn legacy_view_key(s: &str) -> Result<ViewKey, String> {
    View::parse(s)
        .map(ViewKey::System)
        .or_else(|| legacy_list_key(s).map(ViewKey::List))
        .ok_or_else(|| format!("unknown view `{s}`"))
}

fn code(err: FfiError) -> String {
    match err {
        FfiError::Failed { code, .. } => code,
    }
}

// ---------------------------------------------------------------------------
// 拼写表：每个变体的旧写法
// ---------------------------------------------------------------------------

/// 七个系统视图的旧拼写，顺序与 `FfiView` 的声明一致。
const SYSTEM: [(&str, FfiView); 7] = [
    ("inbox", FfiView::Inbox),
    ("today", FfiView::Today),
    ("upcoming", FfiView::Upcoming),
    ("anytime", FfiView::Anytime),
    ("someday", FfiView::Someday),
    ("logbook", FfiView::Logbook),
    ("trash", FfiView::Trash),
];

/// 三种容器的旧拼写与构造器，顺序与 `FfiListKey` 的声明一致。
fn containers(id: &str) -> [(String, FfiListKey); 3] {
    [
        (format!("area:{id}"), FfiListKey::Area { id: id.into() }),
        (
            format!("project:{id}"),
            FfiListKey::Project { id: id.into() },
        ),
        (
            format!("heading:{id}"),
            FfiListKey::Heading { id: id.into() },
        ),
    ]
}

const ID: &str = "c1";

// ---------------------------------------------------------------------------
// query：FfiView → View
// ---------------------------------------------------------------------------

#[test]
fn every_system_view_variant_maps_to_the_core_view_the_spelling_parsed_to() {
    for (spelling, typed) in SYSTEM {
        assert_eq!(
            View::from(typed),
            View::parse(spelling).expect("system view spelling"),
            "{spelling}"
        );
    }
}

// ---------------------------------------------------------------------------
// view：FfiViewKey → ViewKey
// ---------------------------------------------------------------------------

#[test]
fn every_view_key_variant_maps_to_the_core_key_the_spelling_parsed_to() {
    for (spelling, view) in SYSTEM {
        let typed = FfiViewKey::System { view };
        assert_eq!(
            ViewKey::try_from(typed).unwrap(),
            legacy_view_key(spelling).unwrap(),
            "{spelling}"
        );
    }
    for (spelling, list) in containers(ID) {
        let typed = FfiViewKey::List { key: list };
        assert_eq!(
            ViewKey::try_from(typed).unwrap(),
            legacy_view_key(&spelling).unwrap(),
            "{spelling}"
        );
    }
}

/// 空 ID 是合法输入校验，不是「不认识的值」：旧解析器拒，新 `TryFrom` 也必须拒，错误码一样。
#[test]
fn an_empty_container_id_is_rejected_exactly_where_the_old_parser_rejected_it() {
    for (spelling, list) in containers("") {
        assert!(legacy_view_key(&spelling).is_err(), "{spelling}");
        assert_eq!(
            code(ListKey::try_from(list.clone()).unwrap_err()),
            "invalid_argument",
            "{spelling}"
        );
        assert_eq!(
            code(ViewKey::try_from(FfiViewKey::List { key: list }).unwrap_err()),
            "invalid_argument",
            "{spelling}"
        );
    }
}

/// 只有**空**才拒：`project::` 的 ID 是 `":"`，旧解析器接受（核心随后报 not_found），新的也必须接受。
#[test]
fn a_non_empty_odd_id_is_still_accepted() {
    for id in [":", "a:b", " ", "0"] {
        let typed = FfiViewKey::List {
            key: FfiListKey::Project { id: id.into() },
        };
        assert_eq!(
            ViewKey::try_from(typed).unwrap(),
            legacy_view_key(&format!("project:{id}")).unwrap(),
            "{id:?}"
        );
    }
}
// ---------------------------------------------------------------------------
// list_page：FfiPageKey → PageKey
// ---------------------------------------------------------------------------

/// 类型化前 `list_page` 里手写的前缀解析（原样，只把 FfiError 换成 String）。
fn legacy_page_key(s: &str) -> Result<PageKey, String> {
    Ok(match s.strip_prefix("tag:") {
        Some("") => return Err(format!("unknown view `{s}`")),
        Some(id) => PageKey::Tag(id.into()),
        None => match s {
            "deadlines" => PageKey::Deadlines,
            "tomorrow" => PageKey::Tomorrow,
            "notes" => PageKey::Notes,
            "logged_projects" => PageKey::LoggedProjects,
            _ => match s.strip_prefix("day:") {
                Some(day) => PageKey::On(day.into()),
                None => match s.strip_prefix("items:") {
                    Some(ids) => PageKey::Items(
                        ids.split(',')
                            .filter(|s| !s.is_empty())
                            .map(str::to_owned)
                            .collect(),
                    ),
                    None => PageKey::View(legacy_view_key(s)?),
                },
            },
        },
    })
}

/// 七个页面变体＋视图键的两条路，逐个对照旧拼写。
#[test]
fn every_page_key_variant_maps_to_the_core_key_the_spelling_parsed_to() {
    let cases: Vec<(String, FfiPageKey)> = vec![
        ("deadlines".into(), FfiPageKey::Deadlines),
        ("tomorrow".into(), FfiPageKey::Tomorrow),
        ("notes".into(), FfiPageKey::Notes),
        ("logged_projects".into(), FfiPageKey::LoggedProjects),
        (
            "day:2026-12-25".into(),
            FfiPageKey::On {
                date: "2026-12-25".into(),
            },
        ),
        (format!("tag:{ID}"), FfiPageKey::Tag { id: ID.into() }),
        (
            "items:a,b".into(),
            FfiPageKey::Items {
                ids: vec!["a".into(), "b".into()],
            },
        ),
        ("items:".into(), FfiPageKey::Items { ids: vec![] }),
    ];
    for (spelling, typed) in cases {
        assert_eq!(
            PageKey::try_from(typed).unwrap(),
            legacy_page_key(&spelling).unwrap(),
            "{spelling}"
        );
    }
    for (spelling, view) in SYSTEM {
        let typed = FfiPageKey::View {
            key: FfiViewKey::System { view },
        };
        assert_eq!(
            PageKey::try_from(typed).unwrap(),
            legacy_page_key(spelling).unwrap(),
            "{spelling}"
        );
    }
    for (spelling, list) in containers(ID) {
        let typed = FfiPageKey::View {
            key: FfiViewKey::List { key: list },
        };
        assert_eq!(
            PageKey::try_from(typed).unwrap(),
            legacy_page_key(&spelling).unwrap(),
            "{spelling}"
        );
    }
}

/// 空标签 ID、空容器 ID：旧解析拒的，新 `TryFrom` 一样拒，错误码不变。
#[test]
fn page_key_keeps_the_empty_id_rejections() {
    assert!(legacy_page_key("tag:").is_err());
    assert_eq!(
        code(PageKey::try_from(FfiPageKey::Tag { id: String::new() }).unwrap_err()),
        "invalid_argument"
    );
    for (spelling, list) in containers("") {
        assert!(legacy_page_key(&spelling).is_err(), "{spelling}");
        assert_eq!(
            code(
                PageKey::try_from(FfiPageKey::View {
                    key: FfiViewKey::List { key: list }
                })
                .unwrap_err()
            ),
            "invalid_argument",
            "{spelling}"
        );
    }
    // 日期本身不在这里校验：`On{date}` 原样交给核心（`parse_day`），旧解析也一样。
    for date in ["bad", "", "2026-13-01"] {
        assert_eq!(
            PageKey::try_from(FfiPageKey::On { date: date.into() }).unwrap(),
            legacy_page_key(&format!("day:{date}")).unwrap(),
            "{date}"
        );
    }
}

/// `items:` 的空段过滤是**字符串语法**的产物：数组直接给成员，空串是个不存在的 ID，
/// 核心照样跳过，所以行完全一样（`ffi_view_keys.rs` 里逐条钉着）。这里钉住数组原样传下去。
#[test]
fn items_ids_go_through_in_the_given_order() {
    let ids = vec!["b".to_string(), "a".to_string(), "b".to_string()];
    assert_eq!(
        PageKey::try_from(FfiPageKey::Items { ids: ids.clone() }).unwrap(),
        PageKey::Items(ids),
        "顺序、重复都不动：去重是核心的事"
    );
}
