//! N57 Stage 2a：命令入参类型化。每个类型化的入参在这里逐个变体核对——合法值映射到正确的核心
//! 枚举（命令 ID 或执行结果看得见），非法态在类型里就写不出来（`WhenInput::On` 必带日期、
//! `Close.status` 只能是这三个、排序列表的组变体只有 `Option<list key>`）。
//!
//! 表驱动的穷尽表：新增一个 Ffi 变体而忘了在这里覆盖，`to_command` 的穷尽 match 会先编译报错；
//! 这些表钉住的是「每个变体到哪个核心值」，不是「有没有报错」。

use std::sync::Arc;

use errand_ffi::{
    command_id, ErrandCore, FfiCommand, FfiCreateTarget, FfiDayStep, FfiError, FfiItemRow,
    FfiItemStatus, FfiListKey, FfiListTarget, FfiNudge, FfiOrderList, FfiPageKey, FfiRemaining,
    FfiRepeatMode, FfiRepeatSpec, FfiRescheduleTo, FfiStartBucket, FfiView, FfiViewKey,
    FfiWhenInput,
};

const TODAY: &str = "2026-12-18";

/// 一个分组排序用例：排序列表、所在的系统视图、容器 ID、期望的领域与项目归属。
type GroupCase = (
    FfiOrderList,
    FfiView,
    String,
    Option<String>,
    Option<String>,
);

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap()
}

fn code(err: FfiError) -> String {
    match err {
        FfiError::Failed { code, .. } => code,
    }
}

fn create(core: &ErrandCore, title: &str, target: FfiCreateTarget) -> String {
    core.execute(
        FfiCommand::Create {
            title: title.into(),
            notes: String::new(),
            target,
            after: None,
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

fn project(core: &ErrandCore, title: &str, area: Option<String>) -> String {
    core.execute(
        FfiCommand::CreateProject {
            title: title.into(),
            notes: String::new(),
            area,
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

fn area(core: &ErrandCore, title: &str) -> String {
    core.execute(
        FfiCommand::CreateArea {
            title: title.into(),
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

fn heading(core: &ErrandCore, project: &str, title: &str) -> String {
    core.execute(
        FfiCommand::CreateHeading {
            project: project.into(),
            title: title.into(),
        },
        vec![],
    )
    .unwrap()
    .created_id
    .unwrap()
}

fn row(core: &ErrandCore, id: &str) -> FfiItemRow {
    core.item(id.into()).unwrap()
}

/// 系统视图键。
fn sys(view: FfiView) -> FfiViewKey {
    FfiViewKey::System { view }
}

/// 系统视图的列表页键。
fn view_page(view: FfiView) -> FfiPageKey {
    FfiPageKey::View { key: sys(view) }
}

/// 视图里的行 ID，按显示顺序。
fn ids(core: &ErrandCore, key: FfiViewKey) -> Vec<String> {
    core.view(key)
        .unwrap()
        .into_iter()
        .flat_map(|s| s.rows)
        .map(|r| r.id)
        .collect()
}

/// 列表页里某一组的行 ID（随时、某天按领域和项目分组，F1）。`None` 是最前面没有容器的那一组。
fn group_ids(core: &ErrandCore, key: FfiPageKey, container: Option<&str>) -> Vec<String> {
    core.list_page(key, vec![], false)
        .unwrap()
        .sections
        .into_iter()
        .filter(|s| {
            // 类型化前的 container_id：只有容器组和「以后的项目」组带它。
            let id = match &s.kind {
                errand_ffi::FfiSectionKind::Container { id, .. } => Some(id.as_str()),
                errand_ffi::FfiSectionKind::Later { area } => area.as_deref(),
                _ => None,
            };
            id == container
        })
        .flat_map(|s| s.rows)
        .map(|r| r.id)
        .collect()
}

// MARK: WhenInput（payload 枚举：On 必带日期）

#[test]
fn typed_when_input_reaches_every_core_variant() {
    for (when, id) in [
        (FfiWhenInput::Today, "when.today"),
        (FfiWhenInput::Evening, "when.evening"),
        (FfiWhenInput::Anytime, "when.anytime"),
        (FfiWhenInput::Someday, "when.someday"),
        (
            FfiWhenInput::On {
                date: "2026-12-20".into(),
            },
            "when.set",
        ),
    ] {
        assert_eq!(
            command_id(FfiCommand::SetWhen {
                ids: vec![],
                when: when.clone(),
            })
            .unwrap(),
            id,
            "{when:?}"
        );
    }
}

#[test]
fn typed_when_input_carries_its_date_and_bucket() {
    let core = core();
    for (when, bucket, date, evening) in [
        (
            FfiWhenInput::Today,
            FfiStartBucket::Dated,
            Some(TODAY),
            false,
        ),
        (
            FfiWhenInput::Evening,
            FfiStartBucket::Dated,
            Some(TODAY),
            true,
        ),
        (FfiWhenInput::Anytime, FfiStartBucket::Anytime, None, false),
        (FfiWhenInput::Someday, FfiStartBucket::Someday, None, false),
        (
            FfiWhenInput::On {
                date: "2026-12-25".into(),
            },
            FfiStartBucket::Dated,
            Some("2026-12-25"),
            false,
        ),
    ] {
        let a = create(&core, "a", FfiCreateTarget::Inbox);
        core.execute(
            FfiCommand::SetWhen {
                ids: vec![a.clone()],
                when,
            },
            vec![],
        )
        .unwrap();
        let r = row(&core, &a);
        assert_eq!(
            (r.start_bucket, r.start_date.as_deref(), r.evening),
            (bucket, date, evening)
        );
    }
}

// MARK: DayStep

#[test]
fn typed_day_step_reaches_every_core_variant() {
    for (step, when_id, deadline_id) in [
        (FfiDayStep::NextDay, "when.next_day", "deadline.next_day"),
        (FfiDayStep::PrevDay, "when.prev_day", "deadline.prev_day"),
        (FfiDayStep::NextWeek, "when.next_week", "deadline.next_week"),
        (FfiDayStep::PrevWeek, "when.prev_week", "deadline.prev_week"),
    ] {
        assert_eq!(
            command_id(FfiCommand::ShiftWhen { ids: vec![], step }).unwrap(),
            when_id
        );
        assert_eq!(
            command_id(FfiCommand::ShiftDeadline { ids: vec![], step }).unwrap(),
            deadline_id
        );
    }
}

#[test]
fn typed_day_step_moves_the_stored_day() {
    let core = core();
    let a = create(&core, "a", FfiCreateTarget::Today);
    core.execute(
        FfiCommand::SetDeadline {
            ids: vec![a.clone()],
            deadline: TODAY.into(),
        },
        vec![],
    )
    .unwrap();
    for (step, day) in [
        (FfiDayStep::NextDay, "2026-12-19"),
        (FfiDayStep::NextWeek, "2026-12-26"),
        (FfiDayStep::PrevWeek, "2026-12-19"),
        (FfiDayStep::PrevDay, "2026-12-18"),
    ] {
        core.execute(
            FfiCommand::ShiftWhen {
                ids: vec![a.clone()],
                step,
            },
            vec![],
        )
        .unwrap();
        assert_eq!(row(&core, &a).start_date.as_deref(), Some(day));
    }
    for (step, day) in [
        (FfiDayStep::NextDay, "2026-12-19"),
        (FfiDayStep::PrevDay, "2026-12-18"),
        (FfiDayStep::NextWeek, "2026-12-25"),
        (FfiDayStep::PrevWeek, "2026-12-18"),
    ] {
        core.execute(
            FfiCommand::ShiftDeadline {
                ids: vec![a.clone()],
                step,
            },
            vec![],
        )
        .unwrap();
        assert_eq!(row(&core, &a).deadline.as_deref(), Some(day));
    }
}

// MARK: Nudge

#[test]
fn typed_nudge_reaches_every_core_variant() {
    for (direction, id) in [
        (FfiNudge::Up, "todo.move_up"),
        (FfiNudge::Down, "todo.move_down"),
        (FfiNudge::Top, "todo.move_top"),
        (FfiNudge::Bottom, "todo.move_bottom"),
    ] {
        assert_eq!(
            command_id(FfiCommand::Nudge {
                ids: vec![],
                list: FfiOrderList::Inbox,
                direction,
            })
            .unwrap(),
            id
        );
    }
}

#[test]
fn typed_nudge_moves_the_row_in_the_list() {
    for (direction, want) in [
        (FfiNudge::Up, vec!["b", "a", "c"]),
        (FfiNudge::Down, vec!["a", "c", "b"]),
        (FfiNudge::Top, vec!["b", "a", "c"]),
        (FfiNudge::Bottom, vec!["a", "c", "b"]),
    ] {
        let core = core();
        let a = create(&core, "a", FfiCreateTarget::Inbox);
        let b = create(&core, "b", FfiCreateTarget::Inbox);
        let c = create(&core, "c", FfiCreateTarget::Inbox);
        core.execute(
            FfiCommand::Nudge {
                ids: vec![b.clone()],
                list: FfiOrderList::Inbox,
                direction,
            },
            vec![],
        )
        .unwrap();
        let titles: Vec<String> = ids(&core, sys(FfiView::Inbox))
            .into_iter()
            .map(|id| row(&core, &id).title)
            .collect();
        let expected: Vec<String> = want
            .into_iter()
            .map(|t| match t {
                "a" => a.clone(),
                "b" => b.clone(),
                _ => c.clone(),
            })
            .map(|id| row(&core, &id).title)
            .collect();
        assert_eq!(titles, expected);
    }
}

// MARK: ItemStatus（Close.status）

#[test]
fn typed_close_status_reaches_completed_and_canceled() {
    for (status, id) in [
        (FfiItemStatus::Completed, "todo.complete"),
        (FfiItemStatus::Canceled, "todo.cancel"),
    ] {
        assert_eq!(
            command_id(FfiCommand::Close {
                ids: vec![],
                status,
                remaining: None,
            })
            .unwrap(),
            id
        );
    }
    // Open 是可表示的（枚举镜像核心的 ItemStatus），核心照旧拒绝：错误码不变。
    let core = core();
    let a = create(&core, "a", FfiCreateTarget::Inbox);
    assert_eq!(
        code(
            core.execute(
                FfiCommand::Close {
                    ids: vec![a],
                    status: FfiItemStatus::Open,
                    remaining: None,
                },
                vec![]
            )
            .unwrap_err()
        ),
        "invalid_argument"
    );
}

#[test]
fn typed_close_status_is_what_the_row_reports() {
    for (status, want) in [
        (FfiItemStatus::Completed, FfiItemStatus::Completed),
        (FfiItemStatus::Canceled, FfiItemStatus::Canceled),
    ] {
        let core = core();
        let a = create(&core, "a", FfiCreateTarget::Inbox);
        core.execute(
            FfiCommand::Close {
                ids: vec![a.clone()],
                status,
                remaining: None,
            },
            vec![],
        )
        .unwrap();
        assert_eq!(row(&core, &a).status, want);
    }
}

// MARK: CreateTarget（payload 枚举）

#[test]
fn typed_create_target_puts_the_row_in_every_list() {
    let core = core();
    let a = area(&core, "生活");
    let p = project(&core, "搬家", Some(a.clone()));
    let h = heading(&core, &p, "打包");
    for (target, bucket, date, evening) in [
        (FfiCreateTarget::Inbox, FfiStartBucket::Inbox, None, false),
        (
            FfiCreateTarget::Today,
            FfiStartBucket::Dated,
            Some(TODAY),
            false,
        ),
        (
            FfiCreateTarget::Evening,
            FfiStartBucket::Dated,
            Some(TODAY),
            true,
        ),
        (
            FfiCreateTarget::Upcoming,
            FfiStartBucket::Dated,
            Some("2026-12-19"),
            false,
        ),
        (
            FfiCreateTarget::Anytime,
            FfiStartBucket::Anytime,
            None,
            false,
        ),
        (
            FfiCreateTarget::Someday,
            FfiStartBucket::Someday,
            None,
            false,
        ),
        (
            FfiCreateTarget::On {
                date: "2026-12-25".into(),
            },
            FfiStartBucket::Dated,
            Some("2026-12-25"),
            false,
        ),
    ] {
        let id = create(&core, "x", target.clone());
        let r = row(&core, &id);
        assert_eq!(
            (r.start_bucket, r.start_date.as_deref(), r.evening),
            (bucket, date, evening),
            "{target:?}"
        );
    }
    for (target, area_id, project_id, heading_id) in [
        (
            FfiCreateTarget::Area { id: a.clone() },
            Some(a.clone()),
            None,
            None,
        ),
        (
            FfiCreateTarget::Project { id: p.clone() },
            None,
            Some(p.clone()),
            None,
        ),
        (
            FfiCreateTarget::Heading { id: h.clone() },
            None,
            Some(p.clone()),
            Some(h.clone()),
        ),
    ] {
        let id = create(&core, "x", target.clone());
        let r = row(&core, &id);
        assert_eq!(
            (
                r.area_id.as_deref(),
                r.project_id.as_deref(),
                r.heading_id.as_deref()
            ),
            (
                area_id.as_deref(),
                project_id.as_deref(),
                heading_id.as_deref()
            ),
            "{target:?}"
        );
    }
}

#[test]
fn typed_create_target_also_drives_notes_and_paste() {
    let core = core();
    let note = core
        .execute(
            FfiCommand::CreateNote {
                title: "n".into(),
                notes: String::new(),
                target: FfiCreateTarget::On {
                    date: "2026-12-25".into(),
                },
                after: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    assert_eq!(row(&core, &note).start_date.as_deref(), Some("2026-12-25"));
    core.execute(
        FfiCommand::CreateTodos {
            text: "one\ntwo".into(),
            target: FfiCreateTarget::Evening,
            after: None,
        },
        vec![],
    )
    .unwrap();
    let evening: Vec<String> = ids(&core, sys(FfiView::Today))
        .into_iter()
        .filter(|id| row(&core, id).evening)
        .map(|id| row(&core, &id).title)
        .collect();
    assert_eq!(evening, ["one", "two"]);
}

// MARK: ListTarget（Move / Restore）

#[test]
fn typed_list_target_moves_to_every_list() {
    let core = core();
    let a = area(&core, "生活");
    let p = project(&core, "搬家", Some(a.clone()));
    let h = heading(&core, &p, "打包");
    for (to, area_id, project_id, heading_id, in_inbox) in [
        (FfiListTarget::Inbox, None, None, None, true),
        (FfiListTarget::NoList, None, None, None, false),
        (
            FfiListTarget::Area { id: a.clone() },
            Some(a.clone()),
            None,
            None,
            false,
        ),
        (
            FfiListTarget::Project { id: p.clone() },
            None,
            Some(p.clone()),
            None,
            false,
        ),
        (
            FfiListTarget::Heading { id: h.clone() },
            None,
            Some(p.clone()),
            Some(h.clone()),
            false,
        ),
    ] {
        let id = create(&core, "x", FfiCreateTarget::Today);
        core.execute(
            FfiCommand::Move {
                ids: vec![id.clone()],
                to: to.clone(),
            },
            vec![],
        )
        .unwrap();
        let r = row(&core, &id);
        assert_eq!(
            (
                r.area_id.as_deref(),
                r.project_id.as_deref(),
                r.heading_id.as_deref(),
                r.start_bucket == FfiStartBucket::Inbox
            ),
            (
                area_id.as_deref(),
                project_id.as_deref(),
                heading_id.as_deref(),
                in_inbox
            ),
            "{to:?}"
        );
    }
}

#[test]
fn typed_list_target_restores_from_the_trash() {
    let core = core();
    let a = area(&core, "生活");
    let p = project(&core, "搬家", Some(a.clone()));
    for (to, project_id) in [
        // `None` 回原归属（这里原来是项目 p）。
        (None, Some(p.clone())),
        (Some(FfiListTarget::Inbox), None),
        (Some(FfiListTarget::NoList), None),
        (
            Some(FfiListTarget::Project { id: p.clone() }),
            Some(p.clone()),
        ),
    ] {
        let id = create(&core, "x", FfiCreateTarget::Project { id: p.clone() });
        core.execute(
            FfiCommand::Delete {
                ids: vec![id.clone()],
            },
            vec![],
        )
        .unwrap();
        core.execute(
            FfiCommand::Restore {
                ids: vec![id.clone()],
                to: to.clone(),
            },
            vec![],
        )
        .unwrap();
        let r = row(&core, &id);
        assert!(!r.trashed);
        assert_eq!(r.project_id.as_deref(), project_id.as_deref(), "{to:?}");
    }
    // 原归属没了还是 restore_target_missing（`None` 的语义没变）。
    let orphan = create(&core, "orphan", FfiCreateTarget::Project { id: p.clone() });
    core.execute(
        FfiCommand::Delete {
            ids: vec![orphan.clone()],
        },
        vec![],
    )
    .unwrap();
    core.execute(FfiCommand::Delete { ids: vec![p] }, vec![])
        .unwrap();
    assert_eq!(
        code(
            core.execute(
                FfiCommand::Restore {
                    ids: vec![orphan],
                    to: None,
                },
                vec![]
            )
            .unwrap_err()
        ),
        "restore_target_missing"
    );
}

// MARK: OrderList（payload 枚举，组变体携类型化的容器键）

/// 读顺序：视图键走 `view`，别的页面键走 `list_page`（和类型化前 `day:` 前缀那条分支一样）。
fn ordered_ids(core: &ErrandCore, key: FfiPageKey) -> Vec<String> {
    match key {
        FfiPageKey::View { key } => ids(core, key),
        page => group_ids(core, page, None),
    }
}

#[test]
fn typed_order_list_reorders_in_every_list() {
    let core = core();
    let a = area(&core, "生活");
    let p = project(&core, "搬家", Some(a.clone()));
    let h = heading(&core, &p, "打包");
    // 每个列表：两个项的目标、排序列表、读顺序用的键。
    let list_page = |list: FfiListKey| FfiPageKey::View {
        key: FfiViewKey::List { key: list },
    };
    let cases: Vec<(FfiCreateTarget, FfiOrderList, FfiPageKey)> = vec![
        (
            FfiCreateTarget::Today,
            FfiOrderList::Today,
            view_page(FfiView::Today),
        ),
        (
            FfiCreateTarget::Evening,
            FfiOrderList::Evening,
            view_page(FfiView::Today),
        ),
        (
            FfiCreateTarget::Inbox,
            FfiOrderList::Inbox,
            view_page(FfiView::Inbox),
        ),
        (
            FfiCreateTarget::Anytime,
            FfiOrderList::Anytime,
            view_page(FfiView::Anytime),
        ),
        (
            FfiCreateTarget::Someday,
            FfiOrderList::Someday,
            view_page(FfiView::Someday),
        ),
        (
            FfiCreateTarget::Area { id: a.clone() },
            FfiOrderList::Area { id: a.clone() },
            list_page(FfiListKey::Area { id: a.clone() }),
        ),
        (
            FfiCreateTarget::Project { id: p.clone() },
            FfiOrderList::Project { id: p.clone() },
            list_page(FfiListKey::Project { id: p.clone() }),
        ),
        (
            FfiCreateTarget::Heading { id: h.clone() },
            FfiOrderList::Heading { id: h.clone() },
            list_page(FfiListKey::Project { id: p.clone() }),
        ),
        (
            FfiCreateTarget::On {
                date: "2026-12-25".into(),
            },
            FfiOrderList::On {
                date: "2026-12-25".into(),
            },
            FfiPageKey::On {
                date: "2026-12-25".into(),
            },
        ),
    ];
    for (target, list, key) in cases {
        let first = create(&core, "first", target.clone());
        let second = create(&core, "second", target.clone());
        core.execute(
            FfiCommand::Reorder {
                ids: vec![second.clone()],
                list: list.clone(),
                after: None,
                before: Some(first.clone()),
            },
            vec![],
        )
        .unwrap();
        let got = ordered_ids(&core, key);
        let got: Vec<String> = got
            .into_iter()
            .filter(|id| id == &first || id == &second)
            .collect();
        assert_eq!(got, vec![second.clone(), first.clone()], "{list:?}");
    }
}

#[test]
fn typed_order_list_group_variants_move_and_sort() {
    let core = core();
    let a = area(&core, "生活");
    let p = project(&core, "搬家", Some(a.clone()));
    // 没有容器的那一组（`anytime:none`）。
    let first = create(&core, "first", FfiCreateTarget::Anytime);
    let second = create(&core, "second", FfiCreateTarget::Anytime);
    core.execute(
        FfiCommand::Reorder {
            ids: vec![second.clone()],
            list: FfiOrderList::AnytimeGroup { group: None },
            after: None,
            before: Some(first.clone()),
        },
        vec![],
    )
    .unwrap();
    assert_eq!(
        group_ids(&core, view_page(FfiView::Anytime), None),
        vec![second.clone(), first.clone()]
    );
    // 从别处拖进一个领域组：先移进去再排序，同一个命令。
    let group_cases: [GroupCase; 2] = [
        (
            FfiOrderList::AnytimeGroup {
                group: Some(FfiListKey::Area { id: a.clone() }),
            },
            FfiView::Anytime,
            a.clone(),
            Some(a.clone()),
            None,
        ),
        (
            FfiOrderList::SomedayGroup {
                group: Some(FfiListKey::Project { id: p.clone() }),
            },
            FfiView::Someday,
            p.clone(),
            None,
            Some(p.clone()),
        ),
    ];
    for (list, key, container, want_area, want_project) in group_cases {
        let inside = create(
            &core,
            "inside",
            if want_project.is_some() {
                FfiCreateTarget::Project { id: p.clone() }
            } else {
                FfiCreateTarget::Area { id: a.clone() }
            },
        );
        core.execute(
            FfiCommand::SetWhen {
                ids: vec![inside.clone()],
                when: if key == FfiView::Anytime {
                    FfiWhenInput::Anytime
                } else {
                    FfiWhenInput::Someday
                },
            },
            vec![],
        )
        .unwrap();
        let outsider = create(&core, "outsider", FfiCreateTarget::Inbox);
        core.execute(
            FfiCommand::Reorder {
                ids: vec![outsider.clone()],
                list: list.clone(),
                after: None,
                before: Some(inside.clone()),
            },
            vec![],
        )
        .unwrap();
        let r = row(&core, &outsider);
        assert_eq!(
            (r.area_id.as_deref(), r.project_id.as_deref()),
            (want_area.as_deref(), want_project.as_deref()),
            "{list:?}"
        );
        assert_eq!(
            group_ids(&core, view_page(key), Some(&container)),
            vec![outsider.clone(), inside.clone()],
            "{list:?}"
        );
    }
}

/// N60：组变体携类型化的容器键。分组标题不是分组、空 ID 不是容器——两条合法输入校验保留，
/// 照旧 `invalid_argument`。`"nonsense"` 这种写法在类型里已经写不出来（三个变体见 ffi_typed_view_keys）。
#[test]
fn order_list_group_key_still_rejects_a_bad_container() {
    let core = core();
    let p = project(&core, "搬家", None);
    let h = heading(&core, &p, "打包");
    let a = create(&core, "a", FfiCreateTarget::Anytime);
    for group in [
        FfiListKey::Heading { id: h },
        FfiListKey::Area { id: String::new() },
        FfiListKey::Project { id: String::new() },
        FfiListKey::Heading { id: String::new() },
    ] {
        assert_eq!(
            code(
                core.execute(
                    FfiCommand::Reorder {
                        ids: vec![a.clone()],
                        list: FfiOrderList::AnytimeGroup {
                            group: Some(group.clone())
                        },
                        after: None,
                        before: None,
                    },
                    vec![]
                )
                .unwrap_err()
            ),
            "invalid_argument",
            "{group:?}"
        );
    }
}

// MARK: Remaining

#[test]
fn typed_remaining_closes_or_cancels_the_children() {
    for (remaining, want) in [
        (FfiRemaining::CompleteAll, FfiItemStatus::Completed),
        (FfiRemaining::CancelAll, FfiItemStatus::Canceled),
    ] {
        let core = core();
        let p = project(&core, "搬家", None);
        let h = heading(&core, &p, "打包");
        let child = create(&core, "child", FfiCreateTarget::Heading { id: h.clone() });
        core.execute(
            FfiCommand::ArchiveHeading {
                id: h,
                remaining: Some(remaining),
            },
            vec![],
        )
        .unwrap();
        assert_eq!(row(&core, &child).status, want);

        let p2 = project(&core, "旅行", None);
        let child2 = create(&core, "child2", FfiCreateTarget::Project { id: p2.clone() });
        core.execute(
            FfiCommand::Close {
                ids: vec![p2],
                status: FfiItemStatus::Completed,
                remaining: Some(remaining),
            },
            vec![],
        )
        .unwrap();
        assert_eq!(row(&core, &child2).status, want);
    }
    // 没给 remaining 而还有未关闭子项：照旧报错（Option 的语义没变）。
    let core = core();
    let p = project(&core, "搬家", None);
    create(&core, "child", FfiCreateTarget::Project { id: p.clone() });
    assert_eq!(
        code(
            core.execute(
                FfiCommand::Close {
                    ids: vec![p],
                    status: FfiItemStatus::Completed,
                    remaining: None,
                },
                vec![]
            )
            .unwrap_err()
        ),
        "invalid_argument"
    );
}

// MARK: RepeatMode（入参侧；输出侧 FfiRepeatRule.mode 在 N58 也类型化了）

#[test]
fn typed_repeat_mode_sets_the_rule_mode() {
    for (mode, want) in [
        (FfiRepeatMode::Schedule, FfiRepeatMode::Schedule),
        (
            FfiRepeatMode::AfterCompletion,
            FfiRepeatMode::AfterCompletion,
        ),
    ] {
        let core = core();
        let a = create(&core, "例会", FfiCreateTarget::Anytime);
        core.execute(
            FfiCommand::SetRepeat {
                id: a.clone(),
                spec: FfiRepeatSpec {
                    mode,
                    rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
                    anchor: None,
                    lead_days: None,
                    reminder_time: None,
                },
            },
            vec![],
        )
        .unwrap();
        assert_eq!(core.repeat_rule(a).unwrap().mode, want);
    }
}

// MARK: RescheduleTo（When / Step 都跟着类型化）

#[test]
fn typed_reschedule_to_carries_when_and_step() {
    let core = core();
    let t = create(&core, "例会", FfiCreateTarget::Anytime);
    core.execute(
        FfiCommand::SetRepeat {
            id: t.clone(),
            spec: FfiRepeatSpec {
                mode: FfiRepeatMode::Schedule,
                rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
                anchor: None,
                lead_days: None,
                reminder_time: None,
            },
        },
        vec![],
    )
    .unwrap();
    let ids = vec![format!("{t}@2026-12-21")];
    // 换到别的星期几要问「仅此一次 / 更新规则」；`to` 就是类型化入参落到的那一天。
    for (to, day) in [
        (
            FfiRescheduleTo::When {
                when: FfiWhenInput::On {
                    date: "2026-12-22".into(),
                },
            },
            "2026-12-22",
        ),
        (
            FfiRescheduleTo::Step {
                step: FfiDayStep::NextDay,
            },
            "2026-12-22",
        ),
        (
            FfiRescheduleTo::Step {
                step: FfiDayStep::PrevDay,
            },
            "2026-12-20",
        ),
        (
            FfiRescheduleTo::Text {
                text: "2026-12-23".into(),
            },
            "2026-12-23",
        ),
    ] {
        let q = core
            .reschedule_question(ids.clone(), to)
            .unwrap()
            .expect("changing the weekday needs a question");
        assert_eq!(q.to, day);
    }
    // 同一个星期几：规则不用改，照旧不问。
    assert_eq!(
        core.reschedule_question(
            ids.clone(),
            FfiRescheduleTo::Step {
                step: FfiDayStep::NextWeek
            }
        )
        .unwrap(),
        None
    );
    core.execute(
        FfiCommand::RescheduleRule {
            ids,
            to: FfiRescheduleTo::Step {
                step: FfiDayStep::NextDay,
            },
        },
        vec![],
    )
    .unwrap();
    assert_eq!(core.repeat_rule(t).unwrap().rrule, "FREQ=WEEKLY;BYDAY=TU");
}
