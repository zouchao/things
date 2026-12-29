//! N57 Stage 2a 的 revert-check：**类型化之前** ffi/lib.rs 里的字符串解析器原样抄在下面
//! （`legacy_*`，一个字没改，只把 FfiError 换成 String），用它们直接拼核心 `Command` 在第二个
//! 内存库上跑同一条命令，和类型化入参经 FFI 跑出来的结果逐字段对照。
//!
//! 两条路结果相同即证明「字符串 → 枚举」只是换了表示，语义没动。
//! 命令 ID 能区分的入参（WhenInput / DayStep / Nudge / Close.status）直接比 ID；
//! 其余（CreateTarget / ListTarget / OrderList / Remaining / RepeatMode）比执行后各视图的行。

use std::sync::Arc;

use errand_core::{
    Command, Core, CreateTarget, DayStep, ItemStatus, ListKey, ListTarget, ManualClock, NewTodo,
    Nudge, OrderList, Remaining, RepeatMode, RepeatSpec, View, ViewKey, WhenInput,
};
use errand_ffi::{
    command_id, ErrandCore, FfiCommand, FfiCreateTarget, FfiDayStep, FfiItemStatus, FfiListKey,
    FfiListTarget, FfiNudge, FfiOrderList, FfiPageKey, FfiRemaining, FfiRepeatMode, FfiRepeatSpec,
    FfiView, FfiViewKey, FfiWhenInput,
};

const TODAY: &str = "2026-12-18";

// ---------------------------------------------------------------------------
// 类型化前的解析器（原样）
// ---------------------------------------------------------------------------

fn list_key(s: &str) -> Option<ListKey> {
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

fn legacy_create_target(s: &str) -> Result<CreateTarget, String> {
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

fn legacy_list_target(s: &str) -> Result<ListTarget, String> {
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

fn legacy_order_list(s: &str) -> Result<OrderList, String> {
    Ok(match s {
        "today" => OrderList::Today,
        "evening" => OrderList::Evening,
        "inbox" => OrderList::Inbox,
        "anytime" => OrderList::Anytime,
        "someday" => OrderList::Someday,
        _ if s.starts_with("day:") => OrderList::On(s["day:".len()..].into()),
        _ if s.starts_with("anytime:") || s.starts_with("someday:") => {
            let (view, group) = s.split_once(':').expect("checked");
            let group = match group {
                "none" => None,
                g => match list_key(g) {
                    Some(k @ (ListKey::Area(_) | ListKey::Project(_))) => Some(k),
                    _ => return Err(format!("unknown ordered list `{s}`")),
                },
            };
            if view == "anytime" {
                OrderList::AnytimeGroup(group)
            } else {
                OrderList::SomedayGroup(group)
            }
        }
        _ => match list_key(s) {
            Some(ListKey::Area(id)) => OrderList::Area(id),
            Some(ListKey::Project(id)) => OrderList::Project(id),
            Some(ListKey::Heading(id)) => OrderList::Heading(id),
            None => return Err(format!("unknown ordered list `{s}`")),
        },
    })
}

fn legacy_when_input(when: &str, date: Option<String>) -> Result<WhenInput, String> {
    Ok(match (when, date) {
        ("today", None) => WhenInput::Today,
        ("evening", None) => WhenInput::Evening,
        ("anytime", None) => WhenInput::Anytime,
        ("someday", None) => WhenInput::Someday,
        ("on", Some(date)) => WhenInput::On(date),
        ("on", None) => return Err("`on` needs a date".into()),
        (other, _) => return Err(format!("unknown when `{other}`")),
    })
}

fn legacy_day_step(s: &str) -> Result<DayStep, String> {
    Ok(match s {
        "next_day" => DayStep::NextDay,
        "prev_day" => DayStep::PrevDay,
        "next_week" => DayStep::NextWeek,
        "prev_week" => DayStep::PrevWeek,
        _ => return Err(format!("unknown day step `{s}`")),
    })
}

fn legacy_nudge(s: &str) -> Result<Nudge, String> {
    Ok(match s {
        "up" => Nudge::Up,
        "down" => Nudge::Down,
        "top" => Nudge::Top,
        "bottom" => Nudge::Bottom,
        _ => return Err(format!("unknown nudge direction `{s}`")),
    })
}

fn legacy_remaining(s: Option<String>) -> Result<Option<Remaining>, String> {
    s.map(|s| match s.as_str() {
        "complete_all" => Ok(Remaining::CompleteAll),
        "cancel_all" => Ok(Remaining::CancelAll),
        other => Err(format!("unknown remaining choice `{other}`")),
    })
    .transpose()
}

fn legacy_close_status(s: &str) -> Result<ItemStatus, String> {
    match s {
        "completed" => Ok(ItemStatus::Completed),
        "canceled" => Ok(ItemStatus::Canceled),
        other => Err(format!("unknown close status `{other}`")),
    }
}

fn legacy_repeat_mode(s: &str) -> Result<RepeatMode, String> {
    RepeatMode::parse(s).ok_or_else(|| format!("unknown repeat mode `{s}`"))
}

fn legacy_repeat_mode_spelling(m: errand_ffi::FfiRepeatMode) -> &'static str {
    match m {
        errand_ffi::FfiRepeatMode::Schedule => "schedule",
        errand_ffi::FfiRepeatMode::AfterCompletion => "after_completion",
    }
}

fn legacy_log_mode_spelling(m: errand_ffi::FfiLogMode) -> &'static str {
    match m {
        errand_ffi::FfiLogMode::Immediate => "immediate",
        errand_ffi::FfiLogMode::NextDay => "next_day",
        errand_ffi::FfiLogMode::Manual => "manual",
    }
}

/// N58：输出枚举回到「类型化之前」的字符串写法。这几张表是**测试自己的**投影，
/// 不调用生产映射，两边对得上才说明 FFI 的枚举映射没改语义。
fn legacy_item_kind(k: errand_ffi::FfiItemKind) -> &'static str {
    match k {
        errand_ffi::FfiItemKind::Todo => "todo",
        errand_ffi::FfiItemKind::Project => "project",
        errand_ffi::FfiItemKind::Note => "note",
    }
}

fn legacy_item_status(s: errand_ffi::FfiItemStatus) -> &'static str {
    match s {
        errand_ffi::FfiItemStatus::Open => "open",
        errand_ffi::FfiItemStatus::Completed => "completed",
        errand_ffi::FfiItemStatus::Canceled => "canceled",
    }
}

fn legacy_start_bucket(b: errand_ffi::FfiStartBucket) -> &'static str {
    match b {
        errand_ffi::FfiStartBucket::Inbox => "inbox",
        errand_ffi::FfiStartBucket::Anytime => "anytime",
        errand_ffi::FfiStartBucket::Someday => "someday",
        errand_ffi::FfiStartBucket::Dated => "dated",
    }
}

// ---------------------------------------------------------------------------
// 两个库、同一套操作、同一套投影
// ---------------------------------------------------------------------------

/// 一行的可比投影：ID 是随机的，用标题认行；其余字段全比。
#[derive(Debug, PartialEq)]
struct Row {
    title: String,
    kind: String,
    status: String,
    bucket: String,
    date: Option<String>,
    evening: bool,
    deadline: Option<String>,
    container: Option<String>,
    in_today: bool,
    logged: bool,
    trashed: bool,
}

const VIEWS: [&str; 7] = [
    "inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash",
];

/// 与 `VIEWS` 一一对应的类型化视图（N60：`view`/`query` 收枚举，不再收字符串）。
const TYPED_VIEWS: [FfiView; 7] = [
    FfiView::Inbox,
    FfiView::Today,
    FfiView::Upcoming,
    FfiView::Anytime,
    FfiView::Someday,
    FfiView::Logbook,
    FfiView::Trash,
];

fn ffi_snapshot(core: &ErrandCore) -> Vec<(String, Vec<Row>)> {
    VIEWS
        .iter()
        .zip(TYPED_VIEWS)
        .map(|(key, view)| {
            let rows = core
                .view(FfiViewKey::System { view })
                .unwrap()
                .into_iter()
                .flat_map(|s| s.rows)
                .map(|r| Row {
                    title: r.title,
                    kind: legacy_item_kind(r.kind).into(),
                    status: legacy_item_status(r.status).into(),
                    bucket: legacy_start_bucket(r.start_bucket).into(),
                    date: r.start_date,
                    evening: r.evening,
                    deadline: r.deadline,
                    container: r.container_title,
                    in_today: r.in_today,
                    logged: r.logged,
                    trashed: r.trashed,
                })
                .collect();
            ((*key).to_string(), rows)
        })
        .collect()
}

fn core_snapshot(core: &Core) -> Vec<(String, Vec<Row>)> {
    VIEWS
        .iter()
        .map(|key| {
            let rows = core
                .view(&ViewKey::System(View::parse(key).expect("system view")))
                .unwrap()
                .rows()
                .map(|r| {
                    let (bucket, date, evening) = match &r.when {
                        errand_core::When::Inbox => ("inbox", None, false),
                        errand_core::When::Anytime => ("anytime", None, false),
                        errand_core::When::Someday => ("someday", None, false),
                        errand_core::When::On { date, evening } => {
                            ("dated", Some(date.clone()), *evening)
                        }
                    };
                    Row {
                        title: r.title.clone(),
                        kind: r.kind.as_str().into(),
                        status: r.status.as_str().into(),
                        bucket: bucket.into(),
                        date,
                        evening,
                        deadline: r.deadline.clone(),
                        container: r.container_title.clone(),
                        in_today: r.in_today,
                        logged: r.logged,
                        trashed: r.trashed,
                    }
                })
                .collect();
            ((*key).to_string(), rows)
        })
        .collect()
}

/// 两个库都建好同样的领域、项目、分组标题和两个任务；返回容器 ID（两边各自一套）。
struct Fixture {
    area: String,
    project: String,
    heading: String,
    first: String,
    second: String,
}

fn ffi_fixture(core: &ErrandCore, target: FfiCreateTarget) -> Fixture {
    let area = core
        .execute(
            FfiCommand::CreateArea {
                title: "生活".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let project = core
        .execute(
            FfiCommand::CreateProject {
                title: "搬家".into(),
                notes: String::new(),
                area: Some(area.clone()),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let heading = core
        .execute(
            FfiCommand::CreateHeading {
                project: project.clone(),
                title: "打包".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let mut ids = vec![];
    for title in ["先", "后"] {
        ids.push(
            core.execute(
                FfiCommand::Create {
                    title: title.into(),
                    notes: String::new(),
                    target: target.clone(),
                    after: None,
                },
                vec![],
            )
            .unwrap()
            .created_id
            .unwrap(),
        );
    }
    Fixture {
        area,
        project,
        heading,
        first: ids[0].clone(),
        second: ids[1].clone(),
    }
}

fn core_fixture(core: &Core, target: CreateTarget) -> Fixture {
    let area = core
        .execute(Command::CreateArea {
            title: "生活".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let project = core
        .execute(Command::CreateProject {
            title: "搬家".into(),
            notes: String::new(),
            area: Some(area.clone()),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let heading = core
        .execute(Command::CreateHeading {
            project: project.clone(),
            title: "打包".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let mut ids = vec![];
    for title in ["先", "后"] {
        ids.push(
            core.execute(Command::Create(NewTodo {
                title: title.into(),
                notes: String::new(),
                target: target.clone(),
                after: None,
            }))
            .unwrap()
            .created_id()
            .unwrap(),
        );
    }
    Fixture {
        area,
        project,
        heading,
        first: ids[0].clone(),
        second: ids[1].clone(),
    }
}

fn cores() -> (Arc<ErrandCore>, Core) {
    (
        ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap(),
        Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap(),
    )
}

// ---------------------------------------------------------------------------
// 命令 ID 能区分的入参：直接比 ID
// ---------------------------------------------------------------------------

#[test]
fn when_input_day_step_nudge_and_close_status_ids_match_the_legacy_parse() {
    for (legacy_when, legacy_date, typed) in [
        ("today", None, FfiWhenInput::Today),
        ("evening", None, FfiWhenInput::Evening),
        ("anytime", None, FfiWhenInput::Anytime),
        ("someday", None, FfiWhenInput::Someday),
        (
            "on",
            Some("2026-12-25".to_string()),
            FfiWhenInput::On {
                date: "2026-12-25".into(),
            },
        ),
    ] {
        let old = Command::SetWhen {
            ids: vec![],
            when: legacy_when_input(legacy_when, legacy_date).unwrap(),
        };
        assert_eq!(
            command_id(FfiCommand::SetWhen {
                ids: vec![],
                when: typed
            })
            .unwrap(),
            old.id()
        );
    }
    for (legacy, typed) in [
        ("next_day", FfiDayStep::NextDay),
        ("prev_day", FfiDayStep::PrevDay),
        ("next_week", FfiDayStep::NextWeek),
        ("prev_week", FfiDayStep::PrevWeek),
    ] {
        let step = legacy_day_step(legacy).unwrap();
        assert_eq!(
            command_id(FfiCommand::ShiftWhen {
                ids: vec![],
                step: typed
            })
            .unwrap(),
            Command::ShiftWhen { ids: vec![], step }.id()
        );
        assert_eq!(
            command_id(FfiCommand::ShiftDeadline {
                ids: vec![],
                step: typed
            })
            .unwrap(),
            Command::ShiftDeadline { ids: vec![], step }.id()
        );
    }
    for (legacy, typed) in [
        ("up", FfiNudge::Up),
        ("down", FfiNudge::Down),
        ("top", FfiNudge::Top),
        ("bottom", FfiNudge::Bottom),
    ] {
        assert_eq!(
            command_id(FfiCommand::Nudge {
                ids: vec![],
                list: FfiOrderList::Inbox,
                direction: typed,
            })
            .unwrap(),
            Command::Nudge {
                ids: vec![],
                list: legacy_order_list("inbox").unwrap(),
                direction: legacy_nudge(legacy).unwrap(),
            }
            .id()
        );
    }
    for (legacy, typed) in [
        ("completed", FfiItemStatus::Completed),
        ("canceled", FfiItemStatus::Canceled),
    ] {
        assert_eq!(
            command_id(FfiCommand::Close {
                ids: vec![],
                status: typed,
                remaining: None,
            })
            .unwrap(),
            Command::Close {
                ids: vec![],
                status: legacy_close_status(legacy).unwrap(),
                remaining: None,
            }
            .id()
        );
    }
}

// ---------------------------------------------------------------------------
// 其余入参：比执行后的行
// ---------------------------------------------------------------------------

#[test]
fn create_target_rows_match_the_legacy_string_parse() {
    let (ffi, plain) = cores();
    let f = ffi_fixture(&ffi, FfiCreateTarget::Inbox);
    let g = core_fixture(&plain, legacy_create_target("inbox").unwrap());
    let pairs = [
        ("inbox", FfiCreateTarget::Inbox),
        ("today", FfiCreateTarget::Today),
        ("evening", FfiCreateTarget::Evening),
        ("upcoming", FfiCreateTarget::Upcoming),
        ("anytime", FfiCreateTarget::Anytime),
        ("someday", FfiCreateTarget::Someday),
        (
            "day:2026-12-25",
            FfiCreateTarget::On {
                date: "2026-12-25".into(),
            },
        ),
    ];
    for (legacy, typed) in pairs {
        run_create(&ffi, &plain, legacy, typed);
    }
    for (legacy, typed) in [
        (
            format!("area:{}", f.area),
            FfiCreateTarget::Area { id: f.area.clone() },
        ),
        (
            format!("project:{}", f.project),
            FfiCreateTarget::Project {
                id: f.project.clone(),
            },
        ),
        (
            format!("heading:{}", f.heading),
            FfiCreateTarget::Heading {
                id: f.heading.clone(),
            },
        ),
    ] {
        run_create_named(&ffi, &plain, &legacy, typed, &g);
    }
    assert_eq!(ffi_snapshot(&ffi), core_snapshot(&plain));
}

fn run_create(ffi: &ErrandCore, plain: &Core, legacy: &str, typed: FfiCreateTarget) {
    ffi.execute(
        FfiCommand::Create {
            title: format!("新 {legacy}"),
            notes: String::new(),
            target: typed,
            after: None,
        },
        vec![],
    )
    .unwrap();
    plain
        .execute(Command::Create(NewTodo {
            title: format!("新 {legacy}"),
            notes: String::new(),
            target: legacy_create_target(legacy).unwrap(),
            after: None,
        }))
        .unwrap();
}

fn run_create_named(
    ffi: &ErrandCore,
    plain: &Core,
    legacy: &str,
    typed: FfiCreateTarget,
    g: &Fixture,
) {
    // 标题里不能带随机 ID，否则两边不同：容器用例用固定的后缀。
    let suffix = legacy.split(':').next().unwrap();
    ffi.execute(
        FfiCommand::Create {
            title: format!("新 {suffix}"),
            notes: String::new(),
            target: typed,
            after: None,
        },
        vec![],
    )
    .unwrap();
    let target = match legacy_create_target(legacy).unwrap() {
        CreateTarget::Area(_) => CreateTarget::Area(g.area.clone()),
        CreateTarget::Project(_) => CreateTarget::Project(g.project.clone()),
        CreateTarget::Heading(_) => CreateTarget::Heading(g.heading.clone()),
        other => other,
    };
    plain
        .execute(Command::Create(NewTodo {
            title: format!("新 {suffix}"),
            notes: String::new(),
            target,
            after: None,
        }))
        .unwrap();
}

#[test]
fn list_target_rows_match_the_legacy_string_parse() {
    let (ffi, plain) = cores();
    let f = ffi_fixture(&ffi, FfiCreateTarget::Today);
    let g = core_fixture(&plain, legacy_create_target("today").unwrap());
    // 每个用例用一个新的任务，两边标题一致。
    for (i, (legacy, typed)) in [
        ("inbox".to_string(), FfiListTarget::Inbox),
        ("no_list".to_string(), FfiListTarget::NoList),
        (
            format!("area:{}", f.area),
            FfiListTarget::Area { id: f.area.clone() },
        ),
        (
            format!("project:{}", f.project),
            FfiListTarget::Project {
                id: f.project.clone(),
            },
        ),
        (
            format!("heading:{}", f.heading),
            FfiListTarget::Heading {
                id: f.heading.clone(),
            },
        ),
    ]
    .into_iter()
    .enumerate()
    {
        let title = format!("移动 {i}");
        let a = ffi
            .execute(
                FfiCommand::Create {
                    title: title.clone(),
                    notes: String::new(),
                    target: FfiCreateTarget::Today,
                    after: None,
                },
                vec![],
            )
            .unwrap()
            .created_id
            .unwrap();
        let b = plain
            .execute(Command::Create(NewTodo {
                title,
                notes: String::new(),
                target: CreateTarget::Today,
                after: None,
            }))
            .unwrap()
            .created_id()
            .unwrap();
        ffi.execute(
            FfiCommand::Move {
                ids: vec![a],
                to: typed,
            },
            vec![],
        )
        .unwrap();
        let to = match legacy_list_target(&legacy).unwrap() {
            ListTarget::Area(_) => ListTarget::Area(g.area.clone()),
            ListTarget::Project(_) => ListTarget::Project(g.project.clone()),
            ListTarget::Heading(_) => ListTarget::Heading(g.heading.clone()),
            other => other,
        };
        plain.execute(Command::Move { ids: vec![b], to }).unwrap();
    }
    assert_eq!(ffi_snapshot(&ffi), core_snapshot(&plain));
}

#[test]
fn order_list_rows_match_the_legacy_string_parse() {
    // 每个排序列表单独一对库：初始两个任务放在那个列表里，把「后」放到「先」前面。
    let cases: Vec<(String, FfiCreateTarget, FfiOrderList)> = vec![
        ("today".into(), FfiCreateTarget::Today, FfiOrderList::Today),
        (
            "evening".into(),
            FfiCreateTarget::Evening,
            FfiOrderList::Evening,
        ),
        ("inbox".into(), FfiCreateTarget::Inbox, FfiOrderList::Inbox),
        (
            "anytime".into(),
            FfiCreateTarget::Anytime,
            FfiOrderList::Anytime,
        ),
        (
            "someday".into(),
            FfiCreateTarget::Someday,
            FfiOrderList::Someday,
        ),
        (
            "day:2026-12-25".into(),
            FfiCreateTarget::On {
                date: "2026-12-25".into(),
            },
            FfiOrderList::On {
                date: "2026-12-25".into(),
            },
        ),
        (
            "anytime:none".into(),
            FfiCreateTarget::Anytime,
            FfiOrderList::AnytimeGroup { group: None },
        ),
        (
            "someday:none".into(),
            FfiCreateTarget::Someday,
            FfiOrderList::SomedayGroup { group: None },
        ),
    ];
    for (legacy, target, typed) in cases {
        let (ffi, plain) = cores();
        let f = ffi_fixture(&ffi, target.clone());
        let g = core_fixture(
            &plain,
            legacy_create_target(&legacy_target_of(&legacy)).unwrap(),
        );
        ffi.execute(
            FfiCommand::Reorder {
                ids: vec![f.second.clone()],
                list: typed,
                after: None,
                before: Some(f.first.clone()),
            },
            vec![],
        )
        .unwrap();
        plain
            .execute(Command::Reorder {
                ids: vec![g.second.clone()],
                list: legacy_order_list(&legacy).unwrap(),
                after: None,
                before: Some(g.first.clone()),
            })
            .unwrap();
        assert_eq!(ffi_snapshot(&ffi), core_snapshot(&plain), "{legacy}");
    }
    // 容器用例：领域、项目、分组标题，以及随时 / 某天里的一个分组。
    for kind in ["area", "project", "heading"] {
        let (ffi, plain) = cores();
        // 先建容器，再在容器里建两个任务。
        let f = ffi_fixture(&ffi, FfiCreateTarget::Inbox);
        let g = core_fixture(&plain, CreateTarget::Inbox);
        // 两个库的容器 ID 不同：字符串那一路用 plain 库自己的 ID。
        let (ffi_target, plain_target, legacy) = match kind {
            "area" => (
                FfiCreateTarget::Area { id: f.area.clone() },
                CreateTarget::Area(g.area.clone()),
                format!("area:{}", g.area),
            ),
            "project" => (
                FfiCreateTarget::Project {
                    id: f.project.clone(),
                },
                CreateTarget::Project(g.project.clone()),
                format!("project:{}", g.project),
            ),
            _ => (
                FfiCreateTarget::Heading {
                    id: f.heading.clone(),
                },
                CreateTarget::Heading(g.heading.clone()),
                format!("heading:{}", g.heading),
            ),
        };
        let mut ffi_ids = vec![];
        let mut plain_ids = vec![];
        for title in ["组内先", "组内后"] {
            ffi_ids.push(
                ffi.execute(
                    FfiCommand::Create {
                        title: title.into(),
                        notes: String::new(),
                        target: ffi_target.clone(),
                        after: None,
                    },
                    vec![],
                )
                .unwrap()
                .created_id
                .unwrap(),
            );
            plain_ids.push(
                plain
                    .execute(Command::Create(NewTodo {
                        title: title.into(),
                        notes: String::new(),
                        target: plain_target.clone(),
                        after: None,
                    }))
                    .unwrap()
                    .created_id()
                    .unwrap(),
            );
        }
        let typed = match kind {
            "area" => FfiOrderList::Area { id: f.area.clone() },
            "project" => FfiOrderList::Project {
                id: f.project.clone(),
            },
            _ => FfiOrderList::Heading {
                id: f.heading.clone(),
            },
        };
        ffi.execute(
            FfiCommand::Reorder {
                ids: vec![ffi_ids[1].clone()],
                list: typed,
                after: None,
                before: Some(ffi_ids[0].clone()),
            },
            vec![],
        )
        .unwrap();
        plain
            .execute(Command::Reorder {
                ids: vec![plain_ids[1].clone()],
                list: legacy_order_list(&legacy).unwrap(),
                after: None,
                before: Some(plain_ids[0].clone()),
            })
            .unwrap();
        assert_eq!(ffi_snapshot(&ffi), core_snapshot(&plain), "{kind}");
    }
}

/// 排序列表的字符串反推初始新建目标（组变体用它所属的聚合视图）。
fn legacy_target_of(list: &str) -> String {
    match list {
        "anytime:none" => "anytime".into(),
        "someday:none" => "someday".into(),
        other => other.into(),
    }
}

#[test]
fn remaining_and_repeat_mode_match_the_legacy_string_parse() {
    for (legacy, typed) in [
        ("complete_all", FfiRemaining::CompleteAll),
        ("cancel_all", FfiRemaining::CancelAll),
    ] {
        let (ffi, plain) = cores();
        let f = ffi_fixture(&ffi, FfiCreateTarget::Inbox);
        let g = core_fixture(&plain, CreateTarget::Inbox);
        ffi.execute(
            FfiCommand::ArchiveHeading {
                id: f.heading.clone(),
                remaining: Some(typed),
            },
            vec![],
        )
        .unwrap();
        plain
            .execute(Command::ArchiveHeading {
                id: g.heading.clone(),
                remaining: legacy_remaining(Some(legacy.into())).unwrap(),
            })
            .unwrap();
        assert_eq!(ffi_snapshot(&ffi), core_snapshot(&plain), "{legacy}");
    }
    for (legacy, typed) in [
        ("schedule", FfiRepeatMode::Schedule),
        ("after_completion", FfiRepeatMode::AfterCompletion),
    ] {
        let (ffi, plain) = cores();
        let f = ffi_fixture(&ffi, FfiCreateTarget::Anytime);
        let g = core_fixture(&plain, CreateTarget::Anytime);
        ffi.execute(
            FfiCommand::SetRepeat {
                id: f.first.clone(),
                spec: FfiRepeatSpec {
                    mode: typed,
                    rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
                    anchor: None,
                    lead_days: (typed == FfiRepeatMode::Schedule).then_some(3),
                    reminder_time: Some("09:00".into()),
                },
            },
            vec![],
        )
        .unwrap();
        plain
            .execute(Command::SetRepeat {
                id: g.first.clone(),
                spec: RepeatSpec {
                    mode: legacy_repeat_mode(legacy).unwrap(),
                    rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
                    anchor: None,
                    lead_days: (legacy == "schedule").then_some(3),
                    reminder_time: Some("09:00".into()),
                },
            })
            .unwrap();
        assert_eq!(ffi_snapshot(&ffi), core_snapshot(&plain), "{legacy}");
        assert_eq!(
            legacy_repeat_mode_spelling(ffi.repeat_rule(f.first).unwrap().mode),
            legacy_repeat_mode(legacy).unwrap().as_str()
        );
    }
}

/// ListKey 的 wrinkle：组变体携的容器键字符串，解析结果和类型化前逐字段相同
/// （从别的组拖进来先改归属再排序，同一个命令）。
#[test]
fn order_list_group_keys_match_the_legacy_string_parse() {
    for (view, inside_target) in [
        ("anytime", FfiCreateTarget::Anytime),
        ("someday", FfiCreateTarget::Someday),
    ] {
        for kind in ["area", "project"] {
            let (ffi, plain) = cores();
            let f = ffi_fixture(&ffi, inside_target.clone());
            let g = core_fixture(&plain, legacy_create_target(view).unwrap());
            // 组里已经有一个任务，外面还有一个；把外面的放到它前面。
            let (ffi_container, plain_container) = if kind == "area" {
                (f.area.clone(), g.area.clone())
            } else {
                (f.project.clone(), g.project.clone())
            };
            let ffi_inside_target = if kind == "area" {
                FfiCreateTarget::Area { id: f.area.clone() }
            } else {
                FfiCreateTarget::Project {
                    id: f.project.clone(),
                }
            };
            let plain_inside_target = if kind == "area" {
                CreateTarget::Area(g.area.clone())
            } else {
                CreateTarget::Project(g.project.clone())
            };
            let mut ffi_ids = vec![];
            let mut plain_ids = vec![];
            for (title, ffi_t, plain_t) in [
                ("组里", ffi_inside_target, plain_inside_target),
                ("外面", FfiCreateTarget::Inbox, CreateTarget::Inbox),
            ] {
                ffi_ids.push(
                    ffi.execute(
                        FfiCommand::Create {
                            title: title.into(),
                            notes: String::new(),
                            target: ffi_t,
                            after: None,
                        },
                        vec![],
                    )
                    .unwrap()
                    .created_id
                    .unwrap(),
                );
                plain_ids.push(
                    plain
                        .execute(Command::Create(NewTodo {
                            title: title.into(),
                            notes: String::new(),
                            target: plain_t,
                            after: None,
                        }))
                        .unwrap()
                        .created_id()
                        .unwrap(),
                );
            }
            // 「组里」也要在这一天的聚合视图里（随时 / 某天）。
            let when = if view == "anytime" {
                FfiWhenInput::Anytime
            } else {
                FfiWhenInput::Someday
            };
            ffi.execute(
                FfiCommand::SetWhen {
                    ids: vec![ffi_ids[0].clone()],
                    when: when.clone(),
                },
                vec![],
            )
            .unwrap();
            plain
                .execute(Command::SetWhen {
                    ids: vec![plain_ids[0].clone()],
                    when: legacy_when_input(view, None).unwrap(),
                })
                .unwrap();
            let group = match kind {
                "area" => FfiListKey::Area {
                    id: ffi_container.clone(),
                },
                "project" => FfiListKey::Project {
                    id: ffi_container.clone(),
                },
                _ => FfiListKey::Heading {
                    id: ffi_container.clone(),
                },
            };
            let typed = if view == "anytime" {
                FfiOrderList::AnytimeGroup {
                    group: Some(group.clone()),
                }
            } else {
                FfiOrderList::SomedayGroup {
                    group: Some(group.clone()),
                }
            };
            ffi.execute(
                FfiCommand::Reorder {
                    ids: vec![ffi_ids[1].clone()],
                    list: typed,
                    after: None,
                    before: Some(ffi_ids[0].clone()),
                },
                vec![],
            )
            .unwrap();
            plain
                .execute(Command::Reorder {
                    ids: vec![plain_ids[1].clone()],
                    list: legacy_order_list(&format!("{view}:{kind}:{plain_container}")).unwrap(),
                    after: None,
                    before: Some(plain_ids[0].clone()),
                })
                .unwrap();
            assert_eq!(ffi_snapshot(&ffi), core_snapshot(&plain), "{view} {kind}");
        }
    }
}

// ---------------------------------------------------------------------------
// Stage 2b：方法参数。同样把类型化前的字符串 match 原样抄下来对照。
// ---------------------------------------------------------------------------

fn legacy_search_scope(s: &str) -> Result<errand_core::SearchScope, String> {
    match s {
        "quick_find" => Ok(errand_core::SearchScope::QuickFind),
        "full" => Ok(errand_core::SearchScope::Full),
        other => Err(format!("unknown search scope `{other}`")),
    }
}

fn legacy_log_mode(s: &str) -> Result<errand_core::LogMode, String> {
    errand_core::LogMode::parse(s).ok_or_else(|| format!("unknown log mode `{s}`"))
}

fn legacy_system_event(s: &str) -> Result<errand_core::SystemEvent, String> {
    match s {
        "launch" => Ok(errand_core::SystemEvent::Launch),
        "tick" => Ok(errand_core::SystemEvent::Tick),
        "wake" => Ok(errand_core::SystemEvent::Wake),
        "time_zone_changed" => Ok(errand_core::SystemEvent::TimeZoneChanged),
        other => Err(format!("unknown system event `{other}`")),
    }
}

fn legacy_candidate_mode(s: &str) -> Result<errand_core::nlp_date::CandidateMode, String> {
    match s {
        "when" => Ok(errand_core::nlp_date::CandidateMode::When),
        "deadline" => Ok(errand_core::nlp_date::CandidateMode::Deadline),
        other => Err(format!("unknown candidate mode `{other}`")),
    }
}

fn legacy_paste_target(s: &str) -> Result<errand_core::PasteTarget, String> {
    match s {
        "checklist" => Ok(errand_core::PasteTarget::Checklist),
        "notes" => Ok(errand_core::PasteTarget::Notes),
        other => Err(format!("unknown paste target `{other}`")),
    }
}

#[test]
fn search_scope_matches_the_legacy_string_parse() {
    use errand_ffi::FfiSearchScope;
    let (ffi, plain) = cores();
    for (title, notes) in [("Buy milk", "from the corner shop"), ("读书", "")] {
        plain
            .execute(Command::Create(NewTodo {
                title: title.into(),
                notes: notes.into(),
                target: CreateTarget::Inbox,
                after: None,
            }))
            .unwrap();
        ffi.execute(
            FfiCommand::Create {
                title: title.into(),
                notes: notes.into(),
                target: FfiCreateTarget::Inbox,
                after: None,
            },
            vec![],
        )
        .unwrap();
    }
    for query in ["milk", "corner", "读"] {
        for (legacy, typed) in [
            ("quick_find", FfiSearchScope::QuickFind),
            ("full", FfiSearchScope::Full),
        ] {
            let scope = legacy_search_scope(legacy).unwrap();
            let want: Vec<(String, bool, bool)> = plain
                .search(query, scope)
                .unwrap()
                .into_iter()
                .map(|h| (h.title, h.in_title, h.logged))
                .collect();
            let got: Vec<(String, bool, bool)> = ffi
                .search(query.into(), typed)
                .unwrap()
                .into_iter()
                .map(|h| (h.title, h.in_title, h.logged))
                .collect();
            assert_eq!(got, want, "{query} {legacy}");
            let want_page = plain.search_page(query, scope, &[]).unwrap();
            let got_page = ffi.search_page(query.into(), typed, vec![]).unwrap();
            assert_eq!(got_page.tags, want_page.tags, "{query} {legacy}");
            assert_eq!(
                got_page.hits.len(),
                want_page.hits.len(),
                "{query} {legacy}"
            );
        }
    }
}

#[test]
fn log_mode_and_system_event_match_the_legacy_string_parse() {
    use errand_ffi::{FfiLogMode, FfiSystemEvent};
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let clock = ManualClock::at(TODAY, "09:00");
    let plain = Core::open_in_memory(clock.clone()).unwrap();
    for (legacy, typed) in [
        ("immediate", FfiLogMode::Immediate),
        ("next_day", FfiLogMode::NextDay),
        ("manual", FfiLogMode::Manual),
    ] {
        ffi.set_log_mode(typed).unwrap();
        plain
            .set_log_mode(legacy_log_mode(legacy).unwrap())
            .unwrap();
        assert_eq!(
            legacy_log_mode_spelling(ffi.log_mode().unwrap()),
            plain.log_mode().unwrap().as_str()
        );
    }
    ffi.set_log_mode(FfiLogMode::NextDay).unwrap();
    plain
        .set_log_mode(legacy_log_mode("next_day").unwrap())
        .unwrap();
    for (legacy, typed) in [
        ("launch", FfiSystemEvent::Launch),
        ("wake", FfiSystemEvent::Wake),
        ("time_zone_changed", FfiSystemEvent::TimeZoneChanged),
        ("tick", FfiSystemEvent::Tick),
    ] {
        let got = ffi.notify_system_event(typed).unwrap();
        let want = plain
            .notify_system_event(legacy_system_event(legacy).unwrap())
            .unwrap();
        assert_eq!(
            (
                got.today,
                got.day_changed,
                got.previous_day,
                got.reconcile_reminders
            ),
            (
                want.today,
                want.day_changed,
                want.previous_day,
                want.reconcile_reminders
            ),
            "{legacy}"
        );
    }
    ffi.set_today("2026-12-19".into()).unwrap();
    clock.set("2026-12-19");
    let got = ffi.notify_system_event(FfiSystemEvent::Tick).unwrap();
    let want = plain
        .notify_system_event(legacy_system_event("tick").unwrap())
        .unwrap();
    assert_eq!(
        (got.today, got.day_changed, got.previous_day),
        (want.today, want.day_changed, want.previous_day)
    );
}

#[test]
fn candidate_mode_and_paste_target_match_the_legacy_string_parse() {
    use errand_ffi::{checklist_lines_from_paste, FfiCandidateMode, FfiPasteTarget};
    let (ffi, plain) = cores();
    for text in ["tues 8am", "10w", "10-3", "tod"] {
        for day_first in [false, true] {
            for (legacy, typed) in [
                ("when", FfiCandidateMode::When),
                ("deadline", FfiCandidateMode::Deadline),
            ] {
                let want = plain
                    .parse_date_candidates(text, legacy_candidate_mode(legacy).unwrap(), day_first)
                    .unwrap();
                let got = ffi
                    .parse_date_candidates(text.into(), typed, day_first)
                    .unwrap();
                assert_eq!(got.len(), want.len(), "{text} {legacy}");
                for (g, w) in got.iter().zip(want.iter()) {
                    // `text` 是交给 Jump Start 的规范写法，日子和时刻都在里面。
                    assert_eq!(
                        (&g.text, &g.time, g.time_ignored),
                        (&w.text, &w.time, w.time_ignored),
                        "{text} {legacy}"
                    );
                }
            }
        }
    }
    for text in ["衣服\n电脑", "- 衣服\n- 电脑", "x"] {
        for (legacy, typed) in [
            ("checklist", FfiPasteTarget::Checklist),
            ("notes", FfiPasteTarget::Notes),
        ] {
            assert_eq!(
                checklist_lines_from_paste(text.into(), typed).unwrap(),
                errand_core::checklist_lines_from_paste(text, legacy_paste_target(legacy).unwrap()),
                "{text} {legacy}"
            );
        }
    }
}

// ---------------------------------------------------------------------------
// N58 Stage 3a：输出 record 的 revert-check
//
// 类型化之前 FFI 直接把核心的字符串（或 `as_str()`）拷进 record。下面每个测试把
// **类型化之后**的枚举经上面那几张测试自己的拼写表还原成字符串，和另一个只跑核心
// 的库（或核心自己的 `as_str()`）逐字段对照：相同即证明输出语义没动。
// ---------------------------------------------------------------------------

fn legacy_search_hit_kind(k: errand_ffi::FfiSearchHitKind) -> &'static str {
    match k {
        errand_ffi::FfiSearchHitKind::Todo => "todo",
        errand_ffi::FfiSearchHitKind::Project => "project",
        errand_ffi::FfiSearchHitKind::Note => "note",
        errand_ffi::FfiSearchHitKind::Area => "area",
        errand_ffi::FfiSearchHitKind::Heading => "heading",
        errand_ffi::FfiSearchHitKind::Tag => "tag",
    }
}

/// 类型化前 ffi/lib.rs 的 `status_str`（原样）：核心 `Status` 的写法。
fn legacy_status_of(s: errand_core::Status) -> &'static str {
    match s {
        errand_core::Status::Open => "open",
        errand_core::Status::Completed => "completed",
    }
}

fn legacy_status(s: errand_ffi::FfiStatus) -> &'static str {
    match s {
        errand_ffi::FfiStatus::Open => "open",
        errand_ffi::FfiStatus::Completed => "completed",
    }
}

fn legacy_repeat_kind(k: errand_ffi::FfiRepeatKind) -> &'static str {
    match k {
        errand_ffi::FfiRepeatKind::Template => "template",
        errand_ffi::FfiRepeatKind::Copy => "copy",
        errand_ffi::FfiRepeatKind::Forecast => "forecast",
    }
}

fn legacy_repeat_state(s: errand_ffi::FfiRepeatState) -> &'static str {
    match s {
        errand_ffi::FfiRepeatState::Active => "active",
        errand_ffi::FfiRepeatState::Waiting => "waiting",
        errand_ffi::FfiRepeatState::Paused => "paused",
        errand_ffi::FfiRepeatState::Stopped => "stopped",
    }
}

fn legacy_snapshot_kind(k: errand_ffi::FfiSnapshotKind) -> &'static str {
    match k {
        errand_ffi::FfiSnapshotKind::Daily => "daily",
        errand_ffi::FfiSnapshotKind::PreMigration => "pre_migration",
        errand_ffi::FfiSnapshotKind::PreRestore => "pre_restore",
    }
}

fn legacy_group(g: errand_ffi::FfiGroup) -> &'static str {
    match g {
        errand_ffi::FfiGroup::Create => "create",
        errand_ffi::FfiGroup::Edit => "edit",
        errand_ffi::FfiGroup::Select => "select",
        errand_ffi::FfiGroup::Move => "move",
        errand_ffi::FfiGroup::Dates => "dates",
        errand_ffi::FfiGroup::Tags => "tags",
        errand_ffi::FfiGroup::Navigate => "navigate",
        errand_ffi::FfiGroup::Window => "window",
    }
}

fn legacy_scope(s: errand_ffi::FfiScope) -> &'static str {
    match s {
        errand_ffi::FfiScope::TextEditing => "text_editing",
        errand_ffi::FfiScope::Popover => "popover",
        errand_ffi::FfiScope::List => "list",
        errand_ffi::FfiScope::Window => "window",
    }
}

fn legacy_milestone(m: errand_ffi::FfiMilestone) -> &'static str {
    match m {
        errand_ffi::FfiMilestone::M1 => "m1",
        errand_ffi::FfiMilestone::M2 => "m2",
        errand_ffi::FfiMilestone::M3 => "m3",
        errand_ffi::FfiMilestone::V1_1 => "v1.1",
    }
}

/// 两个库都建出六种可搜索的东西加一个注；返回 (领域, 项目, 分组标题, 任务, 注, 标签)。
struct SearchFixture {
    area: String,
    project: String,
    heading: String,
    todo: String,
    note: String,
    tag: String,
}

fn ffi_search_fixture(core: &ErrandCore) -> SearchFixture {
    let made = |command: FfiCommand| core.execute(command, vec![]).unwrap().created_id.unwrap();
    let area = made(FfiCommand::CreateArea {
        title: "生活".into(),
    });
    let project = made(FfiCommand::CreateProject {
        title: "装修".into(),
        notes: String::new(),
        area: Some(area.clone()),
    });
    let heading = made(FfiCommand::CreateHeading {
        project: project.clone(),
        title: "第一步".into(),
    });
    let todo = made(FfiCommand::Create {
        title: "买猫粮".into(),
        notes: String::new(),
        target: FfiCreateTarget::Project {
            id: project.clone(),
        },
        after: None,
    });
    let note = made(FfiCommand::CreateNote {
        title: "备注一条".into(),
        notes: String::new(),
        target: FfiCreateTarget::Project {
            id: project.clone(),
        },
        after: None,
    });
    let tag = made(FfiCommand::CreateTag {
        title: "家里".into(),
        parent: None,
    });
    SearchFixture {
        area,
        project,
        heading,
        todo,
        note,
        tag,
    }
}

fn core_search_fixture(core: &Core) -> SearchFixture {
    let made = |command: Command| core.execute(command).unwrap().created_id().unwrap();
    let area = made(Command::CreateArea {
        title: "生活".into(),
    });
    let project = made(Command::CreateProject {
        title: "装修".into(),
        notes: String::new(),
        area: Some(area.clone()),
    });
    let heading = made(Command::CreateHeading {
        project: project.clone(),
        title: "第一步".into(),
    });
    let todo = made(Command::Create(NewTodo {
        title: "买猫粮".into(),
        target: CreateTarget::Project(project.clone()),
        ..NewTodo::default()
    }));
    let note = made(Command::CreateNote(NewTodo {
        title: "备注一条".into(),
        target: CreateTarget::Project(project.clone()),
        ..NewTodo::default()
    }));
    let tag = made(Command::CreateTag {
        title: "家里".into(),
        parent: None,
    });
    SearchFixture {
        area,
        project,
        heading,
        todo,
        note,
        tag,
    }
}

/// 六个搜索种类（含注）＋两值状态：和核心的 `as_str()` 逐条相同。
#[test]
fn output_search_hits_match_the_legacy_strings() {
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let plain = Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap();
    let f = ffi_search_fixture(&ffi);
    let g = core_search_fixture(&plain);
    for (query, fid, cid) in [
        ("生活", &f.area, &g.area),
        ("装修", &f.project, &g.project),
        ("第一步", &f.heading, &g.heading),
        ("买猫粮", &f.todo, &g.todo),
        ("备注", &f.note, &g.note),
        ("家里", &f.tag, &g.tag),
    ] {
        let typed = ffi
            .search(query.into(), errand_ffi::FfiSearchScope::Full)
            .unwrap()
            .into_iter()
            .find(|h| h.id == *fid)
            .expect("hit");
        let legacy = plain
            .search(query, errand_core::SearchScope::Full)
            .unwrap()
            .into_iter()
            .find(|h| h.id == *cid)
            .expect("hit");
        assert_eq!(legacy_search_hit_kind(typed.kind), legacy.kind.as_str());
        assert_eq!(legacy_status(typed.status), legacy_status_of(legacy.status));
    }
    // 取消折叠成完成：两值状态和三值状态各说各的，和类型化前一样。
    ffi.execute(
        FfiCommand::Cancel {
            ids: vec![f.todo.clone()],
        },
        vec![],
    )
    .unwrap();
    plain
        .execute(Command::Cancel {
            ids: vec![g.todo.clone()],
        })
        .unwrap();
    let typed = ffi
        .search("买猫粮".into(), errand_ffi::FfiSearchScope::Full)
        .unwrap()
        .remove(0);
    let legacy = plain
        .search("买猫粮", errand_core::SearchScope::Full)
        .unwrap()
        .remove(0);
    assert_eq!(legacy_status(typed.status), legacy_status_of(legacy.status));
    assert_eq!(legacy_status(typed.status), "completed");
    assert_eq!(
        legacy_item_status(ffi.item(f.todo).unwrap().status),
        plain.item(&g.todo).unwrap().status.as_str()
    );
    // A0 扁平查询也是两值。
    assert_eq!(
        legacy_status(ffi.query(FfiView::Anytime).unwrap()[0].status),
        legacy_status_of(plain.query(View::Anytime).unwrap()[0].status)
    );
}

/// 三种项（含注）的行与显示简介：种类、状态和类型化前的字符串相同。
#[test]
fn output_item_kind_and_info_match_the_legacy_strings() {
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let plain = Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap();
    let f = ffi_search_fixture(&ffi);
    let g = core_search_fixture(&plain);
    for (fid, cid) in [
        (&f.todo, &g.todo),
        (&f.project, &g.project),
        (&f.note, &g.note),
    ] {
        let row = ffi.item(fid.clone()).unwrap();
        let legacy = plain.item(cid).unwrap();
        assert_eq!(legacy_item_kind(row.kind), legacy.kind.as_str());
        assert_eq!(legacy_item_status(row.status), legacy.status.as_str());
        let info = ffi.item_info(fid.clone()).unwrap();
        let legacy_info = plain.item_info(cid).unwrap();
        assert_eq!(legacy_item_kind(info.kind), legacy_info.kind.as_str());
        assert_eq!(legacy_item_status(info.status), legacy_info.status.as_str());
    }
    assert_eq!(legacy_item_kind(ffi.item(f.note).unwrap().kind), "note");
}

/// 四个开始日桶：`When` 的拍平投影和类型化前逐字段相同（日子、今晚都还在原处）。
#[test]
fn output_start_bucket_matches_the_legacy_when_projection() {
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let plain = Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap();
    for (target, core_target) in [
        (FfiCreateTarget::Inbox, CreateTarget::Inbox),
        (FfiCreateTarget::Anytime, CreateTarget::Anytime),
        (FfiCreateTarget::Someday, CreateTarget::Someday),
        (
            FfiCreateTarget::On {
                date: "2026-12-25".into(),
            },
            CreateTarget::On("2026-12-25".into()),
        ),
        (FfiCreateTarget::Evening, CreateTarget::Evening),
    ] {
        let fid = ffi
            .execute(
                FfiCommand::Create {
                    title: "x".into(),
                    notes: String::new(),
                    target,
                    after: None,
                },
                vec![],
            )
            .unwrap()
            .created_id
            .unwrap();
        let cid = plain
            .execute(Command::Create(NewTodo {
                title: "x".into(),
                target: core_target,
                ..NewTodo::default()
            }))
            .unwrap()
            .created_id()
            .unwrap();
        let row = ffi.item(fid).unwrap();
        let legacy = plain.item(&cid).unwrap();
        let (bucket, date, evening) = match &legacy.when {
            errand_core::When::Inbox => ("inbox", None, false),
            errand_core::When::Anytime => ("anytime", None, false),
            errand_core::When::Someday => ("someday", None, false),
            errand_core::When::On { date, evening } => ("dated", Some(date.clone()), *evening),
        };
        assert_eq!(
            (
                legacy_start_bucket(row.start_bucket),
                row.start_date,
                row.evening
            ),
            (bucket, date, evening)
        );
    }
}

/// 重复的三种身份和规则的四个状态：和核心的 `as_str()` 相同。
#[test]
fn output_repeat_fields_match_the_legacy_strings() {
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let clock = ManualClock::at(TODAY, "09:00");
    let plain = Core::open_in_memory(clock.clone()).unwrap();
    let fid = ffi
        .execute(
            FfiCommand::Create {
                title: "例会".into(),
                notes: String::new(),
                target: FfiCreateTarget::Anytime,
                after: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let cid = plain
        .execute(Command::Create(NewTodo {
            title: "例会".into(),
            target: CreateTarget::Anytime,
            ..NewTodo::default()
        }))
        .unwrap()
        .created_id()
        .unwrap();
    let spec = |mode| FfiRepeatSpec {
        mode,
        rrule: "FREQ=DAILY".into(),
        anchor: Some(TODAY.into()),
        lead_days: None,
        reminder_time: None,
    };
    ffi.execute(
        FfiCommand::SetRepeat {
            id: fid.clone(),
            spec: spec(FfiRepeatMode::Schedule),
        },
        vec![],
    )
    .unwrap();
    plain
        .execute(Command::SetRepeat {
            id: cid.clone(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=DAILY".into(),
                anchor: Some(TODAY.into()),
                lead_days: None,
                reminder_time: None,
            },
        })
        .unwrap();
    let template = ffi.item(fid.clone()).unwrap();
    let legacy_template = plain.item(&cid).unwrap();
    assert_eq!(
        template.repeat_kind.map(legacy_repeat_kind),
        legacy_template.repeat.as_ref().map(|r| r.kind.as_str())
    );
    for (command, core_command) in [
        (
            FfiCommand::PauseRepeat {
                ids: vec![fid.clone()],
            },
            Command::PauseRepeat {
                ids: vec![cid.clone()],
            },
        ),
        (
            FfiCommand::ResumeRepeat {
                ids: vec![fid.clone()],
                next: None,
            },
            Command::ResumeRepeat {
                ids: vec![cid.clone()],
                next: None,
            },
        ),
    ] {
        ffi.execute(command, vec![]).unwrap();
        plain.execute(core_command).unwrap();
        let rule = ffi.repeat_rule(fid.clone()).unwrap();
        let legacy = plain.repeat_rule(&cid).unwrap();
        assert_eq!(legacy_repeat_state(rule.state), legacy.state.as_str());
        assert_eq!(legacy_repeat_mode_spelling(rule.mode), legacy.mode.as_str());
    }
    // 副本和预测行。
    ffi.set_today("2026-12-20".into()).unwrap();
    clock.set("2026-12-20");
    ffi.notify_system_event(errand_ffi::FfiSystemEvent::Tick)
        .unwrap();
    plain
        .notify_system_event(errand_core::SystemEvent::Tick)
        .unwrap();
    let rule_id = ffi.item(fid.clone()).unwrap().repeat_rule_id.unwrap();
    let legacy_rule_id = plain.item(&cid).unwrap().repeat.unwrap().rule_id;
    let copies = ffi.repeat_copies(rule_id).unwrap();
    let legacy_copies = plain.repeat_copies(&legacy_rule_id).unwrap();
    assert_eq!(copies.len(), legacy_copies.len());
    for (copy, legacy) in copies.iter().zip(&legacy_copies) {
        assert_eq!(
            copy.repeat_kind.map(legacy_repeat_kind),
            legacy.repeat.as_ref().map(|r| r.kind.as_str())
        );
    }
    let forecast = ffi
        .view(FfiViewKey::System {
            view: FfiView::Upcoming,
        })
        .unwrap()
        .into_iter()
        .flat_map(|s| s.rows)
        .find(|r| r.repeat_kind == Some(errand_ffi::FfiRepeatKind::Forecast))
        .expect("forecast row");
    assert_eq!(
        forecast.repeat_kind.map(legacy_repeat_kind),
        Some("forecast")
    );
}

/// 快照种类：磁盘库上跑一遍每日快照和恢复前快照。
#[test]
fn output_snapshot_kind_matches_the_legacy_string() {
    // 两个库各一份文件：每日快照一天只拍一次，同一个文件上第二个库就没有了。
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("ffi.sqlite").to_string_lossy().into_owned();
    let other = dir.path().join("core.sqlite");
    let ffi = ErrandCore::open(path.clone(), Some(TODAY.into())).unwrap();
    let plain = Core::open(&other, ManualClock::at(TODAY, "09:00")).unwrap();
    let snap = ffi
        .notify_system_event(errand_ffi::FfiSystemEvent::Launch)
        .unwrap()
        .snapshot
        .expect("daily snapshot");
    let legacy = plain
        .notify_system_event(errand_core::SystemEvent::Launch)
        .unwrap()
        .snapshot
        .expect("daily snapshot");
    assert_eq!(legacy_snapshot_kind(snap.kind), legacy.kind.as_str());
    ffi.restore(snap.path.clone()).unwrap();
    let kinds: Vec<&str> = ffi
        .snapshots()
        .unwrap()
        .into_iter()
        .map(|s| legacy_snapshot_kind(s.kind))
        .collect();
    assert!(kinds.contains(&"pre_restore"));
}

/// 命令目录：分组、作用域、阶段和当前阶段都还原成核心自己的写法。
#[test]
fn output_command_catalog_matches_the_legacy_strings() {
    let catalog = errand_ffi::command_catalog();
    assert_eq!(
        legacy_milestone(catalog.current_milestone),
        errand_core::commands::CURRENT_MILESTONE.as_str()
    );
    let legacy = errand_core::commands::catalog();
    assert_eq!(catalog.commands.len(), legacy.len());
    for (typed, spec) in catalog.commands.iter().zip(legacy) {
        assert_eq!(typed.id, spec.id);
        assert_eq!(legacy_group(typed.group), spec.group.as_str());
        assert_eq!(legacy_scope(typed.scope), spec.scope.as_str());
        assert_eq!(legacy_milestone(typed.milestone), spec.milestone.as_str());
    }
}

/// Find Items 的四个筛选：枚举映射的结果和类型化前 `parse(字符串)` 的结果选出一样的行。
#[test]
fn output_find_filters_match_the_legacy_string_parse() {
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let plain = Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap();
    let f = ffi_search_fixture(&ffi);
    let g = core_search_fixture(&plain);
    let base = |q: &mut errand_core::FindQuery| {
        q.limit = errand_core::FIND_LIMIT;
    };
    let kinds = [
        (errand_ffi::FfiFindKind::Todo, "todo"),
        (errand_ffi::FfiFindKind::Heading, "heading"),
        (errand_ffi::FfiFindKind::Project, "project"),
        (errand_ffi::FfiFindKind::Area, "area"),
    ];
    for (typed, legacy) in kinds {
        let mut q = errand_core::FindQuery::default();
        base(&mut q);
        q.kind = errand_core::FindKind::parse(legacy);
        let want = plain.find_items(&q).unwrap();
        let got = ffi
            .find_items(errand_ffi::FfiFindQuery {
                kind: Some(typed),
                ..ffi_find_all()
            })
            .unwrap();
        assert_eq!(got.len(), want.len(), "{legacy}");
        assert_eq!(got.contains(&f.todo), want.contains(&g.todo), "{legacy}");
        assert_eq!(got.contains(&f.area), want.contains(&g.area), "{legacy}");
        assert_eq!(
            got.contains(&f.heading),
            want.contains(&g.heading),
            "{legacy}"
        );
        assert_eq!(
            got.contains(&f.project),
            want.contains(&g.project),
            "{legacy}"
        );
    }
    for (typed, legacy) in [
        (errand_ffi::FfiFindStart::OnDate, "on_date"),
        (errand_ffi::FfiFindStart::Anytime, "anytime"),
        (errand_ffi::FfiFindStart::Someday, "someday"),
    ] {
        let mut q = errand_core::FindQuery::default();
        base(&mut q);
        q.start = errand_core::FindStart::parse(legacy);
        let want = plain.find_items(&q).unwrap();
        let got = ffi
            .find_items(errand_ffi::FfiFindQuery {
                start: Some(typed),
                ..ffi_find_all()
            })
            .unwrap();
        assert_eq!(got.len(), want.len(), "{legacy}");
    }
    for (typed, legacy) in [
        (errand_ffi::FfiItemStatus::Open, "open"),
        (errand_ffi::FfiItemStatus::Completed, "completed"),
        (errand_ffi::FfiItemStatus::Canceled, "canceled"),
    ] {
        let mut q = errand_core::FindQuery::default();
        base(&mut q);
        q.status = Some(legacy_find_status(legacy));
        let want = plain.find_items(&q).unwrap();
        let got = ffi
            .find_items(errand_ffi::FfiFindQuery {
                status: Some(typed),
                ..ffi_find_all()
            })
            .unwrap();
        assert_eq!(got.len(), want.len(), "{legacy}");
    }
    for (typed, legacy) in [
        (errand_ffi::FfiFindSort::Title, "title"),
        (errand_ffi::FfiFindSort::Start, "start"),
        (errand_ffi::FfiFindSort::Reminder, "reminder"),
        (errand_ffi::FfiFindSort::Deadline, "deadline"),
        (errand_ffi::FfiFindSort::Completion, "completion"),
        (errand_ffi::FfiFindSort::Creation, "creation"),
        (errand_ffi::FfiFindSort::Modification, "modification"),
        (errand_ffi::FfiFindSort::Random, "random"),
    ] {
        let mut q = errand_core::FindQuery::default();
        base(&mut q);
        // 只排任务：结果都是 items 的行，标题取得到（分组标题、领域不是）。
        q.kind = errand_core::FindKind::parse("todo");
        q.sort = errand_core::FindSort::parse(legacy);
        let want: Vec<String> = plain
            .find_items(&q)
            .unwrap()
            .into_iter()
            .map(|id| plain.item(&id).unwrap().title)
            .collect();
        let got: Vec<String> = ffi
            .find_items(errand_ffi::FfiFindQuery {
                kind: Some(errand_ffi::FfiFindKind::Todo),
                sort: Some(typed),
                ..ffi_find_all()
            })
            .unwrap()
            .into_iter()
            .map(|id| ffi.item(id).unwrap().title)
            .collect();
        if legacy == "random" {
            // 随机排序两个库各自抽签：只比集合。
            let (mut g, mut w) = (got.clone(), want.clone());
            g.sort();
            w.sort();
            assert_eq!(g, w, "{legacy}");
        } else {
            assert_eq!(got, want, "{legacy}");
        }
    }
}

/// 类型化前 find_query 里的状态解析（原样）。
fn legacy_find_status(s: &str) -> ItemStatus {
    match s {
        "open" => ItemStatus::Open,
        "completed" => ItemStatus::Completed,
        "canceled" => ItemStatus::Canceled,
        other => panic!("unknown status `{other}`"),
    }
}

/// 不筛任何条件的 Find Items（和 ffi_organize 的 empty_find 一样）。
fn ffi_find_all() -> errand_ffi::FfiFindQuery {
    errand_ffi::FfiFindQuery {
        kind: None,
        title: None,
        notes: None,
        parent_id: None,
        is_inbox: None,
        start: None,
        start_date: None,
        evening: None,
        reminder_from: None,
        reminder_to: None,
        deadline: None,
        tag: None,
        all_matching_tags: None,
        status: None,
        completion_from: None,
        completion_to: None,
        is_logged: None,
        creation_from: None,
        creation_to: None,
        modification_from: None,
        modification_to: None,
        id: None,
        sort: None,
        limit: 500,
    }
}

/// 类型化之前 `From<UrlOutcome> for FfiUrlOutcome` 的拍平写法（原样）：
/// (kind, id, view)。`Windows` / `Text` 的数据当时就丢掉了，这里也一样。
fn legacy_url_outcome(
    o: errand_ffi::FfiUrlOutcome,
) -> (&'static str, Option<String>, Option<String>) {
    match o {
        errand_ffi::FfiUrlOutcome::Created { id } => ("created", Some(id), None),
        errand_ffi::FfiUrlOutcome::ShowItem { id } => ("show_item", Some(id), None),
        errand_ffi::FfiUrlOutcome::ShowView { view } => ("show_view", None, Some(view)),
        errand_ffi::FfiUrlOutcome::Changed { id } => ("changed", Some(id), None),
        errand_ffi::FfiUrlOutcome::Windows => ("windows", None, None),
        errand_ffi::FfiUrlOutcome::Text => ("text", None, None),
    }
}

/// 六个 URL 结果：类型化后的变体还原成 (kind, id, view)，和核心 `UrlOutcome` 的旧拍平逐字段相同。
#[test]
fn output_url_outcomes_match_the_legacy_flat_record() {
    use errand_core::quick_entry::UrlOutcome;
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let plain = Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap();
    ffi.set_external_add_allowed(true).unwrap();
    plain.set_external_add_allowed(true).unwrap();
    let fid = ffi
        .execute(
            FfiCommand::Create {
                title: "x".into(),
                notes: String::new(),
                target: FfiCreateTarget::Inbox,
                after: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let cid = plain
        .execute(Command::Create(NewTodo {
            title: "x".into(),
            ..NewTodo::default()
        }))
        .unwrap()
        .created_id()
        .unwrap();
    let area_f = ffi
        .execute(
            FfiCommand::CreateArea {
                title: "生活".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let area_c = plain
        .execute(Command::CreateArea {
            title: "生活".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let urls = [
        (
            "errand://add?title=y".to_string(),
            "errand://add?title=y".to_string(),
        ),
        (
            format!("errand://show?id={fid}"),
            format!("errand://show?id={cid}"),
        ),
        (
            "errand://show?view=upcoming".to_string(),
            "errand://show?view=upcoming".to_string(),
        ),
        (
            format!("errand://rename-area?area={area_f}&title=z"),
            format!("errand://rename-area?area={area_c}&title=z"),
        ),
        (
            "errand://windows".to_string(),
            "errand://windows".to_string(),
        ),
    ];
    let flat = |o: &UrlOutcome| -> (&'static str, Option<String>, Option<String>) {
        match o {
            UrlOutcome::Created { id } => ("created", Some(id.clone()), None),
            UrlOutcome::ShowItem { id } => ("show_item", Some(id.clone()), None),
            UrlOutcome::ShowView { view } => ("show_view", None, Some(view.clone())),
            UrlOutcome::Changed { id } => ("changed", Some(id.clone()), None),
            UrlOutcome::Windows { .. } => ("windows", None, None),
            UrlOutcome::Text { .. } => ("text", None, None),
        }
    };
    for (f, c) in urls {
        let typed = legacy_url_outcome(ffi.open_url(f.clone()).unwrap());
        let legacy = flat(&plain.open_url(&c).unwrap());
        // ID 两个库各自一套：比种类和「有没有带 ID / 视图键」，视图键逐字节比。
        assert_eq!(typed.0, legacy.0, "{f}");
        assert_eq!(typed.1.is_some(), legacy.1.is_some(), "{f}");
        assert_eq!(typed.2, legacy.2, "{f}");
    }
    // `copy` 只答命令行：经 socket 走同一条 typed 路径。
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("d.sock").to_string_lossy().into_owned();
    let server = ffi
        .clone()
        .start_ipc(socket.clone(), "截止日期：".into())
        .unwrap();
    let typed = legacy_url_outcome(
        errand_ffi::send_ipc(socket.clone(), format!("errand://copy?as=text&id={fid}")).unwrap(),
    );
    let legacy = flat(
        &plain
            .answer_url(&format!("errand://copy?as=text&id={cid}"), "截止日期：")
            .unwrap(),
    );
    assert_eq!(
        (typed.0, typed.1.is_some(), typed.2.clone()),
        (legacy.0, legacy.1.is_some(), legacy.2)
    );
    assert_eq!(typed.0, "text");
    server.stop();
}

/// 类型化之前 `From<Section> for FfiSection` 的拍平写法（原样抄下来）：
/// (kind, date, heading_id, heading_title, container_id, container_title, container_evening)。
type FlatSection = (
    &'static str,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<String>,
    Option<String>,
    bool,
);

fn legacy_section_kind(k: &errand_core::SectionKind) -> FlatSection {
    use errand_core::{ContainerKind, SectionKind};
    let (mut container_id, mut container_title, mut container_evening) = (None, None, false);
    let (kind, date, heading_id, heading_title) = match k {
        SectionKind::Plain => ("plain", None, None, None),
        SectionKind::Evening => ("evening", None, None, None),
        SectionKind::Day(d) => ("day", Some(d.clone()), None, None),
        SectionKind::Month(d) => ("month", Some(d.clone()), None, None),
        SectionKind::ClosedOn(d) => ("closed_on", Some(d.clone()), None, None),
        SectionKind::Heading { id, title } => {
            ("heading", None, Some(id.clone()), Some(title.clone()))
        }
        SectionKind::Paused => ("paused", None, None, None),
        SectionKind::Later { area } => {
            container_id = area.clone();
            ("later", None, None, None)
        }
        SectionKind::Logged => ("logged", None, None, None),
        SectionKind::ActiveProjects => ("active_projects", None, None, None),
        SectionKind::Upcoming => ("upcoming", None, None, None),
        SectionKind::Someday => ("someday", None, None, None),
        SectionKind::Overdue => ("overdue", None, None, None),
        SectionKind::Year(d) => ("year", Some(d.clone()), None, None),
        SectionKind::Container {
            kind,
            id,
            title,
            evening,
        } => {
            (container_id, container_title, container_evening) =
                (Some(id.clone()), Some(title.clone()), *evening);
            let kind = match kind {
                ContainerKind::Area => "area",
                ContainerKind::Project => "project",
            };
            (kind, None, None, None)
        }
    };
    (
        kind,
        date,
        heading_id,
        heading_title,
        container_id,
        container_title,
        container_evening,
    )
}

/// 反方向：类型化后的 payload 还原成同一套扁平字段（测试自己的表，不调用生产映射）。
fn flat_of_typed(k: &errand_ffi::FfiSectionKind) -> FlatSection {
    use errand_ffi::{FfiContainerKind, FfiSectionKind};
    let none = (None, None, None, None, None, false);
    let (kind, date, hid, htitle, cid, ctitle, cevening) = match k {
        FfiSectionKind::Plain => ("plain", none.0, none.1, none.2, none.3, none.4, false),
        FfiSectionKind::Evening => ("evening", None, None, None, None, None, false),
        FfiSectionKind::Day { date } => ("day", Some(date.clone()), None, None, None, None, false),
        FfiSectionKind::Month { date } => {
            ("month", Some(date.clone()), None, None, None, None, false)
        }
        FfiSectionKind::ClosedOn { date } => (
            "closed_on",
            Some(date.clone()),
            None,
            None,
            None,
            None,
            false,
        ),
        FfiSectionKind::Heading { id, title } => (
            "heading",
            None,
            Some(id.clone()),
            Some(title.clone()),
            None,
            None,
            false,
        ),
        FfiSectionKind::Paused => ("paused", None, None, None, None, None, false),
        FfiSectionKind::Later { area } => ("later", None, None, None, area.clone(), None, false),
        FfiSectionKind::Logged => ("logged", None, None, None, None, None, false),
        FfiSectionKind::ActiveProjects => ("active_projects", None, None, None, None, None, false),
        FfiSectionKind::Upcoming => ("upcoming", None, None, None, None, None, false),
        FfiSectionKind::Someday => ("someday", None, None, None, None, None, false),
        FfiSectionKind::Overdue => ("overdue", None, None, None, None, None, false),
        FfiSectionKind::Year { date } => {
            ("year", Some(date.clone()), None, None, None, None, false)
        }
        FfiSectionKind::Container {
            kind,
            id,
            title,
            is_evening,
        } => (
            match kind {
                FfiContainerKind::Area => "area",
                FfiContainerKind::Project => "project",
            },
            None,
            None,
            None,
            Some(id.clone()),
            Some(title.clone()),
            *is_evening,
        ),
    };
    (kind, date, hid, htitle, cid, ctitle, cevening)
}

/// 七个系统视图 ＋ 几个列表页：每个分组的七个扁平字段和类型化前逐字段相同，行数也相同。
#[test]
fn output_sections_match_the_legacy_flat_record() {
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let plain = Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap();
    let f = ffi_fixture(&ffi, FfiCreateTarget::Anytime);
    let g = core_fixture(&plain, CreateTarget::Anytime);
    // 让尽可能多的分组种类出现：今晚、某天、截止日、已完成、分组标题。
    for (fid, cid) in [(&f.first, &g.first), (&f.second, &g.second)] {
        ffi.execute(
            FfiCommand::SetDeadline {
                ids: vec![fid.clone()],
                deadline: "2026-12-17".into(),
            },
            vec![],
        )
        .unwrap();
        plain
            .execute(Command::SetDeadline {
                ids: vec![cid.clone()],
                deadline: "2026-12-17".into(),
            })
            .unwrap();
    }
    ffi.execute(
        FfiCommand::Complete {
            ids: vec![f.second.clone()],
        },
        vec![],
    )
    .unwrap();
    plain
        .execute(Command::Complete {
            ids: vec![g.second.clone()],
        })
        .unwrap();
    ffi.execute(
        FfiCommand::SetWhen {
            ids: vec![f.first.clone()],
            when: FfiWhenInput::Evening,
        },
        vec![],
    )
    .unwrap();
    plain
        .execute(Command::SetWhen {
            ids: vec![g.first.clone()],
            when: WhenInput::Evening,
        })
        .unwrap();

    let pages = [
        "inbox", "today", "upcoming", "anytime", "someday", "logbook", "trash",
    ];
    for (key, view) in pages.iter().zip(TYPED_VIEWS) {
        let typed = ffi.view(FfiViewKey::System { view }).unwrap();
        let legacy = plain
            .view(&ViewKey::System(View::parse(key).expect("system view")))
            .unwrap();
        assert_eq!(typed.len(), legacy.sections.len(), "{key}");
        for (t, l) in typed.iter().zip(&legacy.sections) {
            assert_eq!(
                flat_of_typed(&t.kind),
                legacy_section_kind(&l.kind),
                "{key}"
            );
            assert_eq!(t.rows.len(), l.rows.len(), "{key}");
        }
    }
    // 列表页：领域页（upcoming / someday 组）、所有项目（容器 / later / logged）、有截止日期（overdue / year）。
    let container_page = |list: FfiListKey| FfiPageKey::View {
        key: FfiViewKey::List { key: list },
    };
    for (fkey, ckey) in [
        (
            Some(container_page(FfiListKey::Area { id: f.area.clone() })),
            format!("area:{}", g.area),
        ),
        (None, "all_projects".to_string()),
        (None, "deadlines".to_string()),
        (
            Some(container_page(FfiListKey::Project {
                id: f.project.clone(),
            })),
            format!("project:{}", g.project),
        ),
    ] {
        let typed = match (&fkey, ckey.as_str()) {
            (Some(key), _) => ffi.list_page(key.clone(), vec![], false).unwrap().sections,
            (None, "deadlines") => ffi.deadlines().unwrap(),
            (None, _) => ffi.all_projects().unwrap(),
        };
        let legacy = if ckey == "deadlines" {
            plain.deadlines().unwrap().sections
        } else if ckey == "all_projects" {
            plain.all_projects().unwrap().sections
        } else {
            let (prefix, id) = ckey.split_once(':').expect("container key");
            let key = match prefix {
                "area" => ListKey::Area(id.into()),
                _ => ListKey::Project(id.into()),
            };
            plain
                .list_page(&errand_core::ListQuery {
                    key: errand_core::PageKey::View(ViewKey::List(key)),
                    tags: vec![],
                    hide_later: false,
                })
                .unwrap()
                .sections
        };
        assert_eq!(typed.len(), legacy.len(), "{ckey}");
        // ID 两个库各自一套：按建立顺序换成同一个别名再比。
        let alias = |flat: FlatSection, ids: [(&str, &str); 3]| -> FlatSection {
            let sub = |v: Option<String>| {
                v.map(|v| {
                    ids.iter()
                        .find(|(id, _)| *id == v)
                        .map(|(_, name)| name.to_string())
                        .unwrap_or(v)
                })
            };
            (
                flat.0,
                flat.1,
                sub(flat.2),
                sub(flat.3),
                sub(flat.4),
                flat.5,
                flat.6,
            )
        };
        let fa = [
            (f.area.as_str(), "area1"),
            (f.project.as_str(), "project1"),
            (f.heading.as_str(), "heading1"),
        ];
        let ga = [
            (g.area.as_str(), "area1"),
            (g.project.as_str(), "project1"),
            (g.heading.as_str(), "heading1"),
        ];
        for (t, l) in typed.iter().zip(&legacy) {
            assert_eq!(
                alias(flat_of_typed(&t.kind), fa),
                alias(legacy_section_kind(&l.kind), ga),
                "{ckey}"
            );
        }
    }
}

/// 类型化之前 `date_parse()` / `From<DateCandidate>` 的拍平写法（原样）：
/// (when, day) 和 (label_kind, offset_count, offset_unit)。
fn legacy_parsed_when(w: &errand_ffi::FfiParsedWhen) -> (&'static str, Option<String>) {
    match w {
        errand_ffi::FfiParsedWhen::On { date } => ("on", Some(date.clone())),
        errand_ffi::FfiParsedWhen::Evening => ("evening", None),
        errand_ffi::FfiParsedWhen::Someday => ("someday", None),
        errand_ffi::FfiParsedWhen::Anytime => ("anytime", None),
    }
}

fn legacy_candidate_label(
    l: errand_ffi::FfiCandidateLabel,
) -> (&'static str, Option<i64>, Option<&'static str>) {
    use errand_ffi::{FfiCandidateLabel, FfiOffsetUnit};
    match l {
        FfiCandidateLabel::Today => ("today", None, None),
        FfiCandidateLabel::Tomorrow => ("tomorrow", None, None),
        FfiCandidateLabel::Evening => ("evening", None, None),
        FfiCandidateLabel::Someday => ("someday", None, None),
        FfiCandidateLabel::Anytime => ("anytime", None, None),
        FfiCandidateLabel::Date => ("date", None, None),
        FfiCandidateLabel::Offset { count, unit } => (
            "offset",
            Some(count),
            Some(match unit {
                FfiOffsetUnit::Day => "day",
                FfiOffsetUnit::Week => "week",
                FfiOffsetUnit::Month => "month",
                FfiOffsetUnit::Year => "year",
            }),
        ),
    }
}

/// 日期预览与候选：类型化后的 payload 还原成扁平字段，和核心 `ParsedWhen` / `CandidateLabel`
/// 的旧写法逐字段相同（同一批输入，两个库各跑一遍）。
#[test]
fn output_dates_match_the_legacy_flat_fields() {
    use errand_core::nlp_date::{CandidateLabel, OffsetUnit, ParsedWhen};
    let ffi = ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap();
    let plain = Core::open_in_memory(ManualClock::at(TODAY, "09:00")).unwrap();
    let core_when = |w: &ParsedWhen| -> (&'static str, Option<String>) {
        match w {
            ParsedWhen::On(d) => ("on", Some(d.clone())),
            ParsedWhen::Evening => ("evening", None),
            ParsedWhen::Someday => ("someday", None),
            ParsedWhen::Anytime => ("anytime", None),
        }
    };
    for text in [
        "买牛奶 明天 下午3点",
        "tonight",
        "someday",
        "2月30日交报告",
        "tom",
    ] {
        let typed = ffi.parse_date(text.into(), vec![]).unwrap();
        let legacy = plain.parse_date(text, &[]).unwrap();
        assert_eq!(
            typed.when.as_ref().map(legacy_parsed_when),
            legacy.when.as_ref().map(core_when),
            "{text}"
        );
        assert_eq!(typed.title, legacy.title, "{text}");
        assert_eq!(typed.reminder_time, legacy.reminder_time, "{text}");
    }
    let core_label = |l: CandidateLabel| -> (&'static str, Option<i64>, Option<&'static str>) {
        match l {
            CandidateLabel::Today => ("today", None, None),
            CandidateLabel::Tomorrow => ("tomorrow", None, None),
            CandidateLabel::Evening => ("evening", None, None),
            CandidateLabel::Someday => ("someday", None, None),
            CandidateLabel::Anytime => ("anytime", None, None),
            CandidateLabel::Date => ("date", None, None),
            CandidateLabel::Offset { count, unit } => (
                "offset",
                Some(count),
                Some(match unit {
                    OffsetUnit::Day => "day",
                    OffsetUnit::Week => "week",
                    OffsetUnit::Month => "month",
                    OffsetUnit::Year => "year",
                }),
            ),
        }
    };
    for (text, mode, core_mode, day_first) in [
        (
            "10w",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "today",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "tonight",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "someday",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "anytime",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "2027-03-10",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "10-3",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            true,
        ),
        (
            "tues 8am",
            errand_ffi::FfiCandidateMode::Deadline,
            errand_core::nlp_date::CandidateMode::Deadline,
            false,
        ),
        (
            "3 months",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "2y",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
        (
            "5d",
            errand_ffi::FfiCandidateMode::When,
            errand_core::nlp_date::CandidateMode::When,
            false,
        ),
    ] {
        let typed = ffi
            .parse_date_candidates(text.into(), mode, day_first)
            .unwrap();
        let legacy = plain
            .parse_date_candidates(text, core_mode, day_first)
            .unwrap();
        assert_eq!(typed.len(), legacy.len(), "{text}");
        for (t, l) in typed.iter().zip(&legacy) {
            assert_eq!(legacy_parsed_when(&t.when), core_when(&l.when), "{text}");
            assert_eq!(
                legacy_candidate_label(t.label),
                core_label(l.label),
                "{text}"
            );
            assert_eq!(t.time, l.time, "{text}");
            assert_eq!(t.text, l.text, "{text}");
            assert_eq!(t.time_ignored, l.time_ignored, "{text}");
        }
    }
}
