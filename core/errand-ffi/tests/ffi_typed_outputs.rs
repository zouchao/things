//! N58 Stage 3a：输出 record 的 C-style 字段类型化。每个枚举逐变体核对到核心的对应值，
//! 消费端由此得到穷尽 switch，不再各自写 string switch ＋ 静默兜底。
//!
//! 三个皱褶在这里钉住：
//! - `FfiItemKind` 是三值（含 N31 的注），不是注释里写的两值；
//! - `FfiSearchHitKind` 是六值（搜索投影 `search_docs.kind`），比 `FfiItemKind` 多领域、分组标题、标签；
//! - `FfiStatus` 是两值（`Status`：取消已折叠成完成），和 `FfiItemStatus`（三值）不是一回事，
//!   `FfiSearchHit.status` 与 `FfiTodoRow.status` 用的都是两值的那个。

use std::sync::Arc;

use errand_ffi::{
    command_catalog, ErrandCore, FfiCandidateMode, FfiCommand, FfiCreateTarget, FfiFindKind,
    FfiFindQuery, FfiFindSort, FfiFindStart, FfiGroup, FfiItemKind, FfiItemStatus, FfiLogMode,
    FfiMilestone, FfiRepeatKind, FfiRepeatMode, FfiRepeatSpec, FfiRepeatState, FfiScope,
    FfiSearchHitKind, FfiSearchScope, FfiSnapshotKind, FfiStartBucket, FfiStatus, FfiSystemEvent,
    FfiUrlOutcome, FfiView, FfiViewKey,
};

const TODAY: &str = "2026-12-18";

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory(TODAY.into(), "09:00".into()).unwrap()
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

fn run(core: &ErrandCore, command: FfiCommand) {
    core.execute(command, vec![]).unwrap();
}

fn empty_find() -> FfiFindQuery {
    FfiFindQuery {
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

#[test]
fn item_rows_carry_typed_kind_status_bucket_and_repeat_kind() {
    let core = core();
    let inbox = create(&core, "收件箱里的", FfiCreateTarget::Inbox);
    let anytime = create(&core, "随时的", FfiCreateTarget::Anytime);
    let someday = create(&core, "某天的", FfiCreateTarget::Someday);
    let dated = create(
        &core,
        "有日子的",
        FfiCreateTarget::On {
            date: "2026-12-25".into(),
        },
    );
    let project = core
        .execute(
            FfiCommand::CreateProject {
                title: "装修".into(),
                notes: String::new(),
                area: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let note = core
        .execute(
            FfiCommand::CreateNote {
                title: "一段说明".into(),
                notes: String::new(),
                target: FfiCreateTarget::Anytime,
                after: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();

    // 四个桶各自一个变体，日期只在 Dated 上有值。
    for (id, bucket, date) in [
        (&inbox, FfiStartBucket::Inbox, None),
        (&anytime, FfiStartBucket::Anytime, None),
        (&someday, FfiStartBucket::Someday, None),
        (&dated, FfiStartBucket::Dated, Some("2026-12-25")),
    ] {
        let row = core.item(id.clone()).unwrap();
        assert_eq!(row.start_bucket, bucket);
        assert_eq!(row.start_date.as_deref(), date);
        assert_eq!(row.kind, FfiItemKind::Todo);
        assert_eq!(row.status, FfiItemStatus::Open);
        assert_eq!(row.repeat_kind, None);
    }
    assert_eq!(
        core.item(project.clone()).unwrap().kind,
        FfiItemKind::Project
    );
    assert_eq!(core.item(note.clone()).unwrap().kind, FfiItemKind::Note);

    // 三个状态各自一个变体。
    run(
        &core,
        FfiCommand::Complete {
            ids: vec![anytime.clone()],
        },
    );
    assert_eq!(core.item(anytime).unwrap().status, FfiItemStatus::Completed);
    run(
        &core,
        FfiCommand::Cancel {
            ids: vec![someday.clone()],
        },
    );
    assert_eq!(core.item(someday).unwrap().status, FfiItemStatus::Canceled);

    // 重复的三种身份：模板、副本、计划视图里的预测行。
    let template = create(&core, "每周例会", FfiCreateTarget::Anytime);
    run(
        &core,
        FfiCommand::SetRepeat {
            id: template.clone(),
            spec: FfiRepeatSpec {
                mode: FfiRepeatMode::Schedule,
                rrule: "FREQ=WEEKLY".into(),
                anchor: Some(TODAY.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    assert_eq!(
        core.item(template.clone()).unwrap().repeat_kind,
        Some(FfiRepeatKind::Template)
    );
    let rule_id = core.item(template.clone()).unwrap().repeat_rule_id.unwrap();
    core.set_today("2026-12-25".into()).unwrap();
    core.notify_system_event(FfiSystemEvent::Tick).unwrap();
    let copies = core.repeat_copies(rule_id).unwrap();
    assert!(!copies.is_empty(), "a copy");
    assert!(copies
        .iter()
        .all(|r| r.repeat_kind == Some(FfiRepeatKind::Copy)));
    let upcoming = core
        .view(FfiViewKey::System {
            view: FfiView::Upcoming,
        })
        .unwrap();
    assert!(upcoming
        .iter()
        .flat_map(|s| &s.rows)
        .any(|r| r.repeat_kind == Some(FfiRepeatKind::Forecast)));
}

#[test]
fn item_info_carries_typed_kind_and_status() {
    let core = core();
    let t = create(&core, "一件事", FfiCreateTarget::Inbox);
    let info = core.item_info(t.clone()).unwrap();
    assert_eq!(info.kind, FfiItemKind::Todo);
    assert_eq!(info.status, FfiItemStatus::Open);
    run(
        &core,
        FfiCommand::ConvertToNote {
            ids: vec![t.clone()],
        },
    );
    assert_eq!(core.item_info(t.clone()).unwrap().kind, FfiItemKind::Note);
    run(
        &core,
        FfiCommand::ConvertToTodo {
            ids: vec![t.clone()],
        },
    );
    run(
        &core,
        FfiCommand::ConvertTodo {
            ids: vec![t.clone()],
        },
    );
    let info = core.item_info(t.clone()).unwrap();
    assert_eq!(info.kind, FfiItemKind::Project);
    run(
        &core,
        FfiCommand::Cancel {
            ids: vec![t.clone()],
        },
    );
    assert_eq!(core.item_info(t).unwrap().status, FfiItemStatus::Canceled);
}

#[test]
fn search_hits_carry_six_kinds_and_the_two_valued_status() {
    let core = core();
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
                title: "装修".into(),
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
                title: "第一步".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let todo = create(
        &core,
        "买猫粮",
        FfiCreateTarget::Project {
            id: project.clone(),
        },
    );
    let note = core
        .execute(
            FfiCommand::CreateNote {
                title: "备注一条".into(),
                notes: String::new(),
                target: FfiCreateTarget::Project {
                    id: project.clone(),
                },
                after: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let tag = core
        .execute(
            FfiCommand::CreateTag {
                title: "家里".into(),
                parent: None,
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();

    let hit = |query: &str, id: &str| {
        core.search(query.into(), FfiSearchScope::Full)
            .unwrap()
            .into_iter()
            .find(|h| h.id == *id)
            .unwrap_or_else(|| panic!("no hit for {query}"))
    };
    assert_eq!(hit("生活", &area).kind, FfiSearchHitKind::Area);
    assert_eq!(hit("装修", &project).kind, FfiSearchHitKind::Project);
    assert_eq!(hit("第一步", &heading).kind, FfiSearchHitKind::Heading);
    assert_eq!(hit("买猫粮", &todo).kind, FfiSearchHitKind::Todo);
    assert_eq!(hit("备注", &note).kind, FfiSearchHitKind::Note);
    assert_eq!(hit("家里", &tag).kind, FfiSearchHitKind::Tag);

    // 两值状态：完成和取消都报 Completed（`Status`，不是三值的 `ItemStatus`）。
    assert_eq!(hit("买猫粮", &todo).status, FfiStatus::Open);
    run(
        &core,
        FfiCommand::Complete {
            ids: vec![todo.clone()],
        },
    );
    assert_eq!(hit("买猫粮", &todo).status, FfiStatus::Completed);
    let other = create(&core, "买狗粮", FfiCreateTarget::Anytime);
    run(
        &core,
        FfiCommand::Cancel {
            ids: vec![other.clone()],
        },
    );
    assert_eq!(hit("买狗粮", &other).status, FfiStatus::Completed);
    assert_eq!(core.item(other).unwrap().status, FfiItemStatus::Canceled);
}

#[test]
fn legacy_query_rows_use_the_two_valued_status() {
    let core = core();
    let a = create(&core, "完成的", FfiCreateTarget::Inbox);
    let b = create(&core, "取消的", FfiCreateTarget::Inbox);
    run(
        &core,
        FfiCommand::Complete {
            ids: vec![a.clone()],
        },
    );
    run(
        &core,
        FfiCommand::Cancel {
            ids: vec![b.clone()],
        },
    );
    let rows = core.query(FfiView::Inbox).unwrap();
    for row in rows {
        assert_eq!(row.status, FfiStatus::Completed, "{}", row.title);
    }
}

#[test]
fn repeat_rules_carry_typed_state_and_mode() {
    let core = core();
    let schedule = create(&core, "固定日程", FfiCreateTarget::Anytime);
    run(
        &core,
        FfiCommand::SetRepeat {
            id: schedule.clone(),
            spec: FfiRepeatSpec {
                mode: FfiRepeatMode::Schedule,
                rrule: "FREQ=DAILY".into(),
                anchor: Some(TODAY.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    let rule_id = core.item(schedule.clone()).unwrap().repeat_rule_id.unwrap();
    let rule = core.repeat_rule(schedule.clone()).unwrap();
    assert_eq!(rule.mode, FfiRepeatMode::Schedule);
    assert_eq!(rule.state, FfiRepeatState::Active);
    run(
        &core,
        FfiCommand::PauseRepeat {
            ids: vec![schedule.clone()],
        },
    );
    assert_eq!(
        core.repeat_rule(schedule.clone()).unwrap().state,
        FfiRepeatState::Paused
    );
    run(
        &core,
        FfiCommand::ResumeRepeat {
            ids: vec![schedule.clone()],
            next: None,
        },
    );
    assert_eq!(
        core.repeat_rule(schedule.clone()).unwrap().state,
        FfiRepeatState::Active
    );

    // 完成后模式：首份立即出现，规则在等这一份完成。
    let after = create(&core, "完成后", FfiCreateTarget::Anytime);
    run(
        &core,
        FfiCommand::SetRepeat {
            id: after.clone(),
            spec: FfiRepeatSpec {
                mode: FfiRepeatMode::AfterCompletion,
                rrule: "FREQ=DAILY".into(),
                anchor: Some(TODAY.into()),
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    let rule = core.repeat_rule(after.clone()).unwrap();
    assert_eq!(rule.mode, FfiRepeatMode::AfterCompletion);
    assert_eq!(rule.state, FfiRepeatState::Waiting);

    // 停止重复：模板变普通项，已有副本还在，规则从副本上读到 Stopped。
    core.set_today("2026-12-20".into()).unwrap();
    core.notify_system_event(FfiSystemEvent::Tick).unwrap();
    let copy = core.repeat_copies(rule_id).unwrap().pop().expect("a copy");
    run(
        &core,
        FfiCommand::StopRepeat {
            ids: vec![schedule.clone()],
        },
    );
    assert_eq!(
        core.repeat_rule(copy.id).unwrap().state,
        FfiRepeatState::Stopped
    );
}

#[test]
fn snapshots_carry_the_typed_kind() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir
        .path()
        .join("errand.sqlite")
        .to_string_lossy()
        .into_owned();
    let core = ErrandCore::open(path, Some(TODAY.into())).unwrap();
    let report = core.notify_system_event(FfiSystemEvent::Launch).unwrap();
    let snap = report.snapshot.expect("daily snapshot on launch");
    assert_eq!(snap.kind, FfiSnapshotKind::Daily);
    core.restore(snap.path.clone()).unwrap();
    let kinds: Vec<FfiSnapshotKind> = core
        .snapshots()
        .unwrap()
        .into_iter()
        .map(|s| s.kind)
        .collect();
    assert!(kinds.contains(&FfiSnapshotKind::PreRestore));
}

#[test]
fn command_catalog_carries_typed_group_scope_and_milestone() {
    let catalog = command_catalog();
    assert_eq!(catalog.current_milestone, FfiMilestone::M2);
    let groups = [
        FfiGroup::Create,
        FfiGroup::Edit,
        FfiGroup::Select,
        FfiGroup::Move,
        FfiGroup::Dates,
        FfiGroup::Tags,
        FfiGroup::Navigate,
        FfiGroup::Window,
    ];
    // 目录里现在用到的值（`Popover` 作用域、`M3` / `V1_1` 阶段还没有命令，
    // 但枚举里有：逐变体的往返在 revert-check 里核对）。
    let scopes = [FfiScope::TextEditing, FfiScope::List, FfiScope::Window];
    let milestones = [FfiMilestone::M1, FfiMilestone::M2];
    for g in groups {
        assert!(catalog.commands.iter().any(|c| c.group == g), "{g:?}");
    }
    for s in scopes {
        assert!(catalog.commands.iter().any(|c| c.scope == s), "{s:?}");
    }
    for m in milestones {
        assert!(catalog.commands.iter().any(|c| c.milestone == m), "{m:?}");
    }
    assert!(!catalog
        .commands
        .iter()
        .any(|c| c.scope == FfiScope::Popover));
}

#[test]
fn find_query_filters_are_typed_enums() {
    let core = core();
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
                title: "装修".into(),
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
                title: "第一步".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let todo = create(
        &core,
        "刷墙",
        FfiCreateTarget::Project {
            id: project.clone(),
        },
    );
    let someday = create(&core, "某天的", FfiCreateTarget::Someday);
    let dated = create(
        &core,
        "有日子的",
        FfiCreateTarget::On {
            date: "2026-12-25".into(),
        },
    );

    for (kind, want) in [
        (
            FfiFindKind::Todo,
            vec![todo.clone(), someday.clone(), dated.clone()],
        ),
        (FfiFindKind::Project, vec![project.clone()]),
        (FfiFindKind::Area, vec![area.clone()]),
        (FfiFindKind::Heading, vec![heading.clone()]),
    ] {
        let mut got = core
            .find_items(FfiFindQuery {
                kind: Some(kind),
                ..empty_find()
            })
            .unwrap();
        got.sort();
        let mut want = want;
        want.sort();
        assert_eq!(got, want, "{kind:?}");
    }
    for (start, want) in [
        (FfiFindStart::Anytime, vec![todo.clone()]),
        (FfiFindStart::Someday, vec![someday.clone()]),
        (FfiFindStart::OnDate, vec![dated.clone()]),
    ] {
        assert_eq!(
            core.find_items(FfiFindQuery {
                kind: Some(FfiFindKind::Todo),
                start: Some(start),
                ..empty_find()
            })
            .unwrap(),
            want,
            "{start:?}"
        );
    }
    run(
        &core,
        FfiCommand::Complete {
            ids: vec![todo.clone()],
        },
    );
    for (status, want) in [
        (FfiItemStatus::Open, vec![someday.clone(), dated.clone()]),
        (FfiItemStatus::Completed, vec![todo.clone()]),
        (FfiItemStatus::Canceled, vec![]),
    ] {
        let mut got = core
            .find_items(FfiFindQuery {
                kind: Some(FfiFindKind::Todo),
                status: Some(status),
                ..empty_find()
            })
            .unwrap();
        got.sort();
        let mut want = want;
        want.sort();
        assert_eq!(got, want, "{status:?}");
    }
    // 八种排序都接受，结果集不变（这里只钉住映射不丢值）。
    for sort in [
        FfiFindSort::Title,
        FfiFindSort::Start,
        FfiFindSort::Reminder,
        FfiFindSort::Deadline,
        FfiFindSort::Completion,
        FfiFindSort::Creation,
        FfiFindSort::Modification,
        FfiFindSort::Random,
    ] {
        let mut got = core
            .find_items(FfiFindQuery {
                kind: Some(FfiFindKind::Todo),
                sort: Some(sort),
                ..empty_find()
            })
            .unwrap();
        got.sort();
        let mut want = vec![todo.clone(), someday.clone(), dated.clone()];
        want.sort();
        assert_eq!(got, want, "{sort:?}");
    }
}

#[test]
fn log_mode_round_trips_as_an_enum() {
    let core = core();
    for mode in [
        FfiLogMode::Immediate,
        FfiLogMode::NextDay,
        FfiLogMode::Manual,
    ] {
        core.set_log_mode(mode).unwrap();
        assert_eq!(core.log_mode().unwrap(), mode);
    }
}

/// N58 Stage 3b：`errand://` 的六个结果各自一个变体，ID / 视图键跟着变体走。
#[test]
fn url_outcomes_carry_their_payload() {
    let core = core();
    core.set_external_add_allowed(true).unwrap();
    let created = core.open_url("errand://add?title=x".into()).unwrap();
    let FfiUrlOutcome::Created { id } = created else {
        panic!("created");
    };
    assert_eq!(
        core.open_url(format!("errand://show?id={id}")).unwrap(),
        FfiUrlOutcome::ShowItem { id: id.clone() }
    );
    assert_eq!(
        core.open_url("errand://show?view=upcoming".into()).unwrap(),
        FfiUrlOutcome::ShowView {
            view: "upcoming".into()
        }
    );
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
    assert_eq!(
        core.open_url(format!(
            "errand://rename-area?area={area}&title=%E7%94%9F%E6%B4%BB2"
        ))
        .unwrap(),
        FfiUrlOutcome::Changed { id: area }
    );
    assert_eq!(
        core.open_url("errand://windows".into()).unwrap(),
        FfiUrlOutcome::Windows
    );
    // `copy` 只答命令行：经 socket 走一遍（同一条 typed 路径）。
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("d.sock").to_string_lossy().into_owned();
    let server = core
        .clone()
        .start_ipc(socket.clone(), "截止日期：".into())
        .unwrap();
    assert_eq!(
        errand_ffi::send_ipc(socket.clone(), format!("errand://copy?as=text&id={id}")).unwrap(),
        FfiUrlOutcome::Text
    );
    assert_eq!(
        errand_ffi::send_ipc(socket.clone(), "errand://show?view=today".into()).unwrap(),
        FfiUrlOutcome::ShowView {
            view: "today".into()
        }
    );
    server.stop();
}

/// N58 Stage 3b：分组种类收成 payload 枚举，日子 / 分组标题 / 容器跟着变体走。
/// 核心的 15 个 `SectionKind` 逐个映射一遍。
#[test]
fn section_kinds_carry_their_payload() {
    use errand_core::{ContainerKind, SectionKind};
    use errand_ffi::{FfiContainerKind, FfiSectionKind};
    let day = "2026-12-25".to_string();
    for (core, want) in [
        (SectionKind::Plain, FfiSectionKind::Plain),
        (SectionKind::Evening, FfiSectionKind::Evening),
        (
            SectionKind::Day(day.clone()),
            FfiSectionKind::Day { date: day.clone() },
        ),
        (
            SectionKind::Month(day.clone()),
            FfiSectionKind::Month { date: day.clone() },
        ),
        (
            SectionKind::ClosedOn(day.clone()),
            FfiSectionKind::ClosedOn { date: day.clone() },
        ),
        (
            SectionKind::Heading {
                id: "h".into(),
                title: "第一步".into(),
            },
            FfiSectionKind::Heading {
                id: "h".into(),
                title: "第一步".into(),
            },
        ),
        (SectionKind::Paused, FfiSectionKind::Paused),
        (
            SectionKind::Later { area: None },
            FfiSectionKind::Later { area: None },
        ),
        (
            SectionKind::Later {
                area: Some("a".into()),
            },
            FfiSectionKind::Later {
                area: Some("a".into()),
            },
        ),
        (SectionKind::Logged, FfiSectionKind::Logged),
        (SectionKind::ActiveProjects, FfiSectionKind::ActiveProjects),
        (SectionKind::Upcoming, FfiSectionKind::Upcoming),
        (SectionKind::Someday, FfiSectionKind::Someday),
        (SectionKind::Overdue, FfiSectionKind::Overdue),
        (
            SectionKind::Year(day.clone()),
            FfiSectionKind::Year { date: day.clone() },
        ),
        (
            SectionKind::Container {
                kind: ContainerKind::Area,
                id: "a".into(),
                title: "生活".into(),
                evening: false,
            },
            FfiSectionKind::Container {
                kind: FfiContainerKind::Area,
                id: "a".into(),
                title: "生活".into(),
                is_evening: false,
            },
        ),
        (
            SectionKind::Container {
                kind: ContainerKind::Project,
                id: "p".into(),
                title: "装修".into(),
                evening: true,
            },
            FfiSectionKind::Container {
                kind: FfiContainerKind::Project,
                id: "p".into(),
                title: "装修".into(),
                is_evening: true,
            },
        ),
    ] {
        assert_eq!(FfiSectionKind::from(core.clone()), want, "{core:?}");
    }
}

/// 真实的分组查询：每个分组带着自己的 payload，行还在。
#[test]
fn view_sections_carry_kind_and_rows() {
    let core = core();
    let a = core
        .execute(
            FfiCommand::CreateArea {
                title: "生活".into(),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    let p = core
        .execute(
            FfiCommand::CreateProject {
                title: "装修".into(),
                notes: String::new(),
                area: Some(a.clone()),
            },
            vec![],
        )
        .unwrap()
        .created_id
        .unwrap();
    create(&core, "刷墙", FfiCreateTarget::Project { id: p.clone() });
    create(&core, "买猫粮", FfiCreateTarget::Area { id: a.clone() });
    create(&core, "今天的", FfiCreateTarget::Today);
    create(&core, "今晚的", FfiCreateTarget::Evening);
    create(
        &core,
        "有日子的",
        FfiCreateTarget::On {
            date: "2026-12-25".into(),
        },
    );

    let today = core
        .view(FfiViewKey::System {
            view: FfiView::Today,
        })
        .unwrap();
    assert_eq!(today[0].kind, errand_ffi::FfiSectionKind::Plain);
    assert_eq!(today[1].kind, errand_ffi::FfiSectionKind::Evening);
    assert!(!today[0].rows.is_empty());
    let upcoming = core
        .view(FfiViewKey::System {
            view: FfiView::Upcoming,
        })
        .unwrap();
    assert_eq!(
        upcoming[0].kind,
        errand_ffi::FfiSectionKind::Day {
            date: "2026-12-25".into()
        }
    );
    let anytime = core
        .view(FfiViewKey::System {
            view: FfiView::Anytime,
        })
        .unwrap();
    assert!(anytime.iter().any(|s| matches!(
        s.kind,
        errand_ffi::FfiSectionKind::Container {
            kind: errand_ffi::FfiContainerKind::Area,
            ..
        }
    )));
}

/// N58 Stage 3b：日期预览的 When 收成 payload（`On` 必带日子），候选的建议行写法 likewise。
#[test]
fn parsed_when_and_candidate_label_carry_their_payload() {
    use errand_core::nlp_date::{CandidateLabel, OffsetUnit, ParsedWhen};
    use errand_ffi::{FfiCandidateLabel, FfiOffsetUnit, FfiParsedWhen};
    for (core, want) in [
        (
            ParsedWhen::On("2026-12-25".into()),
            FfiParsedWhen::On {
                date: "2026-12-25".into(),
            },
        ),
        (ParsedWhen::Evening, FfiParsedWhen::Evening),
        (ParsedWhen::Someday, FfiParsedWhen::Someday),
        (ParsedWhen::Anytime, FfiParsedWhen::Anytime),
    ] {
        assert_eq!(FfiParsedWhen::from(core.clone()), want, "{core:?}");
    }
    for (core, want) in [
        (OffsetUnit::Day, FfiOffsetUnit::Day),
        (OffsetUnit::Week, FfiOffsetUnit::Week),
        (OffsetUnit::Month, FfiOffsetUnit::Month),
        (OffsetUnit::Year, FfiOffsetUnit::Year),
    ] {
        assert_eq!(FfiOffsetUnit::from(core), want);
    }
    for (core, want) in [
        (CandidateLabel::Today, FfiCandidateLabel::Today),
        (CandidateLabel::Tomorrow, FfiCandidateLabel::Tomorrow),
        (CandidateLabel::Evening, FfiCandidateLabel::Evening),
        (CandidateLabel::Someday, FfiCandidateLabel::Someday),
        (CandidateLabel::Anytime, FfiCandidateLabel::Anytime),
        (CandidateLabel::Date, FfiCandidateLabel::Date),
        (
            CandidateLabel::Offset {
                count: 10,
                unit: OffsetUnit::Week,
            },
            FfiCandidateLabel::Offset {
                count: 10,
                unit: FfiOffsetUnit::Week,
            },
        ),
    ] {
        assert_eq!(FfiCandidateLabel::from(core), want);
    }
}

/// 真实解析：预览的 When 带着日子，「on 没有 date」这个非法态没了。
#[test]
fn date_parse_carries_the_when_payload() {
    use errand_ffi::FfiParsedWhen;
    let core = core();
    let p = core
        .parse_date("买牛奶 明天 下午3点".into(), vec![])
        .unwrap();
    assert_eq!(
        p.when,
        Some(FfiParsedWhen::On {
            date: "2026-12-19".into()
        })
    );
    assert_eq!(p.reminder_time.as_deref(), Some("15:00"));
    assert_eq!(
        core.parse_date("tonight".into(), vec![]).unwrap().when,
        Some(FfiParsedWhen::Evening)
    );
    assert_eq!(
        core.parse_date("someday".into(), vec![]).unwrap().when,
        Some(FfiParsedWhen::Someday)
    );
    // `Anytime` 只在整段解析（Jump Start）里出现，预览走的是片段识别：
    // 它的映射在上面逐变体核对，候选里也真的出现（date_candidates_carry_when_and_label_payload）。
    // 写法像日期但不存在：没有 When，片段留在 rejected 里。
    assert_eq!(
        core.parse_date("2月30日交报告".into(), vec![])
            .unwrap()
            .when,
        None
    );
}

/// 候选：When 和「10 周后」的数量单位都跟着变体走。
#[test]
fn date_candidates_carry_when_and_label_payload() {
    use errand_ffi::{FfiCandidateLabel, FfiOffsetUnit, FfiParsedWhen};
    let core = core();
    let list = core
        .parse_date_candidates("10w".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(
        list[0].when,
        FfiParsedWhen::On {
            date: "2027-02-26".into()
        }
    );
    assert_eq!(
        list[0].label,
        FfiCandidateLabel::Offset {
            count: 10,
            unit: FfiOffsetUnit::Week
        }
    );
    let today = core
        .parse_date_candidates("today".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(today[0].label, FfiCandidateLabel::Today);
    let tomorrow = core
        .parse_date_candidates("tomorrow".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(tomorrow[0].label, FfiCandidateLabel::Tomorrow);
    let evening = core
        .parse_date_candidates("tonight".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(evening[0].label, FfiCandidateLabel::Evening);
    assert_eq!(evening[0].when, FfiParsedWhen::Evening);
    let someday = core
        .parse_date_candidates("someday".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(someday[0].label, FfiCandidateLabel::Someday);
    assert_eq!(someday[0].when, FfiParsedWhen::Someday);
    let anytime = core
        .parse_date_candidates("anytime".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(anytime[0].label, FfiCandidateLabel::Anytime);
    assert_eq!(anytime[0].when, FfiParsedWhen::Anytime);
    let dated = core
        .parse_date_candidates("2027-03-10".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(dated[0].label, FfiCandidateLabel::Date);
    // 截止日模式：时间被丢掉，旗标照旧。
    let deadline = core
        .parse_date_candidates("tues 8am".into(), FfiCandidateMode::Deadline, false)
        .unwrap();
    assert_eq!(deadline[0].time, None);
    assert!(deadline[0].time_ignored);
}
