//! 录入（C2）：快速添加的自然语言创建、Jump Start 文本、多行粘贴、`errand://` 外部入口。
//! D = 2026-12-18（星期五）。

mod support;

use errand_core::quick_entry::{paste_lines, EntryInput, UrlOutcome};
use errand_core::{Command, CreateTarget, ItemRow, RepeatMode, RepeatSpec, View, When};
use support::*;

fn quick(core: &errand_core::Core, text: &str) -> ItemRow {
    let id = run(
        core,
        Command::QuickEntry(EntryInput {
            title: text.into(),
            parse_title: true,
            ..EntryInput::default()
        }),
    )
    .created_id()
    .expect("created");
    core.item(&id).unwrap()
}

fn dated(date: &str) -> When {
    When::On {
        date: date.into(),
        evening: false,
    }
}

#[test]
fn quick_entry_without_a_date_goes_to_the_inbox() {
    let (core, _) = core();
    let row = quick(&core, "  买猫粮 ");
    assert_eq!(row.title, "买猫粮");
    assert_eq!(row.when, When::Inbox);
    assert_eq!(row.reminder_time, None);
}

#[test]
fn quick_entry_uses_the_parsed_when_and_time() {
    let (core, _) = core();
    let row = quick(&core, "写周报 fri 8pm");
    assert_eq!(row.title, "写周报");
    assert_eq!(row.when, dated("2026-12-25"));
    assert_eq!(row.reminder_time.as_deref(), Some("20:00"));
    let row = quick(&core, "今晚 看书");
    assert_eq!(
        row.when,
        When::On {
            date: D.into(),
            evening: true
        }
    );
    assert!(row.in_today);
    let row = quick(&core, "某天 学吉他");
    assert_eq!(row.when, When::Someday);
}

/// UX10：无效日期不进位、不吞原文；撤回后原样保存，不加日期。
#[test]
fn ux10_invalid_date_and_reverted_prefix_are_saved_as_text() {
    let (core, _) = core();
    let row = quick(&core, "2月30日交报告");
    assert_eq!(row.title, "2月30日交报告");
    assert_eq!(row.when, When::Inbox);

    let id = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "tom".into(),
            parse_title: true,
            ignored: vec!["tom".into()],
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    let row = core.item(&id).unwrap();
    assert_eq!(row.title, "tom");
    assert_eq!(row.when, When::Inbox);
}

#[test]
fn literal_titles_are_not_parsed() {
    let (core, _) = core();
    let id = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "tomorrow's agenda".into(),
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    let row = core.item(&id).unwrap();
    assert_eq!(row.title, "tomorrow's agenda");
    assert_eq!(row.when, When::Inbox);
}

#[test]
fn explicit_fields_list_and_deadline() {
    let (core, _) = core();
    let work = project(&core, "工作");
    let id = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "写周报".into(),
            notes: "第 51 周".into(),
            when: Some("fri".into()),
            deadline: Some("2027-01-08".into()),
            list: Some("工作".into()),
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    let row = core.item(&id).unwrap();
    assert_eq!(row.project_id.as_deref(), Some(work.as_str()));
    assert_eq!(row.when, dated("2026-12-25"));
    assert_eq!(row.deadline.as_deref(), Some("2027-01-08"));
    assert_eq!(row.notes, "第 51 周");

    // 只有截止日、没有 When：留在收件箱（Things，§2.2）。
    let id = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "交税".into(),
            deadline: Some("dec 31".into()),
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    let row = core.item(&id).unwrap();
    assert_eq!(row.when, When::Inbox);
    assert_eq!(row.deadline.as_deref(), Some("2026-12-31"));

    // 列表也可以直接给 ID；没有 When 时取列表默认（随时）。
    let home = area(&core, "家");
    let id = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "修水管".into(),
            list: Some(home.clone()),
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    let row = core.item(&id).unwrap();
    assert_eq!(row.area_id.as_deref(), Some(home.as_str()));
    assert_eq!(row.when, When::Anytime);
}

/// J3：快速添加的目标菜单选了「无项目」（Things：Move → No Project 把收件箱的项放进随时）。
/// `list` 写移动命令的稳定键 `no_list`：建成随时、不属于任何项目；标题里的日期照样识别。
#[test]
fn quick_entry_to_no_project_goes_to_anytime() {
    let (core, _) = core();
    let entry = |title: &str| EntryInput {
        title: title.into(),
        list: Some("no_list".into()),
        parse_title: true,
        ..EntryInput::default()
    };
    let id = run(&core, Command::QuickEntry(entry("买木板")))
        .created_id()
        .unwrap();
    let row = core.item(&id).unwrap();
    assert_eq!(row.when, When::Anytime);
    assert_eq!((row.project_id, row.area_id), (None, None));
    assert_eq!(views_of(&core, &id), vec![View::Anytime]);
    let id = run(&core, Command::QuickEntry(entry("买钉子 明天")))
        .created_id()
        .unwrap();
    let row = core.item(&id).unwrap();
    assert_eq!(row.when, dated("2026-12-19"));
    assert_eq!(row.title, "买钉子");
    assert_eq!(views_of(&core, &id), vec![View::Upcoming]);
}

#[test]
fn bad_fields_are_clear_errors_and_write_nothing() {
    let (core, _) = core();
    project(&core, "工作");
    area(&core, "工作");
    let before = core.history();
    let cases: Vec<(EntryInput, &str)> = vec![
        (
            EntryInput {
                title: "x".into(),
                when: Some("fri lunch".into()),
                ..EntryInput::default()
            },
            "invalid_argument",
        ),
        (
            EntryInput {
                title: "x".into(),
                deadline: Some("someday".into()),
                ..EntryInput::default()
            },
            "invalid_argument",
        ),
        (
            EntryInput {
                title: "x".into(),
                deadline: Some("2027-02-30".into()),
                ..EntryInput::default()
            },
            "invalid_argument",
        ),
        (
            EntryInput {
                title: "x".into(),
                list: Some("没有这个".into()),
                ..EntryInput::default()
            },
            "not_found",
        ),
        // 项目和领域同名：不猜。
        (
            EntryInput {
                title: "x".into(),
                list: Some("工作".into()),
                ..EntryInput::default()
            },
            "invalid_argument",
        ),
        (EntryInput::default(), "invalid_argument"),
    ];
    for (input, code) in cases {
        let err = core
            .execute(Command::QuickEntry(input.clone()))
            .unwrap_err();
        assert_eq!(err.code().as_str(), code, "{input:?}: {err}");
    }
    assert_eq!(core.history(), before);
}

#[test]
fn jump_start_text_sets_when_and_reminder_on_the_selection() {
    let (core, _) = core();
    let a = inbox_todo(&core, "a");
    let b = anytime(&core, "b");
    let out = run(
        &core,
        Command::JumpStart {
            ids: vec![a.clone(), b.clone()],
            text: "wed 8pm".into(),
        },
    );
    assert_eq!(out.change().ids, [a.clone(), b.clone()]);
    for id in [&a, &b] {
        let row = core.item(id).unwrap();
        assert_eq!(row.when, dated("2026-12-23"));
        assert_eq!(row.reminder_time.as_deref(), Some("20:00"));
    }
    // 不带时间改日期保留原提醒时刻（UX05）；随时、某天清除提醒。
    run(
        &core,
        Command::JumpStart {
            ids: vec![a.clone()],
            text: "明天".into(),
        },
    );
    let row = core.item(&a).unwrap();
    assert_eq!(row.when, dated("2026-12-19"));
    assert_eq!(row.reminder_time.as_deref(), Some("20:00"));
    run(
        &core,
        Command::JumpStart {
            ids: vec![a.clone()],
            text: "someday".into(),
        },
    );
    let row = core.item(&a).unwrap();
    assert_eq!(row.when, When::Someday);
    assert_eq!(row.reminder_time, None);
    // 一次撤销整组回退。
    run(&core, Command::Undo);
    assert_eq!(core.item(&a).unwrap().when, dated("2026-12-19"));

    let err = core
        .execute(Command::JumpStart {
            ids: vec![a.clone()],
            text: "2月30日".into(),
        })
        .unwrap_err();
    assert_eq!(err.code().as_str(), "invalid_argument");
}

#[test]
fn paste_lines_strip_list_markers() {
    let text = "- 买牛奶\n* 取快递\r\n1. 交房租\n  2) 打电话\n[ ] 看书\n- [x] 写日记\n\n   \n普通一行\n•  圆点";
    assert_eq!(
        paste_lines(text),
        [
            "买牛奶",
            "取快递",
            "交房租",
            "打电话",
            "看书",
            "写日记",
            "普通一行",
            "圆点"
        ]
    );
    // 数字开头但不是编号的行保留原样。
    assert_eq!(
        paste_lines("2026 计划\n3.5 版本"),
        ["2026 计划", "3.5 版本"]
    );
}

/// 退出条件后半：粘贴是一个命令、一个撤销组，归属当前列表。
#[test]
fn paste_is_one_command_and_one_undo() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let first = new_in(&core, "已有", CreateTarget::Project(p.clone()));
    let out = run(
        &core,
        Command::CreateTodos {
            text: "- 打包\n- 订车\n- 退押金".into(),
            target: CreateTarget::Project(p.clone()),
            after: Some(first.clone()),
        },
    );
    assert_eq!(out.change().ids.len(), 3);
    let titles: Vec<String> = core
        .view(&errand_core::ViewKey::List(errand_core::ListKey::Project(
            p.clone(),
        )))
        .unwrap()
        .rows()
        .map(|r| r.title.clone())
        .collect();
    assert_eq!(titles, ["已有", "打包", "订车", "退押金"]);
    assert_eq!(core.history().undo_label(), Some("edit.paste"));

    run(&core, Command::Undo);
    let titles: Vec<String> = core
        .view(&errand_core::ViewKey::List(errand_core::ListKey::Project(
            p,
        )))
        .unwrap()
        .rows()
        .map(|r| r.title.clone())
        .collect();
    assert_eq!(titles, ["已有"]);
    run(&core, Command::Redo);
    // 四个任务；项目本身在随时里是它自己的分组标题，不是一行（F1）。
    assert_eq!(members_count(&core, View::Anytime), 4);
}

fn members_count(core: &errand_core::Core, view: View) -> usize {
    core.query(view).unwrap().len()
}

#[test]
fn blank_paste_changes_nothing() {
    let (core, _) = core();
    let out = core
        .execute(Command::CreateTodos {
            text: "\n - \n[ ]\n".into(),
            target: CreateTarget::Inbox,
            after: None,
        })
        .unwrap();
    assert!(out.unchanged());
    assert!(!core.history().can_undo());
}

/// 外部写入默认关闭（design.md §9.1）：打开「允许外部添加」后才能用 URL 新建。
#[test]
fn external_add_is_off_until_allowed() {
    let (core, _) = core();
    assert!(!core.external_add_allowed().unwrap());
    let err = core
        .open_url("errand://add?title=%E5%86%99%E5%91%A8%E6%8A%A5&when=fri")
        .unwrap_err();
    assert_eq!(err.code().as_str(), "external_add_disabled");
    assert!(core.query(View::Inbox).unwrap().is_empty());
    assert!(core.query(View::Upcoming).unwrap().is_empty());

    core.set_external_add_allowed(true).unwrap();
    let out = core
        .open_url("errand://add?title=%E5%86%99%E5%91%A8%E6%8A%A5&when=fri+8pm&deadline=2027-01-08")
        .unwrap();
    let UrlOutcome::Created { id } = out else {
        panic!("{out:?}")
    };
    let row = core.item(&id).unwrap();
    assert_eq!(row.title, "写周报");
    assert_eq!(row.when, dated("2026-12-25"));
    assert_eq!(row.reminder_time.as_deref(), Some("20:00"));
    assert_eq!(row.deadline.as_deref(), Some("2027-01-08"));
    // 外部新建也进撤销栈（所有入口都走 CommandBus）。
    assert_eq!(core.history().undo_label(), Some("todo.create"));
}

#[test]
fn show_urls_are_read_only_and_always_allowed() {
    let (core, _) = core();
    let id = inbox_todo(&core, "a");
    assert_eq!(
        core.open_url(&format!("errand://show?id={id}")).unwrap(),
        UrlOutcome::ShowItem { id: id.clone() }
    );
    assert_eq!(
        core.open_url("errand://show?view=today").unwrap(),
        UrlOutcome::ShowView {
            view: "today".into()
        }
    );
    let err = core.open_url("errand://show?id=nope").unwrap_err();
    assert_eq!(err.code().as_str(), "not_found");
}

/// N30：`show?id=` 还接受领域、标签和内置列表（Things 文章 2803573 的名字；`trash` 是 Errand 自己的）。
/// 没有「明天」列表：和快速查找的 Tomorrow 一样到计划。
#[test]
fn show_id_takes_areas_tags_and_built_in_lists() {
    let (core, _) = core();
    let area = area(&core, "工作");
    let tag = run(
        &core,
        Command::CreateTag {
            title: "急".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    for (id, view) in [
        (area.as_str(), format!("area:{area}")),
        (tag.as_str(), format!("tag:{tag}")),
        ("inbox", "inbox".into()),
        ("today", "today".into()),
        ("anytime", "anytime".into()),
        ("upcoming", "upcoming".into()),
        ("someday", "someday".into()),
        ("logbook", "logbook".into()),
        ("trash", "trash".into()),
        ("tomorrow", "upcoming".into()),
        ("deadlines", "deadlines".into()),
        ("repeating", "repeating".into()),
        ("all-projects", "all_projects".into()),
        ("logged-projects", "logged_projects".into()),
    ] {
        assert_eq!(
            core.open_url(&format!("errand://show?id={id}")).unwrap(),
            UrlOutcome::ShowView { view },
            "{id}"
        );
    }
    run(&core, Command::DeleteTag { id: tag.clone() });
    run(&core, Command::DeleteArea { id: area.clone() });
    for id in [tag, area] {
        let err = core
            .open_url(&format!("errand://show?id={id}"))
            .unwrap_err();
        assert_eq!(err.code().as_str(), "not_found", "deleted");
    }
}

/// N1：应用改名为 Errand。新链接是 `errand://`；备注里已有的 `daybook://` 链接照样能打开（只认输入，不再生成）。
#[test]
fn the_old_daybook_scheme_is_still_accepted_on_input() {
    let (core, _) = core();
    let id = inbox_todo(&core, "a");
    for url in [
        format!("daybook://show?id={id}"),
        format!("DayBook://show?id={id}"),
        format!("ERRAND://show?id={id}"),
    ] {
        assert_eq!(
            core.open_url(&url).unwrap(),
            UrlOutcome::ShowItem { id: id.clone() },
            "{url}"
        );
    }
    core.set_external_add_allowed(true).unwrap();
    assert!(matches!(
        core.open_url("daybook://add?title=old%20link").unwrap(),
        UrlOutcome::Created { .. }
    ));
    let err = core.open_url("daybookx://show?view=today").unwrap_err();
    assert!(err.to_string().contains("errand://"), "{err}");
}

#[test]
fn malformed_urls_are_rejected_with_a_reason() {
    let (core, _) = core();
    core.set_external_add_allowed(true).unwrap();
    for (url, needle) in [
        ("https://add?title=x", "scheme"),
        ("errand://delete?id=x", "action"),
        ("errand://add", "title"),
        ("errand://add?title=x&color=red", "color"),
        ("errand://add?title=x&when=banana", "banana"),
        (
            "errand://add?title=x&when=2%E6%9C%8830%E6%97%A5",
            "not a date",
        ),
        ("errand://add?title=x&title=y", "twice"),
        ("errand://add?title=%ZZ", "percent"),
        ("errand://show", "id"),
        ("errand://show?view=nowhere", "nowhere"),
    ] {
        let err = core.open_url(url).unwrap_err();
        assert_eq!(err.code().as_str(), "invalid_argument", "{url}: {err}");
        assert!(err.to_string().contains(needle), "{url}: {err}");
    }
    assert!(!core.history().can_undo());
}

fn weekly() -> RepeatSpec {
    RepeatSpec {
        mode: RepeatMode::Schedule,
        rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
        anchor: None,
        lead_days: None,
        reminder_time: None,
    }
}

/// 改日期作用于模板时挪它的下一期（N27）；Jump Start 是改日期的另一个入口，带时间时那一期的副本带上提醒。
#[test]
fn jump_start_on_a_repeating_template_moves_its_next_occurrence() {
    let (core, _) = core();
    let plain = anytime(&core, "普通");
    let t = anytime(&core, "周报");
    run(
        &core,
        Command::SetRepeat {
            id: t.clone(),
            spec: weekly(),
        },
    );
    let template = core.item(&t).unwrap();
    let out = run(
        &core,
        Command::JumpStart {
            ids: vec![plain.clone(), t.clone()],
            text: "tomorrow 8pm".into(),
        },
    );
    let copy = core.item(&out.created_id().unwrap()).unwrap();
    let plain = core.item(&plain).unwrap();
    assert_eq!(copy.when, plain.when);
    assert_eq!(copy.reminder_time.as_deref(), Some("20:00"));
    assert_eq!(plain.reminder_time.as_deref(), Some("20:00"));
    assert_eq!(core.item(&t).unwrap(), template);
}

/// 快速添加、外部入口和粘贴只建普通任务，不会产生模板；按名称找列表时跳过模板项目。
#[test]
fn quick_entry_and_paste_never_create_templates() {
    let (core, _) = core();
    let p = project(&core, "月度复盘");
    run(
        &core,
        Command::SetRepeat {
            id: p.clone(),
            spec: weekly(),
        },
    );
    let a = quick(&core, "写周报 明天");
    let b = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "整理".into(),
            notes: "备注".into(),
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    let pasted = run(
        &core,
        Command::CreateTodos {
            text: "一\n二".into(),
            target: CreateTarget::Anytime,
            after: None,
        },
    );
    let mut ids = vec![a.id.clone(), b];
    ids.extend(pasted.change().ids.clone());
    assert_eq!(ids.len(), 4);
    for id in &ids {
        assert_eq!(core.item(id).unwrap().repeat, None, "{id}");
    }
    assert_eq!(core.repeat_templates().unwrap().len(), 1);
    let err = core
        .execute(Command::QuickEntry(EntryInput {
            title: "x".into(),
            list: Some("月度复盘".into()),
            ..EntryInput::default()
        }))
        .unwrap_err();
    assert_eq!(
        err.code().as_str(),
        "not_found",
        "a template project is not a target by name"
    );
}

/// L2：领域改名、删除领域也能从外部入口（URL、CLI）做；和 add 一样要先打开「允许外部添加」。
/// `area` 是领域 ID 或不分大小写的完整名称；结果是 `changed`，带领域 ID。
#[test]
fn areas_can_be_renamed_and_deleted_from_a_url() {
    use errand_core::quick_entry::UrlOutcome;
    let (core, _) = core();
    let a = run(
        &core,
        Command::CreateArea {
            title: "工作".into(),
        },
    )
    .created_id()
    .unwrap();
    let err = core
        .open_url("errand://rename-area?area=%E5%B7%A5%E4%BD%9C&title=Teaching")
        .unwrap_err();
    assert_eq!(err.code().as_str(), "external_add_disabled");
    core.set_external_add_allowed(true).unwrap();
    assert_eq!(
        core.open_url("errand://rename-area?area=%E5%B7%A5%E4%BD%9C&title=Teaching")
            .unwrap(),
        UrlOutcome::Changed { id: a.clone() }
    );
    assert_eq!(core.sidebar().unwrap().areas[0].title, "Teaching");
    for (url, code) in [
        ("errand://rename-area?area=teaching", "invalid_argument"),
        ("errand://rename-area?title=x", "invalid_argument"),
        ("errand://rename-area?area=nowhere&title=x", "not_found"),
        ("errand://delete-area?area=nowhere", "not_found"),
        (
            "errand://delete-area?area=teaching&title=x",
            "invalid_argument",
        ),
    ] {
        assert_eq!(
            core.open_url(url).unwrap_err().code().as_str(),
            code,
            "{url}"
        );
    }
    assert_eq!(
        core.open_url(&format!("errand://delete-area?area={a}"))
            .unwrap(),
        UrlOutcome::Changed { id: a }
    );
    assert!(core.sidebar().unwrap().areas.is_empty());
    assert_eq!(core.history().undo_label(), Some("area.delete"));
}

/// N6：侧边栏的拖动排序也能从外部入口做（URL、CLI），和 rename-area 一样要先打开「允许外部添加」。
/// `reorder-area?area=…&after=…&before=…`；`reorder-project?project=…&area=…&after=…&before=…`：
/// 领域、项目都可以是 ID 或完整名称；`area` 省略时留在原来的领域，`area=`（空）是不属于领域。
#[test]
fn areas_and_projects_can_be_reordered_from_a_url() {
    let (core, _) = core();
    let work = area(&core, "工作");
    let home = area(&core, "家");
    let report = project(&core, "周报");
    let reno = project(&core, "装修");
    let err = core
        .open_url("errand://reorder-area?area=%E5%AE%B6&before=%E5%B7%A5%E4%BD%9C")
        .unwrap_err();
    assert_eq!(err.code().as_str(), "external_add_disabled");
    core.set_external_add_allowed(true).unwrap();
    assert_eq!(
        core.open_url("errand://reorder-area?area=%E5%AE%B6&before=%E5%B7%A5%E4%BD%9C")
            .unwrap(),
        UrlOutcome::Changed { id: home.clone() }
    );
    let titles: Vec<String> = core
        .sidebar()
        .unwrap()
        .areas
        .into_iter()
        .map(|a| a.title)
        .collect();
    assert_eq!(titles, vec!["家", "工作"]);
    assert_eq!(core.history().undo_label(), Some("area.reorder"));

    let url = format!("errand://reorder-project?project={reno}&area={work}");
    assert_eq!(
        core.open_url(&url).unwrap(),
        UrlOutcome::Changed { id: reno.clone() }
    );
    let url =
        format!("errand://reorder-project?project=%E5%91%A8%E6%8A%A5&area={work}&before={reno}");
    core.open_url(&url).unwrap();
    let in_work: Vec<String> = core
        .sidebar()
        .unwrap()
        .projects
        .into_iter()
        .filter(|p| p.area_id.as_deref() == Some(work.as_str()))
        .map(|p| p.id)
        .collect();
    assert_eq!(in_work, vec![report.clone(), reno.clone()]);
    // 不带 area：留在原来的领域；area 为空：拿出领域。
    core.open_url(&format!(
        "errand://reorder-project?project={report}&after={reno}"
    ))
    .unwrap();
    assert_eq!(row(&core, &report).area_id.as_deref(), Some(work.as_str()));
    core.open_url(&format!("errand://reorder-project?project={reno}&area="))
        .unwrap();
    assert_eq!(row(&core, &reno).area_id, None);
    assert_eq!(core.history().undo_label(), Some("project.reorder"));
    for (url, code) in [
        ("errand://reorder-area", "invalid_argument"),
        ("errand://reorder-area?area=nowhere", "not_found"),
        (
            "errand://reorder-area?area=%E5%AE%B6&title=x",
            "invalid_argument",
        ),
        ("errand://reorder-project?area=x", "invalid_argument"),
        ("errand://reorder-project?project=nowhere", "not_found"),
    ] {
        assert_eq!(
            core.open_url(url).unwrap_err().code().as_str(),
            code,
            "{url}"
        );
    }
}

/// N12：`convert-todo?id=…`（`errand todo convert`）。和别的写入口一样要先打开「允许外部添加」；
/// 只认 ID（任务没有唯一的名字）。
#[test]
fn a_todo_can_be_converted_to_a_project_from_a_url() {
    let (core, _) = core();
    let t = anytime(&core, "换护照");
    let url = format!("errand://convert-todo?id={t}");
    assert_eq!(
        core.open_url(&url).unwrap_err().code().as_str(),
        "external_add_disabled"
    );
    assert_eq!(row(&core, &t).kind, "todo");
    core.set_external_add_allowed(true).unwrap();
    assert_eq!(
        core.open_url(&url).unwrap(),
        UrlOutcome::Changed { id: t.clone() }
    );
    assert_eq!(row(&core, &t).kind, "project");
    assert_eq!(core.history().undo_label(), Some("todo.convert"));
    for (url, code) in [
        ("errand://convert-todo".to_string(), "invalid_argument"),
        ("errand://convert-todo?id=nope".to_string(), "not_found"),
        (format!("errand://convert-todo?id={t}"), "invalid_argument"),
        (
            format!("errand://convert-todo?id={t}&title=x"),
            "invalid_argument",
        ),
    ] {
        assert_eq!(
            core.open_url(&url).unwrap_err().code().as_str(),
            code,
            "{url}"
        );
    }
}

/// N19：Things 的 Quick Entry 里能设 When（带提醒）、标签（含新建的）、清单和截止日；保存是一个命令、一次撤销。
#[test]
fn quick_entry_takes_every_field_in_one_undo_step() {
    let (core, _) = core();
    let errand = run(
        &core,
        Command::CreateTag {
            title: "跑腿".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    let id = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "买礼物 明天".into(),
            notes: "给小李".into(),
            when: Some("fri 8pm".into()),
            deadline: Some("2026-12-31".into()),
            parse_title: true,
            tags: vec![errand.clone()],
            new_tags: vec!["节日".into()],
            checklist: vec!["选卡片".into(), "  ".into(), "包装".into()],
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    let row = core.item(&id).unwrap();
    // 明确选的 When 赢：标题里的「明天」按原文保留，不再识别。
    assert_eq!(row.title, "买礼物 明天");
    assert_eq!(row.notes, "给小李");
    assert_eq!(row.when, dated("2026-12-25"));
    assert_eq!(row.reminder_time.as_deref(), Some("20:00"));
    assert_eq!(row.deadline.as_deref(), Some("2026-12-31"));
    let tags = core.tags().unwrap();
    let festival = tags
        .iter()
        .find(|t| t.title == "节日")
        .expect("new tag created");
    assert_eq!(row.tag_ids, vec![errand.clone(), festival.id.clone()]);
    let checklist: Vec<String> = core
        .checklist(&id)
        .unwrap()
        .into_iter()
        .map(|c| c.title)
        .collect();
    assert_eq!(checklist, ["选卡片", "包装"]);

    // 一次撤销：任务、清单和新建的标签一起没了。
    undo(&core);
    assert!(core.item(&id).is_err());
    assert!(core.tags().unwrap().iter().all(|t| t.title != "节日"));
    assert_eq!(core.tags().unwrap().len(), 1);
}

/// 新建的标签和已有的同名（不分大小写）时用已有的那个，不报错、不重复建。
#[test]
fn quick_entry_new_tags_reuse_an_existing_name() {
    let (core, _) = core();
    let home = run(
        &core,
        Command::CreateTag {
            title: "Home".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    let id = run(
        &core,
        Command::QuickEntry(EntryInput {
            title: "修灯".into(),
            new_tags: vec!["home".into(), "Home".into()],
            ..EntryInput::default()
        }),
    )
    .created_id()
    .unwrap();
    assert_eq!(core.item(&id).unwrap().tag_ids, vec![home]);
    assert_eq!(core.tags().unwrap().len(), 1);
}

/// 不合法的字段（截止日不是日子）：什么都不写，新标签也不建。
#[test]
fn quick_entry_with_a_bad_field_writes_nothing() {
    let (core, _) = core();
    let err = core
        .execute(Command::QuickEntry(EntryInput {
            title: "x".into(),
            new_tags: vec!["新".into()],
            checklist: vec!["一".into()],
            deadline: Some("someday".into()),
            ..EntryInput::default()
        }))
        .unwrap_err();
    assert_eq!(err.code().as_str(), "invalid_argument");
    assert!(core.tags().unwrap().is_empty());
    assert_eq!(core.query(View::Inbox).unwrap().len(), 0);
}
