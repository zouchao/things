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
    command_id, ErrandCore, FfiCommand, FfiCreateTarget, FfiDayStep, FfiItemStatus, FfiListTarget,
    FfiNudge, FfiOrderList, FfiRemaining, FfiRepeatMode, FfiRepeatSpec, FfiWhenInput,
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

fn ffi_snapshot(core: &ErrandCore) -> Vec<(String, Vec<Row>)> {
    VIEWS
        .iter()
        .map(|key| {
            let rows = core
                .view((*key).into())
                .unwrap()
                .into_iter()
                .flat_map(|s| s.rows)
                .map(|r| Row {
                    title: r.title,
                    kind: r.kind,
                    status: r.status,
                    bucket: r.start_bucket,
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
                        kind: r.kind.clone(),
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
            ffi.repeat_rule(f.first).unwrap().mode,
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
            let group = format!("{kind}:{ffi_container}");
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
        assert_eq!(ffi.log_mode().unwrap(), plain.log_mode().unwrap().as_str());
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
