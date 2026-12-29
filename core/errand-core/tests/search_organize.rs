//! C3 搜索（T20、T20b、design.md §4.7、UX20）：继续搜索的范围扩大到项目、标签和日志，
//! Quick Find 返回领域、分组标题、标签，高亮回映原文的字素边界。

mod support;

use errand_core::{
    highlight_ranges, Command, CreateTarget, LogMode, SearchScope, TextRange, WhenInput,
};
use support::*;

fn hits(core: &errand_core::Core, q: &str, scope: SearchScope) -> Vec<(String, String)> {
    core.search(q, scope)
        .unwrap()
        .into_iter()
        .map(|h| (h.kind.as_str().to_owned(), h.title))
        .collect()
}

fn pair(kind: &str, title: &str) -> (String, String) {
    (kind.to_string(), title.to_string())
}

fn tag(core: &errand_core::Core, title: &str) -> String {
    run(
        core,
        Command::CreateTag {
            title: title.into(),
            parent: None,
        },
    )
    .created_id()
    .unwrap()
}

#[test]
fn quick_find_returns_areas_headings_and_tags_by_kind() {
    let (core, _) = core();
    area(&core, "家务事");
    let p = project(&core, "下一步计划");
    heading(&core, &p, "Next Action Steps");
    tag(&core, "next");
    anytime(&core, "next week review");
    assert_eq!(
        hits(&core, "next", SearchScope::QuickFind),
        vec![
            pair("heading", "Next Action Steps"),
            pair("tag", "next"),
            pair("todo", "next week review"),
        ],
        "ui-design §5.13 order: lists, headings, tags, tasks"
    );
    assert_eq!(
        hits(&core, "家务", SearchScope::QuickFind),
        vec![pair("area", "家务事")]
    );
    assert_eq!(
        hits(&core, "计划", SearchScope::QuickFind),
        vec![pair("project", "下一步计划")]
    );
    // 分组标题带所属项目，跳转用。
    let h = core.search("action", SearchScope::QuickFind).unwrap();
    assert_eq!(h[0].project_id.as_deref(), Some(p.as_str()));
}

#[test]
fn quick_find_skips_logged_items_but_continue_search_finds_them() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let done = anytime(&core, "年终总结");
    anytime(&core, "年终奖");
    complete(&core, &[&done]);
    assert_eq!(
        hits(&core, "年终", SearchScope::QuickFind),
        vec![pair("todo", "年终奖")],
        "Quick Find is active titles"
    );
    let full = core.search("年终", SearchScope::Full).unwrap();
    assert_eq!(full.len(), 2, "continue search includes the logbook");
    let logged = full.iter().find(|h| h.id == done).unwrap();
    assert!(logged.logged);
}

#[test]
fn continue_search_covers_projects_tags_notes_checklist_and_logbook() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let p = project(&core, "季度");
    run(
        &core,
        Command::Edit {
            id: p.clone(),
            title: None,
            notes: Some("项目备注里写着 OKR".into()),
        },
    );
    let urgent = tag(&core, "紧急");
    let t = new_in(&core, "打电话", CreateTarget::Project(p.clone()));
    run(
        &core,
        Command::SetTags {
            ids: vec![t.clone()],
            add: vec![urgent.clone()],
            remove: vec![],
        },
    );
    let n = anytime(&core, "读书");
    run(
        &core,
        Command::AddChecklist {
            item: n.clone(),
            after: None,
            titles: vec!["第三章 OKR 方法".into()],
        },
    );
    let old = anytime(&core, "旧的 OKR 复盘");
    complete(&core, &[&old]);

    let kinds_ids = |q: &str| -> Vec<(String, String)> {
        core.search(q, SearchScope::Full)
            .unwrap()
            .into_iter()
            .map(|h| (h.kind.as_str().to_owned(), h.id))
            .collect()
    };
    assert_eq!(
        kinds_ids("OKR"),
        vec![
            ("project".to_string(), p.clone()),
            ("todo".to_string(), old.clone()),
            ("todo".to_string(), n.clone()),
        ],
        "project notes, logbook title, checklist; title hits first"
    );
    assert_eq!(
        kinds_ids("紧急"),
        vec![
            ("tag".to_string(), urgent.clone()),
            ("todo".to_string(), t.clone())
        ],
        "tagged tasks are found by the tag name"
    );
    // 垃圾箱仍不在内。
    delete(&core, &[&n]);
    assert!(!kinds_ids("OKR").iter().any(|(_, id)| *id == n));
}

#[test]
fn full_search_hit_says_where_it_matched_with_a_snippet() {
    let (core, _) = core();
    let a = anytime(&core, "Groceries");
    run(
        &core,
        Command::Edit {
            id: a.clone(),
            title: None,
            notes: Some("first line\nbuy Straße map here\nlast".into()),
        },
    );
    let hit = core.search("strasse", SearchScope::Full).unwrap().remove(0);
    assert!(!hit.in_title);
    assert!(hit.title_ranges.is_empty());
    let snippet = hit.snippet.expect("body hits carry the matching line");
    assert_eq!(snippet.text, "buy Straße map here");
    // 「Straße」规范化成 strasse：高亮覆盖原文的 6 个字素，不是 7 个。
    assert_eq!(snippet.ranges, vec![TextRange { start: 4, len: 6 }]);

    let hit = core
        .search("gro", SearchScope::QuickFind)
        .unwrap()
        .remove(0);
    assert_eq!(hit.title_ranges, vec![TextRange { start: 0, len: 3 }]);
    assert!(hit.snippet.is_none(), "Quick Find has no body");
}

#[test]
fn highlight_maps_normalized_matches_back_to_grapheme_boundaries() {
    // 结果是 UTF-16 偏移（Swift NSString、C# string 直接可用）。
    let r = |start, len| TextRange { start, len };
    // 全角：ＡＢＣ 规范化为 abc，长度不变。
    assert_eq!(highlight_ranges("ＡＢＣ 报表", "abc"), vec![r(0, 3)]);
    // 分解形式：e + U+0301 是一个字素、两个 UTF-16 单元。
    assert_eq!(highlight_ranges("Cafe\u{301} 聚会", "café"), vec![r(0, 5)]);
    assert_eq!(highlight_ranges("Café 聚会", "cafe\u{301}"), vec![r(0, 4)]);
    // ß → ss：查 s 时高亮整个 ß，不切半个字素。
    assert_eq!(highlight_ranges("Straße", "ss"), vec![r(4, 1)]);
    // ﬁ 连字展开为 fi：查 i 时高亮整个连字。
    assert_eq!(highlight_ranges("ﬁle", "i"), vec![r(0, 1)]);
    // 表情符号（代理对）与 ZWJ 序列不被切开。
    assert_eq!(highlight_ranges("👨‍👩‍👧 家庭", "家庭"), vec![r(9, 2)]);
    // 多次出现、大小写不同都高亮；不重叠。
    assert_eq!(
        highlight_ranges("Tea tea TEA", "tea"),
        vec![r(0, 3), r(4, 3), r(8, 3)]
    );
    assert_eq!(highlight_ranges("aaaa", "aa"), vec![r(0, 2), r(2, 2)]);
    // 百分号是字面字符。
    assert_eq!(highlight_ranges("完成度 100%", "0%"), vec![r(6, 2)]);
    assert!(highlight_ranges("anything", "").is_empty());
    assert!(highlight_ranges("anything", "zzz").is_empty());
}

#[test]
fn search_projection_follows_heading_area_and_tag_changes() {
    let (core, _) = core();
    let p = project(&core, "p");
    let h = heading(&core, &p, "准备材料");
    assert_eq!(hits(&core, "材料", SearchScope::QuickFind).len(), 1);
    // 项目进垃圾箱：它的分组标题也不出现。
    delete(&core, &[&p]);
    assert!(hits(&core, "材料", SearchScope::QuickFind).is_empty());
    undo(&core);
    run(&core, Command::ConvertHeading { id: h });
    assert_eq!(
        hits(&core, "材料", SearchScope::QuickFind),
        vec![pair("project", "准备材料")],
        "converted heading is now a project"
    );
    undo(&core);
    assert_eq!(
        hits(&core, "材料", SearchScope::QuickFind),
        vec![pair("heading", "准备材料")],
        "undo restores the heading in the index"
    );
    let _ = WhenInput::Today;
}
