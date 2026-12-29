//! N58 Stage 3a：核心输出里两个本来是 String 的种类字段类型化。
//!
//! `ItemRow.kind` / `ItemInfo.kind` 是 `ItemKind`（三值，含 N31 的注），
//! `SearchHit.kind` 是 `SearchHitKind`（六值，搜索投影 `search_docs.kind` 的封闭集，
//! 比 `ItemKind` 多了领域、分组标题、标签）。两者的封闭集由 migrations.rs 的 CHECK 约束强制。

mod support;

use errand_core::{Command, ItemKind, NewTodo, SearchHitKind, SearchScope, View, ViewKey};
use support::*;

#[test]
fn rows_carry_the_typed_item_kind() {
    let (core, _) = core();
    let t = inbox_todo(&core, "买猫粮");
    let p = project(&core, "装修");
    let n = run(
        &core,
        Command::CreateNote(NewTodo {
            title: "一段说明".into(),
            ..NewTodo::default()
        }),
    )
    .created_id()
    .unwrap();
    assert_eq!(row(&core, &t).kind, ItemKind::Todo);
    assert_eq!(row(&core, &p).kind, ItemKind::Project);
    assert_eq!(row(&core, &n).kind, ItemKind::Note);
    // 显示简介（N26）读的是同一列。
    assert_eq!(core.item_info(&t).unwrap().kind, ItemKind::Todo);
    assert_eq!(core.item_info(&p).unwrap().kind, ItemKind::Project);
    assert_eq!(core.item_info(&n).unwrap().kind, ItemKind::Note);
}

#[test]
fn converting_between_todo_project_and_note_changes_the_typed_kind() {
    let (core, _) = core();
    let t = inbox_todo(&core, "一件事");
    run(&core, Command::ConvertToNote { ids: ids(&[&t]) });
    assert_eq!(row(&core, &t).kind, ItemKind::Note);
    run(&core, Command::ConvertToTodo { ids: ids(&[&t]) });
    assert_eq!(row(&core, &t).kind, ItemKind::Todo);
    run(&core, Command::ConvertTodo { ids: ids(&[&t]) });
    assert_eq!(row(&core, &t).kind, ItemKind::Project);
    assert_eq!(core.item_info(&t).unwrap().kind, ItemKind::Project);
}

#[test]
fn search_hits_carry_all_six_kinds() {
    let (core, _) = core();
    let a = area(&core, "生活");
    let p = project(&core, "装修");
    let h = heading(&core, &p, "第一步");
    let t = new_in(
        &core,
        "买猫粮",
        errand_core::CreateTarget::Project(p.clone()),
    );
    let n = run(
        &core,
        Command::CreateNote(NewTodo {
            title: "备注一条".into(),
            target: errand_core::CreateTarget::Project(p.clone()),
            ..NewTodo::default()
        }),
    )
    .created_id()
    .unwrap();
    let tag = run(
        &core,
        Command::CreateTag {
            title: "家里".into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap();
    run(
        &core,
        Command::SetTags {
            ids: ids(&[&t]),
            add: ids(&[&tag]),
            remove: vec![],
        },
    );

    let kinds = |query: &str| {
        core.search(query, SearchScope::Full)
            .unwrap()
            .into_iter()
            .map(|h| (h.id, h.kind))
            .collect::<Vec<_>>()
    };
    assert!(kinds("生活").contains(&(a, SearchHitKind::Area)));
    assert!(kinds("装修").contains(&(p, SearchHitKind::Project)));
    assert!(kinds("第一步").contains(&(h, SearchHitKind::Heading)));
    assert!(kinds("买猫粮").contains(&(t.clone(), SearchHitKind::Todo)));
    assert!(kinds("备注").contains(&(n, SearchHitKind::Note)));
    assert!(kinds("家里").contains(&(tag, SearchHitKind::Tag)));
}

#[test]
fn view_rows_keep_their_kind_through_grouping() {
    let (core, _) = core();
    let p = project(&core, "装修");
    let t = new_in(&core, "刷墙", errand_core::CreateTarget::Project(p.clone()));
    // 随时里项目是分组标题不是行（F1），行都是任务。
    let anytime = core.view(&ViewKey::System(View::Anytime)).unwrap();
    assert!(anytime.rows().all(|r| r.kind == ItemKind::Todo));
    // 「所有项目」里项目才是行。
    let all = core.all_projects().unwrap();
    assert!(all.rows().any(|r| r.id == p && r.kind == ItemKind::Project));
    assert_eq!(row(&core, &t).kind, ItemKind::Todo);
}
