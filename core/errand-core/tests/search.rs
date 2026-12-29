//! 搜索（design.md §4.7，UX20）：规范化、短词 instr、长词 FTS5 字面短语、Quick Find 与继续搜索的范围。

use errand_core::{
    normalize_for_search, Command, Core, FixedClock, ImportBatch, ImportProject, ImportTodo,
    SearchHitKind, SearchScope,
};

fn core() -> Core {
    Core::open_in_memory(FixedClock::at("2026-12-18", "09:00")).unwrap()
}

fn todo(title: &str, notes: &str, checklist: &[&str]) -> ImportTodo {
    ImportTodo {
        title: title.into(),
        notes: notes.into(),
        checklist: checklist.iter().map(|s| s.to_string()).collect(),
        project: None,
    }
}

/// UX20 的样本：备注含「茶」、清单含 `QA`，标题含 `Café`、`ＡＢＣ`、`100%`，外加几条干扰行。
fn ux20_core() -> Core {
    let core = core();
    core.import(ImportBatch {
        projects: vec![],
        todos: vec![
            todo("买东西", "记得买茶叶", &[]),
            todo("发版", "", &["跑 QA 回归", "打 tag"]),
            todo("Café 聚会", "", &[]),
            todo("ＡＢＣ 报表", "", &[]),
            todo("完成度 100%", "", &[]),
            todo("普通任务", "没有特别的内容", &[]),
            todo("another plain one", "nothing here", &[]),
        ],
    })
    .unwrap();
    core
}

fn titles(core: &Core, query: &str, scope: SearchScope) -> Vec<String> {
    core.search(query, scope)
        .unwrap()
        .into_iter()
        .map(|h| h.title)
        .collect()
}

#[test]
fn normalization_is_nfkc_then_casefold_then_nfc() {
    // 全角 → 半角并折叠大小写
    assert_eq!(normalize_for_search("ＡＢＣ"), "abc");
    // 分解形式 e + U+0301 与预组合 é 规范化后相同
    assert_eq!(
        normalize_for_search("Cafe\u{301}"),
        normalize_for_search("Café")
    );
    assert_eq!(normalize_for_search("Café"), "caf\u{e9}");
    // full case folding：ß → ss（简单折叠做不到）
    assert_eq!(normalize_for_search("Straße"), "strasse");
    // 兼容字符：ﬁ 连字、全角数字与百分号
    assert_eq!(normalize_for_search("ﬁle １００％"), "file 100%");
    // 中文原样保留
    assert_eq!(normalize_for_search("买茶叶"), "买茶叶");
}

#[test]
fn ux20_single_cjk_char_hits_notes_in_full_search() {
    let core = ux20_core();
    assert_eq!(titles(&core, "茶", SearchScope::Full), vec!["买东西"]);
}

#[test]
fn ux20_two_letter_term_hits_checklist_in_full_search() {
    let core = ux20_core();
    assert_eq!(titles(&core, "QA", SearchScope::Full), vec!["发版"]);
    assert_eq!(
        titles(&core, "qa", SearchScope::Full),
        vec!["发版"],
        "case-insensitive"
    );
}

#[test]
fn ux20_decomposed_cafe_finds_precomposed_title_and_vice_versa() {
    let core = ux20_core();
    assert_eq!(
        titles(&core, "Cafe\u{301}", SearchScope::Full),
        vec!["Café 聚会"]
    );
    assert_eq!(titles(&core, "café", SearchScope::Full), vec!["Café 聚会"]);
    // 原文不被改写
    assert_eq!(
        core.search("CAFÉ", SearchScope::QuickFind).unwrap()[0].title,
        "Café 聚会"
    );
}

#[test]
fn ux20_fullwidth_abc_found_by_ascii_abc() {
    let core = ux20_core();
    assert_eq!(titles(&core, "abc", SearchScope::Full), vec!["ＡＢＣ 报表"]);
    assert_eq!(titles(&core, "ab", SearchScope::Full), vec!["ＡＢＣ 报表"]);
}

#[test]
fn ux20_percent_is_literal_not_wildcard() {
    let core = ux20_core();
    assert_eq!(titles(&core, "%", SearchScope::Full), vec!["完成度 100%"]);
    assert_eq!(
        titles(&core, "100%", SearchScope::Full),
        vec!["完成度 100%"]
    );
    assert_eq!(titles(&core, "0%", SearchScope::Full), vec!["完成度 100%"]);
    assert_eq!(titles(&core, "_", SearchScope::Full), Vec::<String>::new());
}

#[test]
fn fts_syntax_characters_are_literal() {
    let core = core();
    core.import(ImportBatch {
        projects: vec![],
        todos: vec![
            todo("say \"hi\" now", "", &[]),
            todo("a OR b", "", &[]),
            todo("star*name", "", &[]),
            todo("col:value", "", &[]),
            todo("hello world", "", &[]),
        ],
    })
    .unwrap();
    for (query, want) in [
        ("\"hi\"", vec!["say \"hi\" now"]),
        ("y \"h", vec!["say \"hi\" now"]),
        ("OR b", vec!["a OR b"]),
        ("r*n", vec!["star*name"]),
        ("star*", vec!["star*name"]),
        ("col:", vec!["col:value"]),
        ("NOT", vec![]),
        ("(he", vec![]),
    ] {
        assert_eq!(titles(&core, query, SearchScope::Full), want, "{query:?}");
    }
}

#[test]
fn quick_find_searches_titles_only_and_full_includes_body() {
    let core = ux20_core();
    assert!(titles(&core, "茶", SearchScope::QuickFind).is_empty());
    assert!(titles(&core, "茶叶", SearchScope::QuickFind).is_empty());
    assert_eq!(titles(&core, "茶叶", SearchScope::Full), vec!["买东西"]);
    assert!(titles(&core, "QA", SearchScope::QuickFind).is_empty());
    assert_eq!(
        titles(&core, "报表", SearchScope::QuickFind),
        vec!["ＡＢＣ 报表"]
    );
}

#[test]
fn quick_find_caps_tasks_at_eight_and_lists_projects() {
    let core = core();
    core.import(ImportBatch {
        projects: vec![ImportProject {
            title: "周报项目".into(),
            notes: String::new(),
        }],
        todos: (0..12)
            .map(|i| ImportTodo {
                title: format!("周报 {i}"),
                notes: String::new(),
                checklist: vec![],
                project: Some(0),
            })
            .collect(),
    })
    .unwrap();
    let hits = core.search("周报", SearchScope::QuickFind).unwrap();
    let tasks = hits
        .iter()
        .filter(|h| h.kind == SearchHitKind::Todo)
        .count();
    let projects = hits
        .iter()
        .filter(|h| h.kind == SearchHitKind::Project)
        .count();
    assert_eq!((tasks, projects), (8, 1));
    assert_eq!(core.search("周报", SearchScope::Full).unwrap().len(), 13);
}

#[test]
fn title_hits_rank_before_body_hits_and_open_before_completed() {
    let core = core();
    core.import(ImportBatch {
        projects: vec![],
        todos: vec![
            todo("备注里有", "预算审批", &[]),
            todo("预算审批（已完成）", "", &[]),
            todo("预算审批", "", &[]),
        ],
    })
    .unwrap();
    let done = core.search("预算审批（已", SearchScope::Full).unwrap()[0]
        .id
        .clone();
    core.execute(Command::Complete { ids: vec![done] }).unwrap();
    for query in ["预算审批", "审批"] {
        assert_eq!(
            titles(&core, query, SearchScope::Full),
            vec!["预算审批", "预算审批（已完成）", "备注里有"],
            "{query}"
        );
    }
}

#[test]
fn created_todos_are_searchable_immediately() {
    let core = core();
    core.execute(Command::CreateTodo {
        title: "订会议室".into(),
    })
    .unwrap();
    assert_eq!(
        titles(&core, "会议室", SearchScope::QuickFind),
        vec!["订会议室"]
    );
    assert_eq!(
        titles(&core, "会", SearchScope::QuickFind),
        vec!["订会议室"]
    );
}

#[test]
fn blank_query_returns_nothing() {
    let core = ux20_core();
    assert!(core.search("", SearchScope::Full).unwrap().is_empty());
    assert!(core.search("   ", SearchScope::Full).unwrap().is_empty());
}

/// A3 遗留：搜索不返回垃圾箱和墓碑（design.md §4.7）。instr（1–2 字）与 FTS（≥3 字）两条路径都要过滤，
/// 回收项目里的任务也不出现；恢复后重新可查。
#[test]
fn search_skips_trash_and_tombstones_on_both_paths() {
    use errand_core::{Command, CreateTarget, NewTodo};
    let core = core();
    let make = |title: &str, target: CreateTarget| {
        core.execute(Command::Create(NewTodo {
            title: title.into(),
            target,
            ..NewTodo::default()
        }))
        .unwrap()
        .created_id()
        .unwrap()
    };
    let trashed = make("茶 trashcan", CreateTarget::Inbox);
    let project = core
        .execute(Command::CreateProject {
            title: "回收项目".into(),
            notes: String::new(),
            area: None,
        })
        .unwrap()
        .created_id()
        .unwrap();
    make("茶 inproject", CreateTarget::Project(project.clone()));
    let kept = make("茶 kept", CreateTarget::Inbox);
    core.execute(Command::Delete {
        ids: vec![trashed.clone(), project.clone()],
    })
    .unwrap();
    let tombstone = make("茶 tombstone", CreateTarget::Inbox);
    core.debug_tombstone(&tombstone).unwrap();

    for (query, scope) in [
        ("茶", SearchScope::QuickFind),
        ("茶", SearchScope::Full),
        // ≥3 个标量走 FTS trigram：每个标题都以「茶 」开头再接一个字母。
        ("茶 k", SearchScope::QuickFind),
        ("茶 t", SearchScope::Full),
        ("茶 i", SearchScope::Full),
    ] {
        let hits: Vec<String> = core
            .search(query, scope)
            .unwrap()
            .into_iter()
            .map(|h| h.id)
            .collect();
        let expected = if query.starts_with("茶 ") && query != "茶 k" {
            Vec::new()
        } else {
            vec![kept.clone()]
        };
        assert_eq!(hits, expected, "{query:?} {scope:?}");
    }
    for (query, scope) in [
        ("trashcan", SearchScope::Full),
        ("回收项目", SearchScope::QuickFind),
    ] {
        assert!(
            core.search(query, scope).unwrap().is_empty(),
            "{query} is in the trash"
        );
    }
    core.execute(Command::Restore {
        ids: vec![trashed],
        to: None,
    })
    .unwrap();
    assert_eq!(
        core.search("trashcan", SearchScope::Full).unwrap().len(),
        1,
        "restored is searchable again"
    );
}
