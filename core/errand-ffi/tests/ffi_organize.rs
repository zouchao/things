//! C3 导出的组织与搜索接口：从绑定层的视角跑清单、标签、分组标题、关闭项目、清空垃圾箱、
//! 列表页筛选和搜索高亮。业务规则由 errand-core 的 organize / search_organize 测试负责。

use std::sync::Arc;

use errand_ffi::{
    checklist_lines_from_paste, command_id, highlight_ranges, ErrandCore, FfiCommand,
    FfiContainerKind, FfiCreateTarget, FfiError, FfiFindKind, FfiFindSort, FfiItemKind,
    FfiItemStatus, FfiListKey, FfiOrderList, FfiPageKey, FfiPasteTarget, FfiRemaining,
    FfiSearchHitKind, FfiSearchScope, FfiSectionKind, FfiTextRange, FfiViewKey, FfiWhenInput,
};

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap()
}

fn run(core: &ErrandCore, command: FfiCommand) -> Option<String> {
    core.execute(command, vec![]).unwrap().created_id
}

fn code(result: Result<errand_ffi::FfiOutcome, FfiError>) -> String {
    match result {
        Err(FfiError::Failed { code, .. }) => code,
        Ok(_) => "ok".into(),
    }
}

fn todo(core: &ErrandCore, title: &str, target: FfiCreateTarget) -> String {
    run(
        core,
        FfiCommand::Create {
            title: title.into(),
            notes: String::new(),
            target,
            after: None,
        },
    )
    .unwrap()
}

#[test]
fn checklist_through_the_binding() {
    let core = core();
    let t = todo(&core, "打包", FfiCreateTarget::Anytime);
    let lines = checklist_lines_from_paste("- 衣服\n- 电脑".into(), FfiPasteTarget::Notes).unwrap();
    assert_eq!(lines, Some(vec!["衣服".to_string(), "电脑".to_string()]));
    run(
        &core,
        FfiCommand::AddChecklist {
            item: t.clone(),
            after: None,
            titles: lines.unwrap(),
        },
    );
    let items = core.checklist(t.clone()).unwrap();
    run(
        &core,
        FfiCommand::ToggleChecklist {
            id: items[0].id.clone(),
        },
    );
    let row = core.item(t.clone()).unwrap();
    assert_eq!((row.checklist_done, row.checklist_total), (1, 2));
    assert!(core.checklist(t).unwrap()[0].done);
    assert_eq!(
        command_id(FfiCommand::AddChecklist {
            item: String::new(),
            after: None,
            titles: vec![]
        })
        .unwrap(),
        "checklist.add"
    );
    // 「elsewhere」这种不存在的目标现在写不出来（FfiPasteTarget 只有清单和备注）；
    // 两个目标的区别见 ffi_typed_params。
}

#[test]
fn tags_states_and_list_page_filter() {
    let core = core();
    let jia = run(
        &core,
        FfiCommand::CreateTag {
            title: "甲".into(),
            parent: None,
        },
    )
    .unwrap();
    let yi = run(
        &core,
        FfiCommand::CreateTag {
            title: "乙".into(),
            parent: Some(jia.clone()),
        },
    )
    .unwrap();
    run(
        &core,
        FfiCommand::SetTagShortcut {
            id: jia.clone(),
            shortcut: Some("j".into()),
        },
    );
    let tags = core.tags().unwrap();
    assert_eq!(tags[0].shortcut.as_deref(), Some("j"));
    assert_eq!(tags[1].parent_id.as_deref(), Some(jia.as_str()));

    let p = run(
        &core,
        FfiCommand::CreateProject {
            title: "p".into(),
            notes: String::new(),
            area: None,
        },
    )
    .unwrap();
    let a = todo(&core, "A", FfiCreateTarget::Project { id: p.clone() });
    let b = todo(&core, "B", FfiCreateTarget::Project { id: p.clone() });
    run(
        &core,
        FfiCommand::SetTags {
            ids: vec![a.clone()],
            add: vec![yi.clone()],
            remove: vec![],
        },
    );
    let states = core.tag_states(vec![a.clone(), b.clone()]).unwrap();
    assert_eq!(
        (states[0].tag_id.as_str(), states[0].mixed),
        (yi.as_str(), true)
    );
    assert_eq!(core.item(a.clone()).unwrap().tag_ids, vec![yi.clone()]);

    let page = core
        .list_page(
            FfiPageKey::View {
                key: FfiViewKey::List {
                    key: FfiListKey::Project { id: p.clone() },
                },
            },
            vec![jia.clone()],
            false,
        )
        .unwrap();
    let ids: Vec<String> = page
        .sections
        .iter()
        .flat_map(|s| s.rows.iter().map(|r| r.id.clone()))
        .collect();
    assert_eq!(ids, vec![a.clone()], "parent tag filter includes its child");
    assert_eq!(page.tags, vec![yi.clone()]);
    let tagged = core
        .list_page(FfiPageKey::Tag { id: yi.clone() }, vec![], false)
        .unwrap();
    assert_eq!(tagged.sections[0].rows.len(), 1);
    assert!(core
        .list_page(FfiPageKey::Tag { id: String::new() }, vec![], false)
        .is_err());

    run(
        &core,
        FfiCommand::ToggleTag {
            ids: vec![a.clone(), b.clone()],
            tag: yi.clone(),
        },
    );
    assert_eq!(core.item(b).unwrap().tag_ids, vec![yi.clone()]);
    run(&core, FfiCommand::DeleteTag { id: jia });
    assert!(core.tags().unwrap().is_empty());
    assert!(!core.hide_later().unwrap());
    core.set_hide_later(true).unwrap();
    assert!(core.hide_later().unwrap());
}

#[test]
fn headings_close_and_empty_trash() {
    let core = core();
    let p = run(
        &core,
        FfiCommand::CreateProject {
            title: "p".into(),
            notes: String::new(),
            area: None,
        },
    )
    .unwrap();
    let h1 = run(
        &core,
        FfiCommand::CreateHeading {
            project: p.clone(),
            title: "一".into(),
        },
    )
    .unwrap();
    let h2 = run(
        &core,
        FfiCommand::CreateHeading {
            project: p.clone(),
            title: "二".into(),
        },
    )
    .unwrap();
    let t = todo(&core, "t", FfiCreateTarget::Heading { id: h1.clone() });
    run(
        &core,
        FfiCommand::ReorderHeading {
            id: h1.clone(),
            after: Some(h2.clone()),
            before: None,
        },
    );
    let hs = core.headings(p.clone()).unwrap();
    assert_eq!(
        hs.iter().map(|h| h.title.as_str()).collect::<Vec<_>>(),
        ["二", "一"]
    );
    assert_eq!(hs[1].open, 1);
    assert_eq!(hs[1].version, 2);
    run(
        &core,
        FfiCommand::RenameHeading {
            id: h2.clone(),
            title: "贰".into(),
        },
    );
    assert_eq!(
        code(core.execute(
            FfiCommand::ArchiveHeading {
                id: h1.clone(),
                // 「maybe」这种不认识的选择现在写不出来（FfiRemaining 是封闭枚举）；
                // 仍然可表示的错误是还有未关闭子项却没给 remaining。
                remaining: None
            },
            vec![]
        )),
        "invalid_argument"
    );
    run(
        &core,
        FfiCommand::ArchiveHeading {
            id: h1.clone(),
            remaining: Some(FfiRemaining::CompleteAll),
        },
    );
    assert!(core.headings(p.clone()).unwrap()[1].archived);
    run(&core, FfiCommand::RestoreHeading { id: h1.clone() });
    let converted = run(&core, FfiCommand::ConvertHeading { id: h2 }).unwrap();
    assert_eq!(core.item(converted).unwrap().kind, FfiItemKind::Project);

    // 任务转换为项目（N12）：同一个 ID，清单变成里面的任务。
    let todo = todo(&core, "换护照", FfiCreateTarget::Anytime);
    core.execute(
        FfiCommand::AddChecklist {
            item: todo.clone(),
            after: None,
            titles: vec!["预约".into(), "取件".into()],
        },
        vec![],
    )
    .unwrap();
    let second = self::todo(&core, "装修", FfiCreateTarget::Inbox);
    let ids = vec![todo.clone(), second.clone()];
    let same = run(&core, FfiCommand::ConvertTodo { ids }).unwrap();
    assert_eq!(same, todo, "the first one");
    assert_eq!(core.item(todo.clone()).unwrap().kind, FfiItemKind::Project);
    assert_eq!(core.item(second).unwrap().kind, FfiItemKind::Project);
    assert!(core.checklist(todo).unwrap().is_empty());

    // 关闭项目：先查数量，再带剩余处理关闭。
    core.execute(
        FfiCommand::Reopen {
            ids: vec![t.clone()],
        },
        vec![],
    )
    .unwrap();
    assert_eq!(core.open_children(vec![p.clone()]).unwrap(), 1);
    assert_eq!(
        code(core.execute(
            FfiCommand::Close {
                ids: vec![p.clone()],
                status: FfiItemStatus::Completed,
                remaining: None
            },
            vec![]
        )),
        "invalid_argument"
    );
    let close = FfiCommand::Close {
        ids: vec![p.clone()],
        status: FfiItemStatus::Canceled,
        remaining: Some(FfiRemaining::CancelAll),
    };
    assert_eq!(command_id(close.clone()).unwrap(), "todo.cancel");
    run(&core, close);
    assert_eq!(
        core.item(t.clone()).unwrap().status,
        FfiItemStatus::Canceled
    );
    assert_eq!(
        core.item(p.clone()).unwrap().status,
        FfiItemStatus::Canceled
    );

    core.execute(
        FfiCommand::Delete {
            ids: vec![p.clone()],
        },
        vec![],
    )
    .unwrap();
    let preview = core.empty_trash_preview().unwrap();
    assert_eq!((preview.items, preview.headings), (2, 1));
    // 侧边栏的垃圾箱行数（N16）：关闭的项目是一行，子项跟着走。
    assert_eq!(core.sidebar().unwrap().trash_items, 1);
    run(&core, FfiCommand::EmptyTrash);
    assert!(core.item(p).is_err());
    assert_eq!(core.sidebar().unwrap().trash_items, 0);
}

#[test]
fn search_hits_carry_kind_project_and_highlights() {
    let core = core();
    let p = run(
        &core,
        FfiCommand::CreateProject {
            title: "p".into(),
            notes: String::new(),
            area: None,
        },
    )
    .unwrap();
    run(
        &core,
        FfiCommand::CreateHeading {
            project: p.clone(),
            title: "Next Action".into(),
        },
    );
    let t = todo(&core, "Straße", FfiCreateTarget::Anytime);
    core.execute(
        FfiCommand::Edit {
            id: t,
            title: None,
            notes: Some("note with Straße".into()),
        },
        vec![],
    )
    .unwrap();
    let hit = &core
        .search("action".into(), FfiSearchScope::QuickFind)
        .unwrap()[0];
    assert_eq!(hit.kind, FfiSearchHitKind::Heading);
    assert_eq!(hit.project_id.as_deref(), Some(p.as_str()));
    assert_eq!(hit.title_ranges, vec![FfiTextRange { start: 5, len: 6 }]);
    assert!(!hit.logged);
    let hits = core.search("ss".into(), FfiSearchScope::Full).unwrap();
    assert_eq!(
        hits[0].title_ranges,
        vec![FfiTextRange { start: 4, len: 1 }]
    );
    assert_eq!(
        highlight_ranges("Cafe\u{301}".into(), "café".into()),
        vec![FfiTextRange { start: 0, len: 5 }]
    );
}

#[test]
fn default_tags_are_seeded_once() {
    let core = core();
    let names: Vec<String> = ["Home", "Office", "Errand", "Important", "Pending"]
        .map(String::from)
        .to_vec();
    assert_eq!(core.seed_default_tags(names.clone()).unwrap().len(), 5);
    assert_eq!(
        core.tags()
            .unwrap()
            .into_iter()
            .map(|t| t.title)
            .collect::<Vec<_>>(),
        names
    );
    assert!(core.seed_default_tags(names).unwrap().is_empty());
    assert!(!core.history().can_undo);
}

#[test]
fn all_projects_through_the_binding() {
    // K3：分组的 kind 是 plain / area / later / logged，later 的 container_id 是领域。
    let core = core();
    let area = run(
        &core,
        FfiCommand::CreateArea {
            title: "Family".into(),
        },
    )
    .unwrap();
    let project = |title: &str, area: Option<&String>| {
        run(
            &core,
            FfiCommand::CreateProject {
                title: title.into(),
                notes: String::new(),
                area: area.cloned(),
            },
        )
        .unwrap()
    };
    let rome = project("Vacation in Rome", Some(&area));
    let photo = project("Photo Book", Some(&area));
    let loose = project("Side Quest", None);
    let done = project("Old Launch", None);
    let t = todo(
        &core,
        "Book flights",
        FfiCreateTarget::Project { id: rome.clone() },
    );
    todo(&core, "Pack", FfiCreateTarget::Project { id: rome.clone() });
    run(&core, FfiCommand::Complete { ids: vec![t] });
    run(
        &core,
        FfiCommand::SetWhen {
            ids: vec![photo.clone()],
            when: FfiWhenInput::Someday,
        },
    );
    run(
        &core,
        FfiCommand::Complete {
            ids: vec![done.clone()],
        },
    );
    let sections = core.all_projects().unwrap();
    let shape: Vec<(FfiSectionKind, Vec<String>)> = sections
        .iter()
        .map(|s| {
            (
                s.kind.clone(),
                s.rows.iter().map(|r| r.id.clone()).collect(),
            )
        })
        .collect();
    assert_eq!(
        shape,
        vec![
            (FfiSectionKind::Plain, vec![loose]),
            (
                FfiSectionKind::Container {
                    kind: FfiContainerKind::Area,
                    id: area.clone(),
                    title: "Family".into(),
                    is_evening: false,
                },
                vec![rome.clone()]
            ),
            (FfiSectionKind::Later { area: Some(area) }, vec![photo]),
            (FfiSectionKind::Logged, vec![done]),
        ]
    );
    let row = &sections[1].rows[0];
    assert_eq!((row.project_open, row.project_completed), (1, 1));
}

#[test]
fn deadlines_through_the_binding() {
    // N17：分组的 kind 是 overdue / day / month / year，`list_page("deadlines")` 带标签筛选。
    let core = core();
    let project = run(
        &core,
        FfiCommand::CreateProject {
            title: "Launch".into(),
            notes: String::new(),
            area: None,
        },
    )
    .unwrap();
    let late = todo(&core, "Late", FfiCreateTarget::Anytime);
    let far = todo(&core, "Far", FfiCreateTarget::Anytime);
    for (id, day) in [
        (&late, "2026-12-17"),
        (&project, "2026-12-19"),
        (&far, "2028-03-01"),
    ] {
        run(
            &core,
            FfiCommand::SetDeadline {
                ids: vec![id.clone()],
                deadline: day.into(),
            },
        );
    }
    let shape = |sections: Vec<errand_ffi::FfiSection>| -> Vec<(FfiSectionKind, Vec<String>)> {
        sections
            .into_iter()
            .map(|s| (s.kind, s.rows.into_iter().map(|r| r.id).collect()))
            .collect()
    };
    let want = vec![
        (FfiSectionKind::Overdue, vec![late]),
        (
            FfiSectionKind::Day {
                date: "2026-12-19".into(),
            },
            vec![project],
        ),
        (
            FfiSectionKind::Year {
                date: "2028-01-01".into(),
            },
            vec![far],
        ),
    ];
    assert_eq!(shape(core.deadlines().unwrap()), want);
    let page = core
        .list_page(FfiPageKey::Deadlines, vec![], false)
        .unwrap();
    assert_eq!(shape(page.sections), want);
}

#[test]
fn day_pages_and_notes_through_the_binding() {
    // N34：`list_page` 认 `tomorrow`、`day:YYYY-MM-DD`、`notes`；新建的目标认 `day:YYYY-MM-DD`；
    // 快速查找里输入的日期给那一天和它的视图键。
    let core = core();
    let t = todo(
        &core,
        "明天",
        FfiCreateTarget::On {
            date: "2026-12-19".into(),
        },
    );
    let y = todo(
        &core,
        "元旦",
        FfiCreateTarget::On {
            date: "2027-01-01".into(),
        },
    );
    let n = run(
        &core,
        FfiCommand::CreateNote {
            title: "笔记".into(),
            notes: String::new(),
            target: FfiCreateTarget::Inbox,
            after: None,
        },
    )
    .unwrap();
    let rows = |key: FfiPageKey| -> Vec<String> {
        core.list_page(key, vec![], false)
            .unwrap()
            .sections
            .into_iter()
            .flat_map(|s| s.rows)
            .map(|r| r.id)
            .collect()
    };
    let t2 = todo(
        &core,
        "先做",
        FfiCreateTarget::On {
            date: "2026-12-19".into(),
        },
    );
    run(
        &core,
        FfiCommand::Reorder {
            ids: vec![t2.clone()],
            list: FfiOrderList::On {
                date: "2026-12-19".into(),
            },
            after: None,
            before: Some(t.clone()),
        },
    );
    assert_eq!(rows(FfiPageKey::Tomorrow), [t2, t]);
    assert_eq!(
        rows(FfiPageKey::On {
            date: "2027-01-01".into()
        }),
        [y]
    );
    assert_eq!(rows(FfiPageKey::Notes), [n]);
    // 日期本身写错仍是核心拒的（`On{date}` 保留 String）。
    for bad in ["", "2027-02-29"] {
        assert!(
            core.list_page(FfiPageKey::On { date: bad.into() }, vec![], false)
                .is_err(),
            "{bad}"
        );
    }
    let page = core.day_page("jan 1".into(), false).unwrap().unwrap();
    assert_eq!(
        (page.day.as_str(), page.view.as_str()),
        ("2027-01-01", "day:2027-01-01")
    );
    assert_eq!(core.day_page("report".into(), false).unwrap(), None);
}

/// L2：领域改名、删除领域（含删除前的数量），复制项目、⌘D 复制任务，侧边栏里已完成未入日志的项目。
#[test]
fn areas_and_projects_through_the_binding() {
    let core = core();
    let area = run(
        &core,
        FfiCommand::CreateArea {
            title: "工作".into(),
        },
    )
    .unwrap();
    run(
        &core,
        FfiCommand::RenameArea {
            id: area.clone(),
            title: "教英语".into(),
        },
    );
    assert_eq!(core.sidebar().unwrap().areas[0].title, "教英语");
    assert_eq!(
        command_id(FfiCommand::RenameArea {
            id: area.clone(),
            title: "x".into()
        })
        .unwrap(),
        "area.rename"
    );
    let project = run(
        &core,
        FfiCommand::CreateProject {
            title: "入职".into(),
            notes: String::new(),
            area: Some(area.clone()),
        },
    )
    .unwrap();
    let t = todo(
        &core,
        "开账号",
        FfiCreateTarget::Project {
            id: project.clone(),
        },
    );
    let copy = run(
        &core,
        FfiCommand::DuplicateProject {
            id: project.clone(),
        },
    )
    .unwrap();
    assert_ne!(copy, project);
    assert_eq!(core.item(copy.clone()).unwrap().title, "入职");
    let dup = run(
        &core,
        FfiCommand::Duplicate {
            ids: vec![t.clone()],
        },
    )
    .unwrap();
    assert_eq!(core.item(dup).unwrap().title, "开账号");

    run(
        &core,
        FfiCommand::Complete {
            ids: vec![copy.clone()],
        },
    );
    let row = core
        .sidebar()
        .unwrap()
        .projects
        .into_iter()
        .find(|p| p.id == copy)
        .unwrap();
    assert!(row.closed);

    let preview = core.delete_preview(vec![area.clone()]).unwrap();
    assert_eq!(preview.items, 5);
    run(&core, FfiCommand::DeleteArea { id: area.clone() });
    assert!(core.sidebar().unwrap().areas.is_empty());
    assert_eq!(
        code(core.execute(FfiCommand::DeleteArea { id: area }, vec![])),
        "not_found"
    );
}

/// N6：侧边栏的拖动排序：领域在相邻两个领域之间，项目在某个领域里（带 `area`，换领域一次撤销）。
#[test]
fn sidebar_reorder_through_the_binding() {
    let core = core();
    let area = |title: &str| {
        run(
            &core,
            FfiCommand::CreateArea {
                title: title.into(),
            },
        )
        .unwrap()
    };
    let work = area("工作");
    let home = area("家");
    let project = |title: &str, area: &str| {
        run(
            &core,
            FfiCommand::CreateProject {
                title: title.into(),
                notes: String::new(),
                area: Some(area.into()),
            },
        )
        .unwrap()
    };
    let report = project("周报", &work);
    let reno = project("装修", &home);
    run(
        &core,
        FfiCommand::ReorderArea {
            id: home.clone(),
            after: None,
            before: Some(work.clone()),
        },
    );
    let titles: Vec<String> = core
        .sidebar()
        .unwrap()
        .areas
        .into_iter()
        .map(|a| a.title)
        .collect();
    assert_eq!(titles, vec!["家", "工作"]);
    run(
        &core,
        FfiCommand::ReorderProject {
            id: report.clone(),
            area: Some(home.clone()),
            after: Some(reno.clone()),
            before: None,
        },
    );
    let in_home: Vec<String> = core
        .sidebar()
        .unwrap()
        .projects
        .into_iter()
        .filter(|p| p.area_id.as_deref() == Some(home.as_str()))
        .map(|p| p.id)
        .collect();
    assert_eq!(in_home, vec![reno, report]);
    assert_eq!(
        command_id(FfiCommand::ReorderArea {
            id: home.clone(),
            after: None,
            before: None
        })
        .unwrap(),
        "area.reorder"
    );
    assert_eq!(
        command_id(FfiCommand::ReorderProject {
            id: home,
            area: None,
            after: None,
            before: None
        })
        .unwrap(),
        "project.reorder"
    );
}

/// N8：领域页的分组 kind 是 plain / upcoming / someday；隐藏以后的项时后两组不要。
#[test]
fn area_upcoming_and_someday_through_the_binding() {
    let core = core();
    let area = run(
        &core,
        FfiCommand::CreateArea {
            title: "Review".into(),
        },
    )
    .unwrap();
    let key = FfiPageKey::View {
        key: FfiViewKey::List {
            key: FfiListKey::Area { id: area.clone() },
        },
    };
    let in_area = || FfiCreateTarget::Area { id: area.clone() };
    let now = todo(&core, "now", in_area());
    let soon = todo(&core, "soon", in_area());
    let idea = todo(&core, "idea", in_area());
    let when = |id: &String, when: FfiWhenInput| {
        run(
            &core,
            FfiCommand::SetWhen {
                ids: vec![id.clone()],
                when,
            },
        );
    };
    when(
        &soon,
        FfiWhenInput::On {
            date: "2027-03-18".into(),
        },
    );
    when(&idea, FfiWhenInput::Someday);
    let shape = |hide: bool| -> Vec<(FfiSectionKind, Vec<String>)> {
        core.list_page(key.clone(), vec![], hide)
            .unwrap()
            .sections
            .into_iter()
            .map(|s| (s.kind, s.rows.into_iter().map(|r| r.id).collect()))
            .collect()
    };
    assert_eq!(
        shape(false),
        vec![
            (FfiSectionKind::Plain, vec![now.clone()]),
            (FfiSectionKind::Upcoming, vec![soon]),
            (FfiSectionKind::Someday, vec![idea]),
        ]
    );
    assert_eq!(shape(true), vec![(FfiSectionKind::Plain, vec![now])]);
}

#[test]
fn notes_through_the_binding() {
    let core = core();
    let first = todo(&core, "带伞", FfiCreateTarget::Anytime);
    let note = run(
        &core,
        FfiCommand::CreateNote {
            title: "航站楼在 T2".into(),
            notes: "提前两小时".into(),
            target: FfiCreateTarget::Anytime,
            after: Some(first.clone()),
        },
    )
    .unwrap();
    let row = core.item(note.clone()).unwrap();
    assert_eq!(
        (row.kind, row.notes.as_str()),
        (FfiItemKind::Note, "提前两小时")
    );

    let ids = vec![first.clone()];
    run(&core, FfiCommand::ConvertToNote { ids: ids.clone() });
    assert_eq!(core.item(first.clone()).unwrap().kind, FfiItemKind::Note);
    // 笔记没有截止日期。
    assert_eq!(
        code(core.execute(
            FfiCommand::SetDeadline {
                ids: ids.clone(),
                deadline: "2026-12-20".into()
            },
            vec![]
        )),
        "invalid_argument"
    );
    run(&core, FfiCommand::ConvertToTodo { ids });
    assert_eq!(core.item(first).unwrap().kind, FfiItemKind::Todo);
}

/// N43：快捷指令补齐的四件事从绑定层看：命令 ID、彻底删除、复制分组标题、两个时间命令、Find Items。
#[test]
fn the_shortcuts_gap_commands_and_find_items_through_the_binding() {
    let core = core();
    let p = run(
        &core,
        FfiCommand::CreateProject {
            title: "搬家".into(),
            notes: String::new(),
            area: None,
        },
    )
    .unwrap();
    let h = run(
        &core,
        FfiCommand::CreateHeading {
            project: p.clone(),
            title: "打包".into(),
        },
    )
    .unwrap();
    let box_ = run(
        &core,
        FfiCommand::Create {
            title: "订纸箱".into(),
            notes: String::new(),
            target: FfiCreateTarget::Heading { id: h.clone() },
            after: None,
        },
    )
    .unwrap();
    let car = todo(&core, "订车", FfiCreateTarget::Anytime);

    for (command, id) in [
        (
            FfiCommand::DeleteForever {
                ids: vec![car.clone()],
            },
            "todo.delete_forever",
        ),
        (
            FfiCommand::SetCompletionDate {
                ids: vec![car.clone()],
                at: 1,
                day: "2026-12-01".into(),
            },
            "todo.set_completion_date",
        ),
        (
            FfiCommand::SetCreationDate {
                ids: vec![car.clone()],
                at: 1,
            },
            "todo.set_creation_date",
        ),
    ] {
        assert_eq!(command_id(command).unwrap(), id);
    }

    // Find Items：类型、标题、所属、排序、上限。
    let mut query = empty_find();
    query.title = Some("订".into());
    assert_eq!(
        core.find_items(query.clone()).unwrap(),
        vec![box_.clone(), car.clone()]
    );
    query.sort = Some(FfiFindSort::Title);
    assert_eq!(
        core.find_items(query.clone()).unwrap(),
        vec![box_.clone(), car.clone()]
    );
    query.limit = 1;
    assert_eq!(core.find_items(query.clone()).unwrap(), vec![box_.clone()]);
    let mut headings = empty_find();
    headings.kind = Some(FfiFindKind::Heading);
    assert_eq!(core.find_items(headings).unwrap(), vec![h.clone()]);
    // N58：`sort: "nope"` 这种写法在类型里就写不出来了，原来的 invalid_argument 路径没了；
    // 八种排序的逐变体覆盖在 ffi_typed_outputs::find_query_filters_are_typed_enums。

    // 创建时间的区间。
    run(
        &core,
        FfiCommand::SetCreationDate {
            ids: vec![car.clone()],
            at: 1_000_000,
        },
    );
    assert_eq!(core.item_info(car.clone()).unwrap().created_at, 1_000_000);
    let mut created = empty_find();
    created.creation_to = Some(1_000_000);
    assert_eq!(core.find_items(created).unwrap(), vec![car.clone()]);

    // 完成时间：未关闭的项报错，关闭后改时间会换日志分组。
    assert_eq!(
        code(core.execute(
            FfiCommand::SetCompletionDate {
                ids: vec![car.clone()],
                at: 1_764_590_400_000,
                day: "2026-12-01".into(),
            },
            vec![]
        )),
        "invalid_argument"
    );
    run(
        &core,
        FfiCommand::Complete {
            ids: vec![car.clone()],
        },
    );
    run(
        &core,
        FfiCommand::SetCompletionDate {
            ids: vec![car.clone()],
            at: 1_764_590_400_000,
            day: "2026-12-01".into(),
        },
    );
    assert_eq!(
        core.item(car.clone()).unwrap().closed_day.as_deref(),
        Some("2026-12-01")
    );
    let mut done = empty_find();
    done.completion_from = Some(1_764_590_400_000);
    assert_eq!(core.find_items(done).unwrap(), vec![car.clone()]);

    // 复制分组标题：组里的项跟着复制，一步撤销。
    let copy = run(
        &core,
        FfiCommand::Duplicate {
            ids: vec![h.clone()],
        },
    )
    .unwrap();
    assert_eq!(core.headings(p.clone()).unwrap().len(), 2);
    assert_eq!(core.headings(p.clone()).unwrap()[1].id, copy);
    run(&core, FfiCommand::Undo);
    assert_eq!(core.headings(p.clone()).unwrap().len(), 1);

    // 彻底删除分组标题：组里的项一起没了；一步撤销全部回来。
    run(
        &core,
        FfiCommand::DeleteForever {
            ids: vec![h.clone()],
        },
    );
    assert!(core.item(box_.clone()).is_err());
    assert!(core.headings(p.clone()).unwrap().is_empty());
    run(&core, FfiCommand::Undo);
    assert_eq!(core.item(box_).unwrap().title, "订纸箱");
}

/// 不筛任何条件、上限 500 的查询：测试按需改几个字段。
fn empty_find() -> errand_ffi::FfiFindQuery {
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
