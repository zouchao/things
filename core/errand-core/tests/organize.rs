//! C3 组织：清单（T15、T26 后半句）、标签（T16、UX09）、分组标题（T07、design.md §4.9）、
//! 关闭项目时的剩余子项（requirements.md §2.3 末尾）、清空垃圾箱（T21）、隐藏以后的项（T26d）。

mod support;

use errand_core::{
    checklist_lines_from_paste, Command, CoreError, CreateTarget, ErrorCode, Expected, ItemKind,
    ItemStatus, ListKey, ListQuery, PageKey, PasteTarget, Remaining, SearchHitKind, SectionKind,
    View, ViewKey, WhenInput,
};
use support::*;

fn checklist_titles(core: &errand_core::Core, item: &str) -> Vec<(String, bool)> {
    core.checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| (c.title, c.done))
        .collect()
}

fn add_checklist(core: &errand_core::Core, item: &str, titles: &[&str]) -> Vec<String> {
    run(
        core,
        Command::AddChecklist {
            item: item.into(),
            after: None,
            titles: titles.iter().map(|s| s.to_string()).collect(),
        },
    );
    core.checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| c.id)
        .collect()
}

// MARK: 清单（T15）

#[test]
fn checklist_add_toggle_edit_delete_and_row_shows_done_of_total() {
    let (core, _) = core();
    let t = anytime(&core, "打包");
    let ids = add_checklist(&core, &t, &["衣服", "电脑", "充电器", "护照", "雨伞"]);
    assert_eq!(ids.len(), 5);
    let r = row(&core, &t);
    assert_eq!((r.checklist_done, r.checklist_total), (0, 5));

    run(&core, Command::ToggleChecklist { id: ids[1].clone() });
    run(&core, Command::ToggleChecklist { id: ids[3].clone() });
    let r = row(&core, &t);
    assert_eq!(
        (r.checklist_done, r.checklist_total),
        (2, 5),
        "row shows 2/5"
    );

    run(
        &core,
        Command::EditChecklist {
            id: ids[0].clone(),
            title: "冬衣".into(),
        },
    );
    run(&core, Command::DeleteChecklist { id: ids[4].clone() });
    assert_eq!(
        checklist_titles(&core, &t),
        vec![
            ("冬衣".to_string(), false),
            ("电脑".to_string(), true),
            ("充电器".to_string(), false),
            ("护照".to_string(), true),
        ]
    );
    let r = row(&core, &t);
    assert_eq!((r.checklist_done, r.checklist_total), (2, 4));

    // 视图里的行也带计数：任务行显示「2/4」不需要另查。
    let in_view = core
        .view(&ViewKey::System(View::Anytime))
        .unwrap()
        .rows()
        .find(|x| x.id == t)
        .cloned()
        .unwrap();
    assert_eq!((in_view.checklist_done, in_view.checklist_total), (2, 4));
}

#[test]
fn checklist_insert_after_and_reorder_with_neighbours() {
    let (core, _) = core();
    let t = anytime(&core, "t");
    let ids = add_checklist(&core, &t, &["a", "b", "c"]);
    run(
        &core,
        Command::AddChecklist {
            item: t.clone(),
            after: Some(ids[0].clone()),
            titles: vec!["a2".into()],
        },
    );
    let names = |core: &errand_core::Core| -> Vec<String> {
        checklist_titles(core, &t)
            .into_iter()
            .map(|x| x.0)
            .collect()
    };
    assert_eq!(names(&core), ["a", "a2", "b", "c"]);
    // c 放到 a 和 a2 之间。
    run(
        &core,
        Command::ReorderChecklist {
            id: ids[2].clone(),
            after: Some(ids[0].clone()),
            before: None,
        },
    );
    assert_eq!(names(&core), ["a", "c", "a2", "b"]);
    run(
        &core,
        Command::ReorderChecklist {
            id: ids[0].clone(),
            after: None,
            before: None,
        },
    );
    assert_eq!(
        names(&core),
        ["c", "a2", "b", "a"],
        "no neighbours = to the end"
    );
    let err = core
        .execute(Command::ReorderChecklist {
            id: ids[0].clone(),
            after: Some("gone".into()),
            before: None,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict, "stale neighbour");
}

#[test]
fn completing_the_task_does_not_force_its_checklist() {
    let (core, _) = core();
    let t = anytime(&core, "t");
    add_checklist(&core, &t, &["a", "b"]);
    complete(&core, &[&t]);
    assert_eq!(row(&core, &t).status, ItemStatus::Completed);
    assert_eq!(
        checklist_titles(&core, &t),
        vec![("a".to_string(), false), ("b".to_string(), false)]
    );
    // 子项全勾完也不自动完成主任务。
    let u = anytime(&core, "u");
    let ids = add_checklist(&core, &u, &["x"]);
    run(&core, Command::ToggleChecklist { id: ids[0].clone() });
    assert_eq!(row(&core, &u).status, ItemStatus::Open);
}

#[test]
fn pasting_several_lines_is_one_undo_step_and_one_notification() {
    let (core, _) = core();
    let t = anytime(&core, "t");
    let seen = record(&core);
    let lines = checklist_lines_from_paste("- 牛奶\n- 鸡蛋\n* 面包\n", PasteTarget::Notes).unwrap();
    run(
        &core,
        Command::AddChecklist {
            item: t.clone(),
            after: None,
            titles: lines,
        },
    );
    assert_eq!(checklist_titles(&core, &t).len(), 3);
    assert_eq!(row(&core, &t).notes, "", "not written into the notes");
    {
        let seen = seen.lock().unwrap();
        assert_eq!(seen.len(), 1);
        assert_eq!(seen[0].ids, vec![t.clone()], "the task row refreshes");
        assert!(seen[0].views.contains(&View::Anytime));
    }
    assert_eq!(core.history().undo_label(), Some("checklist.add"));
    undo(&core);
    assert!(
        core.checklist(&t).unwrap().is_empty(),
        "one undo removes all"
    );
    assert_eq!(row(&core, &t).checklist_total, 0);
}

#[test]
fn blank_checklist_lines_are_skipped_and_all_blank_is_no_change() {
    let (core, _) = core();
    let t = anytime(&core, "t");
    let outcome = run(
        &core,
        Command::AddChecklist {
            item: t.clone(),
            after: None,
            titles: vec!["  ".into(), "".into()],
        },
    );
    assert!(outcome.unchanged());
    add_checklist(&core, &t, &["a", " ", "b"]);
    assert_eq!(checklist_titles(&core, &t).len(), 2);
}

#[test]
fn paste_parser_follows_ui_design_5_19() {
    // 清单里粘贴多行：每行一个，带不带符号都行，符号去掉。
    assert_eq!(
        checklist_lines_from_paste(
            "买菜\n  2. 做饭\n\n[ ] 洗碗\n• 擦桌子",
            PasteTarget::Checklist
        ),
        Some(vec![
            "买菜".to_string(),
            "做饭".to_string(),
            "洗碗".to_string(),
            "擦桌子".to_string()
        ])
    );
    // 单行粘贴到清单不需要拆分。
    assert_eq!(
        checklist_lines_from_paste("一行", PasteTarget::Checklist),
        None
    );
    // 备注：带符号的多行才转换；`[x]`、`1)` 也算列表符号。
    assert_eq!(
        checklist_lines_from_paste("1. 甲\n2) 乙\n- [x] 丙", PasteTarget::Notes),
        Some(vec!["甲".to_string(), "乙".to_string(), "丙".to_string()])
    );
    // 不带符号的多行保持原样；混着普通行也保持原样。
    assert_eq!(
        checklist_lines_from_paste("第一段\n第二段", PasteTarget::Notes),
        None
    );
    assert_eq!(
        checklist_lines_from_paste("说明：\n- 甲\n- 乙", PasteTarget::Notes),
        None
    );
    assert_eq!(
        checklist_lines_from_paste("- 只有一行", PasteTarget::Notes),
        None
    );
    // `-5 度` 不是列表符号（符号后必须有空白）。
    assert_eq!(
        checklist_lines_from_paste("-5 度\n-3 度", PasteTarget::Notes),
        None
    );
}

#[test]
fn checklist_is_searchable_and_follows_edits() {
    let (core, _) = core();
    let t = anytime(&core, "出差");
    let ids = add_checklist(&core, &t, &["订酒店"]);
    let full = |q: &str| -> Vec<String> {
        core.search(q, errand_core::SearchScope::Full)
            .unwrap()
            .into_iter()
            .map(|h| h.id)
            .collect()
    };
    assert_eq!(full("酒店"), vec![t.clone()]);
    run(
        &core,
        Command::EditChecklist {
            id: ids[0].clone(),
            title: "订机票".into(),
        },
    );
    assert!(full("酒店").is_empty());
    assert_eq!(full("机票"), vec![t.clone()]);
    run(&core, Command::DeleteChecklist { id: ids[0].clone() });
    assert!(
        full("机票").is_empty(),
        "deleted checklist leaves the index"
    );
    undo(&core);
    assert_eq!(full("机票"), vec![t.clone()], "undo re-indexes");
}

#[test]
fn checklist_on_missing_or_deleted_rows_is_not_found() {
    let (core, _) = core();
    let err = core
        .execute(Command::AddChecklist {
            item: "nope".into(),
            after: None,
            titles: vec!["x".into()],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    let t = anytime(&core, "t");
    let ids = add_checklist(&core, &t, &["x"]);
    run(&core, Command::DeleteChecklist { id: ids[0].clone() });
    let err = core
        .execute(Command::ToggleChecklist { id: ids[0].clone() })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
}

// MARK: 标签（T16）

fn tag(core: &errand_core::Core, title: &str, parent: Option<&str>) -> String {
    run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: parent.map(Into::into),
        },
    )
    .created_id()
    .unwrap()
}

fn set_tags(core: &errand_core::Core, list: &[&String], add: &[&String], remove: &[&String]) {
    run(
        core,
        Command::SetTags {
            ids: ids(list),
            add: ids(add),
            remove: ids(remove),
        },
    );
}

#[test]
fn tags_nest_one_level_and_names_are_unique() {
    let (core, _) = core();
    let work = tag(&core, "工作", None);
    let mail = tag(&core, "邮件", Some(&work));
    let err = core
        .execute(Command::CreateTag {
            title: "太深".into(),
            parent: Some(mail.clone()),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument, "only one level");
    let err = core
        .execute(Command::CreateTag {
            title: "工作".into(),
            parent: None,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument, "unique live name");
    let err = core
        .execute(Command::SetTagParent {
            id: work.clone(),
            parent: Some(tag(&core, "家", None)),
        })
        .unwrap_err();
    assert_eq!(
        err.code(),
        ErrorCode::InvalidArgument,
        "a tag with children cannot become a child"
    );
    let tags = core.tags().unwrap();
    let names: Vec<(&str, Option<&str>)> = tags
        .iter()
        .map(|t| (t.title.as_str(), t.parent_id.as_deref()))
        .collect();
    assert_eq!(
        names,
        vec![("工作", None), ("邮件", Some(work.as_str())), ("家", None)],
        "children listed under their parent"
    );

    // 删除父标签连同子标签；同名可以再建。
    run(&core, Command::DeleteTag { id: work.clone() });
    assert_eq!(core.tags().unwrap().len(), 1);
    tag(&core, "工作", None);
    undo(&core);
    undo(&core);
    assert_eq!(core.tags().unwrap().len(), 3, "undo brings both back");
}

#[test]
fn tag_shortcuts_are_single_characters_and_unique() {
    let (core, _) = core();
    let a = tag(&core, "A", None);
    let b = tag(&core, "B", None);
    run(
        &core,
        Command::SetTagShortcut {
            id: a.clone(),
            shortcut: Some("W".into()),
        },
    );
    assert_eq!(core.tags().unwrap()[0].shortcut.as_deref(), Some("w"));
    for bad in ["w", "ab", ""] {
        let err = core
            .execute(Command::SetTagShortcut {
                id: b.clone(),
                shortcut: Some(bad.into()),
            })
            .unwrap_err();
        assert_eq!(err.code(), ErrorCode::InvalidArgument, "{bad:?}");
    }
    run(
        &core,
        Command::SetTagShortcut {
            id: a.clone(),
            shortcut: None,
        },
    );
    assert_eq!(core.tags().unwrap()[0].shortcut, None);
}

/// UX09：A 有标签甲、B 没有，日期不同；多选添加标签乙。
#[test]
fn ux09_batch_add_tag_mixed_state_untouched_fields_and_rollback() {
    let (core, _) = core();
    let jia = tag(&core, "甲", None);
    let yi = tag(&core, "乙", None);
    let a = anytime(&core, "A");
    let b = anytime(&core, "B");
    on(&core, &[&a], "2026-12-20");
    on(&core, &[&b], "2026-12-28");
    set_tags(&core, &[&a], &[&jia], &[]);

    let states = core.tag_states(&ids(&[&a, &b])).unwrap();
    assert_eq!(states.len(), 1);
    assert_eq!(states[0].tag_id, jia);
    assert!(states[0].mixed, "甲 shows as mixed");

    let before_a = row(&core, &a);
    let before_b = row(&core, &b);
    set_tags(&core, &[&a, &b], &[&yi], &[]);
    let after_a = row(&core, &a);
    let after_b = row(&core, &b);
    assert_eq!(after_a.tag_ids, vec![jia.clone(), yi.clone()], "甲 kept");
    assert_eq!(after_b.tag_ids, vec![yi.clone()]);
    assert_eq!(after_a.when, before_a.when, "dates unchanged");
    assert_eq!(after_b.when, before_b.when);
    let states = core.tag_states(&ids(&[&a, &b])).unwrap();
    let yi_state = states.iter().find(|s| s.tag_id == yi).unwrap();
    assert!(!yi_state.mixed);
    assert_eq!(core.history().undo_label(), Some("tags.edit"));

    // 任一写入失败整组回滚：第二项不存在。
    let err = core
        .execute(Command::SetTags {
            ids: vec![a.clone(), "gone".into()],
            add: vec![],
            remove: vec![jia.clone()],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    assert_eq!(row(&core, &a).tag_ids, vec![jia.clone(), yi.clone()]);
    // 不存在的标签同样整组失败。
    let err = core
        .execute(Command::SetTags {
            ids: ids(&[&a, &b]),
            add: vec!["no-such-tag".into()],
            remove: vec![],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);

    // 一次撤销整组回退。
    undo(&core);
    assert_eq!(row(&core, &a).tag_ids, vec![jia.clone()]);
    assert!(row(&core, &b).tag_ids.is_empty());
}

#[test]
fn toggle_tag_adds_to_all_unless_all_have_it() {
    let (core, _) = core();
    let t = tag(&core, "急", None);
    let a = anytime(&core, "A");
    let b = anytime(&core, "B");
    set_tags(&core, &[&a], &[&t], &[]);
    run(
        &core,
        Command::ToggleTag {
            ids: ids(&[&a, &b]),
            tag: t.clone(),
        },
    );
    assert_eq!(row(&core, &b).tag_ids, vec![t.clone()]);
    assert_eq!(row(&core, &a).tag_ids, vec![t.clone()]);
    run(
        &core,
        Command::ToggleTag {
            ids: ids(&[&a, &b]),
            tag: t.clone(),
        },
    );
    assert!(row(&core, &a).tag_ids.is_empty() && row(&core, &b).tag_ids.is_empty());
    // 去掉后再加回：同一行复用，不撞主键。
    set_tags(&core, &[&a], &[&t], &[]);
    assert_eq!(row(&core, &a).tag_ids, vec![t.clone()]);
}

#[test]
fn projects_take_tags_and_list_filter_by_tag_includes_child_tags() {
    let (core, _) = core();
    let work = tag(&core, "工作", None);
    let mail = tag(&core, "邮件", Some(&work));
    let home = tag(&core, "家", None);
    let p = project(&core, "季度计划");
    let a = new_in(&core, "写周报", CreateTarget::Project(p.clone()));
    let b = new_in(&core, "回邮件", CreateTarget::Project(p.clone()));
    let c = new_in(&core, "修水管", CreateTarget::Project(p.clone()));
    set_tags(&core, &[&p], &[&work], &[]);
    set_tags(&core, &[&a], &[&work], &[]);
    set_tags(&core, &[&b], &[&mail], &[]);
    set_tags(&core, &[&c], &[&home], &[]);
    assert_eq!(row(&core, &p).tag_ids, vec![work.clone()], "projects too");

    let key = PageKey::View(ViewKey::List(ListKey::Project(p.clone())));
    let all = core
        .list_page(&ListQuery {
            key: key.clone(),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    assert_eq!(all.tags, vec![work.clone(), mail.clone(), home.clone()]);
    let page = core
        .list_page(&ListQuery {
            key: key.clone(),
            tags: vec![work.clone()],
            hide_later: false,
        })
        .unwrap();
    let got: Vec<String> = page.rows().map(|r| r.id.clone()).collect();
    // K4：项目里的任务都继承项目的「工作」（Things），所以 c 也在。
    assert_eq!(
        got,
        vec![a.clone(), b.clone(), c.clone()],
        "work includes its child mail, and c inherits work from the project"
    );
    let page = core
        .list_page(&ListQuery {
            key,
            tags: vec![mail.clone()],
            hide_later: false,
        })
        .unwrap();
    assert_eq!(
        page.rows().map(|r| r.id.clone()).collect::<Vec<_>>(),
        vec![b.clone()]
    );

    // 全应用标签视图（快速查找的标签结果）：活动的项，不含垃圾箱和日志。
    delete(&core, &[&c]);
    let tagged = core
        .list_page(&ListQuery {
            key: PageKey::Tag(work.clone()),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    let mut got: Vec<String> = tagged.rows().map(|r| r.id.clone()).collect();
    got.sort();
    let mut want = vec![p.clone(), a.clone(), b.clone()];
    want.sort();
    assert_eq!(got, want);
    let home_page = core
        .list_page(&ListQuery {
            key: PageKey::Tag(home.clone()),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    assert_eq!(home_page.rows().count(), 0, "trashed is not listed");
}

#[test]
fn deleting_a_tag_removes_it_from_items_and_search() {
    let (core, _) = core();
    let t = tag(&core, "深度工作", None);
    let a = anytime(&core, "写方案");
    set_tags(&core, &[&a], &[&t], &[]);
    let full = |q: &str| -> Vec<(String, String)> {
        core.search(q, errand_core::SearchScope::Full)
            .unwrap()
            .into_iter()
            .map(|h| (h.kind.as_str().to_owned(), h.id))
            .collect()
    };
    assert_eq!(
        full("深度工作"),
        vec![
            ("tag".to_string(), t.clone()),
            ("todo".to_string(), a.clone())
        ],
        "the tag itself and the task tagged with it"
    );
    let seen = record(&core);
    run(&core, Command::DeleteTag { id: t.clone() });
    assert!(row(&core, &a).tag_ids.is_empty());
    assert!(full("深度工作").is_empty());
    assert_eq!(
        seen.lock().unwrap()[0].ids,
        vec![a.clone()],
        "tagged rows refresh"
    );
    undo(&core);
    assert_eq!(row(&core, &a).tag_ids, vec![t.clone()]);
    assert_eq!(full("深度工作").len(), 2);
    run(
        &core,
        Command::RenameTag {
            id: t.clone(),
            title: "专注".into(),
        },
    );
    assert_eq!(full("专注").len(), 2, "rename re-indexes tagged items");
    assert!(full("深度工作").is_empty());
}

// MARK: 分组标题（T07、design.md §4.9）

fn project_sections(core: &errand_core::Core, p: &str) -> Vec<(String, Vec<String>)> {
    core.view(&ViewKey::List(ListKey::Project(p.into())))
        .unwrap()
        .sections
        .into_iter()
        .map(|s| {
            let name = match s.kind {
                SectionKind::Plain => String::new(),
                SectionKind::Heading { title, .. } => title,
                other => format!("{other:?}"),
            };
            (name, s.rows.into_iter().map(|r| r.title).collect())
        })
        .collect()
}

fn sort_orders(core: &errand_core::Core, ids: &[&String]) -> Vec<i64> {
    ids.iter().map(|id| row(core, id).version).collect()
}

#[test]
fn moving_a_heading_moves_its_tasks_and_only_writes_the_heading() {
    let (core, _) = core();
    let p = project(&core, "p");
    let h1 = heading(&core, &p, "一");
    let h2 = heading(&core, &p, "二");
    let h3 = heading(&core, &p, "三");
    let a = new_in(&core, "a", CreateTarget::Heading(h1.clone()));
    let b = new_in(&core, "b", CreateTarget::Heading(h1.clone()));
    let c = new_in(&core, "c", CreateTarget::Heading(h3.clone()));
    let task_versions = sort_orders(&core, &[&a, &b, &c]);
    let heading_version = |id: &str| {
        core.headings(&p)
            .unwrap()
            .into_iter()
            .find(|h| h.id == id)
            .unwrap()
            .version
    };
    let v1 = heading_version(&h1);

    let seen = record(&core);
    run(
        &core,
        Command::ReorderHeading {
            id: h1.clone(),
            after: Some(h3.clone()),
            before: None,
        },
    );
    assert_eq!(
        project_sections(&core, &p),
        vec![
            (String::new(), vec![]),
            ("二".to_string(), vec![]),
            ("三".to_string(), vec!["c".to_string()]),
            ("一".to_string(), vec!["a".to_string(), "b".to_string()]),
        ]
    );
    assert_eq!(
        sort_orders(&core, &[&a, &b, &c]),
        task_versions,
        "tasks are not written (UI20: order inside the group unchanged)"
    );
    assert_eq!(heading_version(&h1), v1 + 1, "heading version bumps");
    let change = seen.lock().unwrap()[0].clone();
    assert!(change.lists.contains(&ListKey::Project(p.clone())));
    assert_eq!(core.history().undo_label(), Some("heading.reorder"));
    undo(&core);
    let order: Vec<String> = project_sections(&core, &p)
        .into_iter()
        .map(|s| s.0)
        .collect();
    assert_eq!(order, ["", "一", "二", "三"]);

    // 邻居过期：冲突。
    let err = core
        .execute(Command::ReorderHeading {
            id: h1.clone(),
            after: Some(h3.clone()),
            before: Some(h2.clone()),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::Conflict);
}

#[test]
fn heading_rename_checks_its_expected_version() {
    let (core, _) = core();
    let p = project(&core, "p");
    let h = heading(&core, &p, "旧名");
    let v = core.headings(&p).unwrap()[0].version;
    run(
        &core,
        Command::RenameHeading {
            id: h.clone(),
            title: "新名".into(),
        },
    );
    assert_eq!(core.headings(&p).unwrap()[0].title, "新名");
    // 另一个窗口拿着旧版本改名：冲突，不覆盖。
    let err = core
        .execute_expecting(
            Command::RenameHeading {
                id: h.clone(),
                title: "别处的名".into(),
            },
            &[Expected {
                id: h.clone(),
                version: v,
            }],
        )
        .unwrap_err();
    assert!(matches!(err, CoreError::VersionConflict { .. }));
    assert_eq!(core.headings(&p).unwrap()[0].title, "新名");
    let err = core
        .execute(Command::RenameHeading {
            id: h.clone(),
            title: "  ".into(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    assert_eq!(
        core.search("新名", errand_core::SearchScope::QuickFind)
            .unwrap()
            .into_iter()
            .map(|h| h.kind)
            .collect::<Vec<_>>(),
        vec![SearchHitKind::Heading]
    );
}

#[test]
fn archiving_a_heading_hides_it_and_restoring_brings_it_back() {
    let (core, _) = core();
    let p = project(&core, "p");
    let h = heading(&core, &p, "已办");
    let a = new_in(&core, "a", CreateTarget::Heading(h.clone()));
    let b = new_in(&core, "b", CreateTarget::Heading(h.clone()));
    complete(&core, &[&a]);
    cancel(&core, &[&b]);
    let info = core.headings(&p).unwrap();
    assert_eq!(
        (info[0].open, info[0].total, info[0].archived),
        (0, 2, false)
    );

    run(
        &core,
        Command::ArchiveHeading {
            id: h.clone(),
            remaining: None,
        },
    );
    assert_eq!(project_sections(&core, &p), vec![(String::new(), vec![])]);
    let info = core.headings(&p).unwrap();
    assert!(
        info[0].archived,
        "listed under archived headings with its count"
    );
    assert_eq!(info[0].total, 2);
    // 展开「已归档的分组」时再加载它的任务。
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Heading(h.clone()))),
        vec!["a", "b"]
    );
    assert!(core
        .search("已办", errand_core::SearchScope::QuickFind)
        .unwrap()
        .is_empty());

    run(&core, Command::RestoreHeading { id: h.clone() });
    assert_eq!(project_sections(&core, &p).len(), 2);
    assert!(!core.headings(&p).unwrap()[0].archived);
}

#[test]
fn archiving_a_heading_with_open_tasks_asks_like_closing_a_project() {
    let (core, _) = core();
    let p = project(&core, "p");
    let h = heading(&core, &p, "h");
    let a = new_in(&core, "a", CreateTarget::Heading(h.clone()));
    set_when(&core, &[&a], WhenInput::Today);
    let err = core
        .execute(Command::ArchiveHeading {
            id: h.clone(),
            remaining: None,
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    assert!(core.headings(&p).unwrap()[0].open == 1, "nothing written");
    let seen = record(&core);
    run(
        &core,
        Command::ArchiveHeading {
            id: h.clone(),
            remaining: Some(Remaining::CompleteAll),
        },
    );
    assert_eq!(row(&core, &a).status, ItemStatus::Completed);
    assert!(core.headings(&p).unwrap()[0].archived);
    assert!(
        seen.lock().unwrap()[0].views.contains(&View::Today),
        "left today"
    );
    undo(&core);
    assert_eq!(row(&core, &a).status, ItemStatus::Open);
    assert!(!core.headings(&p).unwrap()[0].archived, "one undo group");
}

#[test]
fn converting_a_heading_to_a_project_in_one_transaction() {
    let (core, _) = core();
    let area_id = area(&core, "工作");
    let p = run(
        &core,
        Command::CreateProject {
            title: "大项目".into(),
            notes: String::new(),
            area: Some(area_id.clone()),
        },
    )
    .created_id()
    .unwrap();
    let h = heading(&core, &p, "第二阶段");
    let keep = new_in(&core, "留下", CreateTarget::Project(p.clone()));
    let a = new_in(&core, "a", CreateTarget::Heading(h.clone()));
    let b = new_in(&core, "b", CreateTarget::Heading(h.clone()));
    let seen = record(&core);
    let new_project = run(&core, Command::ConvertHeading { id: h.clone() })
        .created_id()
        .unwrap();
    let np = row(&core, &new_project);
    assert_eq!(np.kind, ItemKind::Project);
    assert_eq!(np.title, "第二阶段");
    assert_eq!(
        np.area_id.as_deref(),
        Some(area_id.as_str()),
        "keeps the area"
    );
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(new_project.clone()))),
        vec!["a", "b"],
        "tasks keep their order"
    );
    assert_eq!(row(&core, &a).heading_id, None);
    assert!(core.headings(&p).unwrap().is_empty(), "heading removed");
    assert_eq!(
        titles(&core, &ViewKey::List(ListKey::Project(p.clone()))),
        vec!["留下"]
    );
    let _ = keep;
    let change = seen.lock().unwrap()[0].clone();
    assert!(change.lists.contains(&ListKey::Project(p.clone())));
    assert!(change
        .lists
        .contains(&ListKey::Project(new_project.clone())));
    assert_eq!(core.history().undo_label(), Some("heading.convert"));

    undo(&core);
    assert!(
        core.item(&new_project).is_err(),
        "undo removes the new project"
    );
    assert_eq!(row(&core, &b).heading_id.as_deref(), Some(h.as_str()));
    assert_eq!(core.headings(&p).unwrap().len(), 1);
}

// MARK: 关闭项目时的剩余子项（requirements.md §2.3 末尾）

fn close(
    core: &errand_core::Core,
    list: &[&String],
    status: ItemStatus,
    remaining: Option<Remaining>,
) -> Result<errand_core::Outcome, CoreError> {
    core.execute(Command::Close {
        ids: ids(list),
        status,
        remaining,
    })
}

#[test]
fn closing_a_project_reports_open_children_and_the_three_choices() {
    // 取消操作：界面查到数量后不发命令，什么都不改。
    let (core, _) = core();
    let p = project(&core, "p");
    let a = new_in(&core, "a", CreateTarget::Project(p.clone()));
    let b = new_in(&core, "b", CreateTarget::Project(p.clone()));
    let done = new_in(&core, "done", CreateTarget::Project(p.clone()));
    complete(&core, &[&done]);
    let rev = core.history();
    assert_eq!(core.open_children(&ids(&[&p])).unwrap(), 2);
    assert_eq!(core.history(), rev, "the query is read-only");

    // 没有选择剩余项怎么处理就关有子项的项目：拒绝、不写入。
    let err = close(&core, &[&p], ItemStatus::Completed, None).unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    assert_eq!(row(&core, &p).status, ItemStatus::Open);

    // 完成全部：同一个撤销组。
    let outcome = close(
        &core,
        &[&p],
        ItemStatus::Completed,
        Some(Remaining::CompleteAll),
    )
    .unwrap();
    assert_eq!(core.history().undo_label(), Some("todo.complete"));
    for id in [&p, &a, &b] {
        assert_eq!(row(&core, id).status, ItemStatus::Completed);
    }
    assert!(outcome.change().ids.contains(&a));
    undo(&core);
    for id in [&p, &a, &b] {
        assert_eq!(row(&core, id).status, ItemStatus::Open, "one undo");
    }
    assert_eq!(row(&core, &done).status, ItemStatus::Completed);

    // 全部标为取消：子项取消，项目按用户的操作完成。
    close(
        &core,
        &[&p],
        ItemStatus::Completed,
        Some(Remaining::CancelAll),
    )
    .unwrap();
    assert_eq!(row(&core, &p).status, ItemStatus::Completed);
    assert_eq!(row(&core, &a).status, ItemStatus::Canceled);
    assert_eq!(row(&core, &b).status, ItemStatus::Canceled);
    assert_eq!(
        row(&core, &done).status,
        ItemStatus::Completed,
        "closed ones untouched"
    );
    undo(&core);

    // 取消项目同样可以带剩余处理。
    close(
        &core,
        &[&p],
        ItemStatus::Canceled,
        Some(Remaining::CancelAll),
    )
    .unwrap();
    assert_eq!(row(&core, &p).status, ItemStatus::Canceled);
    assert_eq!(row(&core, &a).status, ItemStatus::Canceled);
}

#[test]
fn closing_without_open_children_needs_no_choice() {
    let (core, _) = core();
    let p = project(&core, "空项目");
    let t = anytime(&core, "普通任务");
    assert_eq!(core.open_children(&ids(&[&p, &t])).unwrap(), 0);
    close(&core, &[&p, &t], ItemStatus::Completed, None).unwrap();
    assert_eq!(row(&core, &p).status, ItemStatus::Completed);
    assert_eq!(row(&core, &t).status, ItemStatus::Completed);
}

#[test]
fn batch_close_asks_once_with_the_total() {
    let (core, _) = core();
    let p = project(&core, "p");
    let q = project(&core, "q");
    let a = new_in(&core, "a", CreateTarget::Project(p.clone()));
    let b = new_in(&core, "b", CreateTarget::Project(q.clone()));
    let c = new_in(&core, "c", CreateTarget::Project(q.clone()));
    // 子项自己也在选中里：它按用户的操作关闭，不计入「剩余」。
    assert_eq!(core.open_children(&ids(&[&p, &q])).unwrap(), 3);
    assert_eq!(core.open_children(&ids(&[&p, &q, &c])).unwrap(), 2);
    close(
        &core,
        &[&p, &q, &c],
        ItemStatus::Canceled,
        Some(Remaining::CompleteAll),
    )
    .unwrap();
    assert_eq!(
        row(&core, &c).status,
        ItemStatus::Canceled,
        "selected child follows the action"
    );
    assert_eq!(row(&core, &a).status, ItemStatus::Completed);
    assert_eq!(row(&core, &b).status, ItemStatus::Completed);
    assert_eq!(row(&core, &p).status, ItemStatus::Canceled);
    undo(&core);
    for id in [&p, &q, &a, &b, &c] {
        assert_eq!(
            row(&core, id).status,
            ItemStatus::Open,
            "one undo for the batch"
        );
    }
}

#[test]
fn trashed_children_are_not_remaining() {
    let (core, _) = core();
    let p = project(&core, "p");
    let a = new_in(&core, "a", CreateTarget::Project(p.clone()));
    delete(&core, &[&a]);
    assert_eq!(core.open_children(&ids(&[&p])).unwrap(), 0);
}

// MARK: 清空垃圾箱（T21）

#[test]
fn emptying_the_trash_tombstones_everything_in_it_and_spares_the_rest() {
    let (core, _) = core();
    let p = project(&core, "旧项目");
    let h = heading(&core, &p, "h");
    let child = new_in(&core, "子项", CreateTarget::Heading(h.clone()));
    let loose = anytime(&core, "散的");
    let kept = anytime(&core, "留着");
    delete(&core, &[&p, &loose]);
    let preview = core.empty_trash_preview().unwrap();
    assert_eq!((preview.items, preview.headings), (3, 1));
    // 取消确认：界面不发命令，垃圾箱不变。
    assert_eq!(views_of(&core, &loose), vec![View::Trash]);

    let seen = record(&core);
    run(&core, Command::EmptyTrash);
    assert!(core
        .view(&ViewKey::System(View::Trash))
        .unwrap()
        .rows()
        .next()
        .is_none());
    for id in [&p, &child, &loose] {
        assert_eq!(core.item(id).unwrap_err().code(), ErrorCode::NotFound);
    }
    assert_eq!(views_of(&core, &kept), vec![View::Anytime]);
    assert!(seen.lock().unwrap()[0].views.contains(&View::Trash));
    let empty = run(&core, Command::EmptyTrash);
    assert!(empty.unchanged(), "nothing left to empty");
}

// MARK: 彻底删除这几项（N43，Things 的 Delete Items › Delete Immediately）

#[test]
fn deleting_forever_tombstones_only_the_named_items_and_their_subtrees() {
    let (core, _) = core();
    let p = project(&core, "旧项目");
    let h = heading(&core, &p, "h");
    let child = new_in(&core, "子项", CreateTarget::Heading(h.clone()));
    let loose = anytime(&core, "散的");
    let kept = anytime(&core, "留着");
    let seen = record(&core);
    let out = run(
        &core,
        Command::DeleteForever {
            ids: vec![p.clone(), loose.clone()],
        },
    );
    assert_eq!(
        out.change().ids,
        vec![p.clone(), loose.clone(), child.clone()]
    );
    for id in [&p, &child, &loose] {
        assert_eq!(core.item(id).unwrap_err().code(), ErrorCode::NotFound);
    }
    assert_eq!(views_of(&core, &kept), vec![View::Anytime]);
    // 项目里的分组标题也一起打墓碑（和清空垃圾箱一样）：改名已经找不到它。
    assert_eq!(
        core.execute(Command::RenameHeading {
            id: h.clone(),
            title: "新名字".into()
        })
        .unwrap_err()
        .code(),
        ErrorCode::NotFound
    );
    assert!(seen.lock().unwrap()[0].views.contains(&View::Anytime));
}

#[test]
fn deleting_a_heading_forever_takes_the_items_under_it() {
    let (core, _) = core();
    let p = project(&core, "项目");
    let h = heading(&core, &p, "打包");
    let inside = new_in(&core, "订纸箱", CreateTarget::Heading(h.clone()));
    let outside = new_in(&core, "订车", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::DeleteForever {
            ids: vec![h.clone()],
        },
    );
    for id in [&h, &inside] {
        assert_eq!(core.item(id).unwrap_err().code(), ErrorCode::NotFound);
    }
    assert_eq!(core.item(&outside).unwrap().title, "订车");
    assert_eq!(core.headings(&p).unwrap().len(), 0);
}

#[test]
fn deleting_forever_ignores_areas_and_needs_no_confirmation_of_its_own() {
    let (core, _) = core();
    let a = area(&core, "家务");
    let p = run(
        &core,
        Command::CreateProject {
            title: "项目".into(),
            notes: String::new(),
            area: Some(a.clone()),
        },
    )
    .created_id()
    .unwrap();
    // 领域忽略（Things：「Areas are ignored」）：整组只有领域时什么都不改，也不进撤销栈。
    let before = core.history();
    let out = run(
        &core,
        Command::DeleteForever {
            ids: vec![a.clone()],
        },
    );
    assert!(out.unchanged());
    assert_eq!(core.history(), before, "什么都不改的命令不进撤销栈");
    assert_eq!(core.item(&p).unwrap().title, "项目");
    // 领域和任务混在一起：只删任务。
    let t = anytime(&core, "任务");
    run(
        &core,
        Command::DeleteForever {
            ids: vec![a.clone(), t.clone()],
        },
    );
    assert_eq!(core.item(&t).unwrap_err().code(), ErrorCode::NotFound);
    assert_eq!(core.item(&p).unwrap().title, "项目");
}

#[test]
fn deleting_forever_is_one_undo_step_like_emptying_the_trash() {
    let (core, _) = core();
    let a = anytime(&core, "甲");
    let b = inbox_todo(&core, "乙");
    run(
        &core,
        Command::DeleteForever {
            ids: vec![a.clone(), b.clone()],
        },
    );
    assert_eq!(core.history().undo_label(), Some("todo.delete_forever"));
    undo(&core);
    assert_eq!(views_of(&core, &a), vec![View::Anytime]);
    assert_eq!(views_of(&core, &b), vec![View::Inbox]);
    // 清空垃圾箱也是一步撤销：两条命令的撤销行为一致。
    delete(&core, &[&a, &b]);
    run(&core, Command::EmptyTrash);
    assert_eq!(core.history().undo_label(), Some("trash.empty"));
    undo(&core);
    assert_eq!(core.item(&a).unwrap().title, "甲");
    assert_eq!(core.item(&b).unwrap().title, "乙");
}

#[test]
fn deleting_forever_works_on_trashed_items_and_rejects_unknown_ids() {
    let (core, _) = core();
    let t = anytime(&core, "回收的");
    let kept = anytime(&core, "留着");
    delete(&core, &[&t]);
    run(
        &core,
        Command::DeleteForever {
            ids: vec![t.clone()],
        },
    );
    assert!(core
        .view(&ViewKey::System(View::Trash))
        .unwrap()
        .rows()
        .next()
        .is_none());
    assert_eq!(
        core.execute(Command::DeleteForever {
            ids: vec![kept.clone(), "nope".into()]
        })
        .unwrap_err()
        .code(),
        ErrorCode::NotFound
    );
    // 整组回滚：留着的那一项还在。
    assert_eq!(core.item(&kept).unwrap().title, "留着");
}

// MARK: 隐藏以后的项（T26d）

#[test]
fn hide_later_items_in_projects_and_areas_with_a_count() {
    let (core, _) = core();
    let p = project(&core, "p");
    let now = new_in(&core, "现在", CreateTarget::Project(p.clone()));
    let later = new_in(&core, "以后", CreateTarget::Project(p.clone()));
    let someday = new_in(&core, "某天", CreateTarget::Project(p.clone()));
    let today = new_in(&core, "今天", CreateTarget::Project(p.clone()));
    on(&core, &[&later], "2026-12-30");
    set_when(&core, &[&someday], WhenInput::Someday);
    set_when(&core, &[&today], WhenInput::Today);
    let page = |hide: bool| {
        core.list_page(&ListQuery {
            key: PageKey::View(ViewKey::List(ListKey::Project(p.clone()))),
            tags: Vec::new(),
            hide_later: hide,
        })
        .unwrap()
    };
    let shown = page(false);
    assert_eq!(shown.rows().count(), 4);
    assert_eq!(shown.hidden_later, 2, "the count is shown either way");
    let hidden = page(true);
    let got: Vec<String> = hidden.rows().map(|r| r.id.clone()).collect();
    assert_eq!(got, vec![now.clone(), today.clone()]);
    assert_eq!(hidden.hidden_later, 2);

    // 全局偏好，所有项目共用；不进撤销栈。
    assert!(!core.hide_later().unwrap());
    let history = core.history();
    core.set_hide_later(true).unwrap();
    assert!(core.hide_later().unwrap());
    assert_eq!(core.history(), history, "a preference, not an undo step");

    // 系统视图不隐藏。
    let anytime_page = core
        .list_page(&ListQuery {
            key: PageKey::View(ViewKey::System(View::Someday)),
            tags: Vec::new(),
            hide_later: true,
        })
        .unwrap();
    assert_eq!(anytime_page.rows().count(), 1);
    assert_eq!(anytime_page.hidden_later, 0);
}

// MARK: 与 C1、C2 的接缝

fn template_of(core: &errand_core::Core, title: &str) -> String {
    let id = anytime(core, title);
    run(
        core,
        Command::SetRepeat {
            id: id.clone(),
            spec: errand_core::RepeatSpec {
                mode: errand_core::RepeatMode::Schedule,
                rrule: "FREQ=DAILY".into(),
                anchor: None,
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    id
}

/// C1 的 copy_tags 接入点：副本带上模板的标签；撤销设置重复时副本连同标签关系一起撤回。
#[test]
fn repeat_copies_carry_the_templates_tags_and_undo_removes_them() {
    let (core, _) = core();
    let t = tag(&core, "家务", None);
    let id = anytime(&core, "倒垃圾");
    set_tags(&core, &[&id], &[&t], &[]);
    run(
        &core,
        Command::SetRepeat {
            id: id.clone(),
            spec: errand_core::RepeatSpec {
                mode: errand_core::RepeatMode::Schedule,
                rrule: "FREQ=DAILY".into(),
                anchor: None,
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    let rule = core.repeat_rule(&id).unwrap();
    let copies = core.repeat_copies(&rule.id).unwrap();
    assert!(!copies.is_empty());
    for c in &copies {
        assert_eq!(
            c.tag_ids,
            vec![t.clone()],
            "copy {} has the template's tag",
            c.id
        );
    }
    let copy = copies[0].id.clone();
    undo(&core);
    assert!(
        core.item(&copy).is_err(),
        "undo removes the copy and its tag rows"
    );
    assert_eq!(row(&core, &id).tag_ids, vec![t.clone()]);
}

/// C1：模板（及模板项目子树）里的清单不可勾选，返回 invalid_argument、不写入。
#[test]
fn checklist_ticks_are_refused_on_templates_and_template_subtrees() {
    let (core, _) = core();
    let id = anytime(&core, "周检");
    let items = add_checklist(&core, &id, &["看水表"]);
    let id = {
        run(
            &core,
            Command::SetRepeat {
                id: id.clone(),
                spec: errand_core::RepeatSpec {
                    mode: errand_core::RepeatMode::Schedule,
                    rrule: "FREQ=WEEKLY;BYDAY=MO".into(),
                    anchor: None,
                    lead_days: None,
                    reminder_time: None,
                },
            },
        );
        id
    };
    let err = core
        .execute(Command::ToggleChecklist {
            id: items[0].clone(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    assert!(!core.checklist(&id).unwrap()[0].done, "nothing written");
    // 编辑模板的清单（改名、增删）仍可以：它决定未来副本的内容。
    add_checklist(&core, &id, &["关窗"]);

    let p = project(&core, "季度检修");
    let child = new_in(&core, "换灯泡", CreateTarget::Project(p.clone()));
    let child_items = add_checklist(&core, &child, &["买灯泡"]);
    let _ = template_of(&core, "占位");
    run(
        &core,
        Command::SetRepeat {
            id: p.clone(),
            spec: errand_core::RepeatSpec {
                mode: errand_core::RepeatMode::Schedule,
                rrule: "FREQ=MONTHLY;BYMONTHDAY=1".into(),
                anchor: None,
                lead_days: None,
                reminder_time: None,
            },
        },
    );
    let err = core
        .execute(Command::ToggleChecklist {
            id: child_items[0].clone(),
        })
        .unwrap_err();
    assert_eq!(
        err.code(),
        ErrorCode::InvalidArgument,
        "template project subtree"
    );
}

/// C2 的 `errand://add?tags=` 接入点：建任务与打标签是一个命令、一个撤销组；
/// 标签按 ID 或不分大小写的完整名称解析，不存在就整个请求失败、不写入，外部输入不新建标签。
#[test]
fn url_add_with_tags_is_one_command_and_bad_tags_write_nothing() {
    let (core, _) = core();
    core.set_external_add_allowed(true).unwrap();
    let work = tag(&core, "Work", None);
    let urgent = tag(&core, "紧急", None);
    let seen = record(&core);
    let errand_core::quick_entry::UrlOutcome::Created { id } = core
        .open_url(&format!(
            "errand://add?title=%E5%86%99%E5%91%A8%E6%8A%A5&tags=work,{urgent}"
        ))
        .unwrap()
    else {
        panic!()
    };
    assert_eq!(row(&core, &id).tag_ids, vec![work.clone(), urgent.clone()]);
    assert_eq!(seen.lock().unwrap().len(), 1, "one command");
    assert_eq!(core.history().undo_label(), Some("todo.create"));
    undo(&core);
    assert!(
        core.item(&id).is_err(),
        "one undo removes the to-do and its tags"
    );

    let before = core.history();
    for (tags, code) in [
        ("nope", ErrorCode::NotFound),
        ("work,nope", ErrorCode::NotFound),
    ] {
        let err = core
            .open_url(&format!("errand://add?title=x&tags={tags}"))
            .unwrap_err();
        assert_eq!(err.code(), code, "{tags}");
    }
    assert_eq!(core.history(), before, "nothing written");
    assert_eq!(
        core.tags().unwrap().len(),
        2,
        "external input never creates tags"
    );
    assert!(core.query(View::Inbox).unwrap().is_empty());
}

// MARK: 分组标题里新建、拖进分组（G2）

fn heading_titles(core: &errand_core::Core, project: &str) -> Vec<(SectionKind, Vec<String>)> {
    core.view(&ViewKey::List(ListKey::Project(project.into())))
        .unwrap()
        .sections
        .into_iter()
        .map(|s| (s.kind, s.rows.into_iter().map(|r| r.title).collect()))
        .collect()
}

#[test]
fn dragging_a_loose_project_todo_into_a_heading_moves_it_there_in_one_undo_step() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "打包");
    let empty = heading(&core, &p, "清洁");
    let loose = new_in(&core, "零散", CreateTarget::Project(p.clone()));
    let boxed = new_in(&core, "装箱", CreateTarget::Heading(h.clone()));
    run(
        &core,
        Command::Reorder {
            ids: vec![loose.clone()],
            list: errand_core::OrderList::Heading(h.clone()),
            after: None,
            before: Some(boxed.clone()),
        },
    );
    assert_eq!(row(&core, &loose).heading_id.as_deref(), Some(h.as_str()));
    // 分组还没有任务：拖到它的标题下面就进这个分组。
    run(
        &core,
        Command::Reorder {
            ids: vec![boxed.clone()],
            list: errand_core::OrderList::Heading(empty.clone()),
            after: None,
            before: None,
        },
    );
    let shape = heading_titles(&core, &p);
    assert_eq!(shape[1].1, vec!["零散".to_string()]);
    assert_eq!(shape[2].1, vec!["装箱".to_string()]);
    run(&core, Command::Undo);
    assert_eq!(row(&core, &boxed).heading_id.as_deref(), Some(h.as_str()));
    // 拖回项目顶部不带分组的那一组：离开分组。
    run(
        &core,
        Command::Reorder {
            ids: vec![loose.clone()],
            list: errand_core::OrderList::Project(p.clone()),
            after: None,
            before: None,
        },
    );
    assert_eq!(row(&core, &loose).heading_id, None);
    assert_eq!(row(&core, &loose).project_id.as_deref(), Some(p.as_str()));
}

#[test]
fn creating_below_a_heading_row_puts_the_todo_first_in_that_heading() {
    let (core, _) = core();
    let p = project(&core, "搬家");
    let h = heading(&core, &p, "打包");
    let empty = heading(&core, &p, "清洁");
    new_in(&core, "装箱", CreateTarget::Heading(h.clone()));
    let top = run(
        &core,
        Command::Create(errand_core::NewTodo {
            title: "买胶带".into(),
            target: CreateTarget::Heading(h.clone()),
            after: Some(h.clone()),
            ..Default::default()
        }),
    )
    .created_id()
    .unwrap();
    assert_eq!(row(&core, &top).heading_id.as_deref(), Some(h.as_str()));
    let first = run(
        &core,
        Command::Create(errand_core::NewTodo {
            title: "擦窗".into(),
            target: CreateTarget::Heading(empty.clone()),
            after: Some(empty.clone()),
            ..Default::default()
        }),
    )
    .created_id()
    .unwrap();
    let shape = heading_titles(&core, &p);
    assert_eq!(shape[1].1, vec!["买胶带".to_string(), "装箱".to_string()]);
    assert_eq!(
        shape[2].1,
        vec!["擦窗".to_string()],
        "an empty heading gets its first to-do"
    );
    assert_eq!(
        row(&core, &first).heading_id.as_deref(),
        Some(empty.as_str())
    );
    run(&core, Command::Undo);
    assert!(
        heading_titles(&core, &p)[2].1.is_empty(),
        "each create is one undo step"
    );
    run(&core, Command::Undo);
    assert_eq!(heading_titles(&core, &p)[1].1, vec!["装箱".to_string()]);
}

// MARK: 默认标签（G2）

#[test]
fn default_tags_are_seeded_once_and_never_come_back_after_deletion() {
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("library.sqlite");
    let names = ["家", "办公室", "跑腿", "重要", "待定"].map(String::from);
    let clock = errand_core::ManualClock::new(D);
    let core = errand_core::Core::open(&path, clock.clone()).unwrap();
    let seeded = core.seed_default_tags(&names).unwrap();
    assert_eq!(seeded.len(), 5);
    let titles = |core: &errand_core::Core| -> Vec<String> {
        core.tags().unwrap().into_iter().map(|t| t.title).collect()
    };
    assert_eq!(titles(&core), names.to_vec(), "in the given order");
    assert!(!core.history().can_undo(), "seeding is not a user edit");
    assert!(
        core.seed_default_tags(&names).unwrap().is_empty(),
        "only once"
    );
    run(
        &core,
        Command::DeleteTag {
            id: seeded[0].clone(),
        },
    );
    drop(core);

    let core = errand_core::Core::open(&path, clock).unwrap();
    assert!(
        core.seed_default_tags(&names).unwrap().is_empty(),
        "not recreated after reopening"
    );
    assert_eq!(
        titles(&core),
        names[1..].to_vec(),
        "the deleted default stays deleted"
    );
}

#[test]
fn default_tags_are_not_seeded_into_a_library_that_already_has_tags() {
    let (core, _) = core();
    run(
        &core,
        Command::CreateTag {
            title: "工作".into(),
            parent: None,
        },
    );
    assert!(core
        .seed_default_tags(&["家".to_string()])
        .unwrap()
        .is_empty());
    assert_eq!(core.tags().unwrap().len(), 1);
}

#[test]
fn default_tags_are_offered_once_per_library_even_if_that_created_nothing() {
    let (core, _) = core();
    assert!(core.seed_default_tags(&[]).unwrap().is_empty());
    assert!(
        core.seed_default_tags(&["家".to_string()])
            .unwrap()
            .is_empty(),
        "the one chance is used up"
    );
    assert!(core.tags().unwrap().is_empty());
}

#[test]
fn creating_a_tag_for_the_selection_applies_it_in_one_undo_step() {
    let (core, _) = core();
    let a = anytime(&core, "a");
    let b = anytime(&core, "b");
    let out = run(
        &core,
        Command::CreateTagOn {
            title: "  出行 ".into(),
            ids: vec![a.clone(), b.clone()],
        },
    );
    let tag = out.created_id().unwrap();
    assert_eq!(core.tags().unwrap()[0].title, "出行");
    assert_eq!(row(&core, &a).tag_ids, vec![tag.clone()]);
    assert_eq!(row(&core, &b).tag_ids, vec![tag.clone()]);
    assert!(out.change().ids.contains(&a), "tagged rows are reported");
    assert_eq!(core.history().undo_label(), Some("tag.create"));
    run(&core, Command::Undo);
    assert!(
        core.tags().unwrap().is_empty(),
        "the tag goes away with the same undo"
    );
    assert!(row(&core, &a).tag_ids.is_empty());
    let err = core
        .execute(Command::CreateTagOn {
            title: "x".into(),
            ids: vec!["missing".into()],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    assert!(core.tags().unwrap().is_empty(), "nothing is left behind");
}

#[test]
fn new_project_from_the_move_dialog_takes_the_selection_in_one_undo_step() {
    let (core, _) = core();
    let a = inbox_todo(&core, "a");
    let b = anytime(&core, "b");
    let out = run(
        &core,
        Command::CreateProjectWith {
            title: "  Build a treehouse ".into(),
            ids: vec![a.clone(), b.clone()],
        },
    );
    let project = out.created_id().unwrap();
    let p = row(&core, &project);
    assert_eq!(p.kind, ItemKind::Project);
    assert_eq!(p.title, "Build a treehouse");
    assert_eq!(p.area_id, None, "Things puts the new project in no area");
    assert_eq!(row(&core, &a).project_id.as_deref(), Some(project.as_str()));
    assert_eq!(row(&core, &b).project_id.as_deref(), Some(project.as_str()));
    assert_eq!(
        row(&core, &a).when,
        errand_core::When::Anytime,
        "leaves the inbox"
    );
    assert!(out.change().ids.contains(&a), "moved rows are reported");
    assert!(!core
        .view(&ViewKey::System(View::Inbox))
        .unwrap()
        .sections
        .iter()
        .any(|s| !s.rows.is_empty()));
    assert_eq!(core.history().undo_label(), Some("project.create"));
    run(&core, Command::Undo);
    assert!(
        core.sidebar().unwrap().projects.is_empty(),
        "the project goes away with the same undo"
    );
    assert_eq!(row(&core, &a).project_id, None);
    assert_eq!(row(&core, &a).when, errand_core::When::Inbox);
    let err = core
        .execute(Command::CreateProjectWith {
            title: "x".into(),
            ids: vec![a.clone(), "missing".into()],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound);
    assert!(
        core.sidebar().unwrap().projects.is_empty(),
        "nothing is left behind"
    );
}

#[test]
fn moving_a_heading_takes_its_to_dos_to_the_other_project_in_one_undo_step() {
    let (core, _) = core();
    let trip = project(&core, "Travel to Faroe Islands");
    let rome = project(&core, "Vacation in Rome");
    let prep = heading(&core, &trip, "Preparation");
    let a = new_in(&core, "Book flights", CreateTarget::Heading(prep.clone()));
    let b = new_in(&core, "Pack", CreateTarget::Heading(prep.clone()));
    let out = run(
        &core,
        Command::MoveHeading {
            id: prep.clone(),
            project: rome.clone(),
        },
    );
    let moved = out.created_id().unwrap();
    assert!(
        core.headings(&trip).unwrap().is_empty(),
        "the heading leaves the old project"
    );
    let there = core.headings(&rome).unwrap();
    assert_eq!(there.len(), 1);
    assert_eq!(there[0].id, moved);
    assert_eq!(there[0].title, "Preparation");
    for id in [&a, &b] {
        let r = row(&core, id);
        assert_eq!(r.project_id.as_deref(), Some(rome.as_str()));
        assert_eq!(r.heading_id.as_deref(), Some(moved.as_str()));
    }
    assert_eq!(core.history().undo_label(), Some("heading.move"));
    run(&core, Command::Undo);
    assert_eq!(core.headings(&trip).unwrap()[0].id, prep);
    assert!(core.headings(&rome).unwrap().is_empty());
    assert_eq!(row(&core, &a).heading_id.as_deref(), Some(prep.as_str()));
    let err = core
        .execute(Command::MoveHeading {
            id: prep.clone(),
            project: a.clone(),
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::NotFound, "a to-do is not a project");
    let same = core
        .execute(Command::MoveHeading {
            id: prep.clone(),
            project: trip.clone(),
        })
        .unwrap();
    assert!(
        same.unchanged(),
        "moving into its own project changes nothing"
    );
}

// MARK: 原地新建分组标题（N4）

/// ⇧⌘N 在选中的任务下面（Things：「选中最后一项再新建」）：分组插在下一个分组前面，名字回车时才建，
/// 选中任务下面同组的任务进新分组；⌥⇧⌘N 把选中的任务移进去。都是一个撤销组。
#[test]
fn creating_a_heading_in_place_inserts_it_before_the_next_heading_in_one_undo_step() {
    let (core, _) = core();
    let p = project(&core, "罗马度假");
    let loose = new_in(&core, "订机票", CreateTarget::Project(p.clone()));
    let hotel = new_in(&core, "订酒店", CreateTarget::Project(p.clone()));
    let plan = heading(&core, &p, "要做的");
    let walk = new_in(&core, "逛古罗马广场", CreateTarget::Heading(plan.clone()));
    let before_history = core.history().undo_label().map(str::to_owned);

    // 选中「订机票」：新分组插在它下面、「要做的」前面，「订酒店」跟着进新分组。
    let out = run(
        &core,
        Command::CreateHeadingAt {
            project: p.clone(),
            title: "  准备 ".into(),
            before: Some(plan.clone()),
            ids: vec![hotel.clone()],
        },
    );
    let h = out.created_id().unwrap();
    assert_eq!(
        project_sections(&core, &p),
        vec![
            (String::new(), vec!["订机票".to_string()]),
            ("准备".to_string(), vec!["订酒店".to_string()]),
            ("要做的".to_string(), vec!["逛古罗马广场".to_string()]),
        ]
    );
    assert_eq!(row(&core, &hotel).heading_id.as_deref(), Some(h.as_str()));
    assert_eq!(core.history().undo_label(), Some("heading.create"));
    run(&core, Command::Undo);
    assert!(
        core.headings(&p).unwrap().iter().all(|x| x.id != h),
        "one undo removes it"
    );
    assert_eq!(
        row(&core, &hotel).heading_id,
        None,
        "and puts the to-do back"
    );
    assert_eq!(
        core.history().undo_label().map(str::to_owned),
        before_history
    );
    let _ = (loose, walk);

    // 没有 before：放在最后。
    let end = run(
        &core,
        Command::CreateHeadingAt {
            project: p.clone(),
            title: "回来以后".into(),
            before: None,
            ids: vec![],
        },
    )
    .created_id()
    .unwrap();
    assert_eq!(
        core.headings(&p).unwrap().last().map(|x| x.id.clone()),
        Some(end)
    );

    // 空名字不建、不占撤销。
    let err = core
        .execute(Command::CreateHeadingAt {
            project: p.clone(),
            title: "   ".into(),
            before: None,
            ids: vec![],
        })
        .unwrap_err();
    assert_eq!(err.code(), ErrorCode::InvalidArgument);
    assert_eq!(core.history().undo_label(), Some("heading.create"));
}
