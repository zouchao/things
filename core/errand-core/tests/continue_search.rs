//! N9：继续搜索的正文（备注、清单、标签名）在每条编辑路径之后都和实时数据一致（Things 文章 2803584：
//! 「Continue Search」把备注、清单和日志里的已完成项纳入搜索范围）。每一步之后，用清单里的每一行去搜，
//! 都要找到它的任务并给出这一行做摘录；删掉、改掉的旧文字不能再找到它。

mod support;

use errand_core::{Command, Core, CreateTarget, LogMode, SearchScope};
use support::*;

fn full(core: &Core, q: &str) -> Vec<(String, Option<String>)> {
    core.search(q, SearchScope::Full)
        .unwrap()
        .into_iter()
        .map(|h| (h.id, h.snippet.map(|s| s.text)))
        .collect()
}

/// 清单里每一行都能把 `item` 搜出来，摘录就是这一行；`gone` 里的文字搜不到它。
fn assert_in_sync(core: &Core, item: &str, gone: &[&str], step: &str) {
    let lines: Vec<String> = core
        .checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| c.title)
        .collect();
    for line in &lines {
        let hits = full(core, line);
        let hit = hits.iter().find(|(id, _)| id == item);
        assert!(
            hit.is_some(),
            "{step}: «{line}» finds the to-do, got {hits:?}"
        );
        assert_eq!(
            hit.unwrap().1.as_deref(),
            Some(line.as_str()),
            "{step}: snippet is the line"
        );
    }
    for old in gone {
        assert!(
            !full(core, old).iter().any(|(id, _)| id == item),
            "{step}: «{old}» no longer finds the to-do"
        );
    }
}

fn add(core: &Core, item: &str, titles: &[&str]) -> Option<String> {
    run(
        core,
        Command::AddChecklist {
            item: item.into(),
            after: None,
            titles: titles.iter().map(|s| s.to_string()).collect(),
        },
    )
    .created_id()
}

fn line_ids(core: &Core, item: &str) -> Vec<String> {
    core.checklist(item)
        .unwrap()
        .into_iter()
        .map(|c| c.id)
        .collect()
}

#[test]
fn every_checklist_edit_path_keeps_the_index_in_sync() {
    let (core, _) = core();
    let t = anytime(&core, "对接支付");

    add(&core, &t, &["申请商户号"]);
    assert_in_sync(&core, &t, &[], "add one");

    // 粘贴多行：一个命令加几项（N5 的清单粘贴）。
    add(&core, &t, &["获取秘钥，从菲总那里", "联调 Sandbox", "上线"]);
    assert_in_sync(&core, &t, &[], "paste several lines");

    let ids = line_ids(&core, &t);
    run(
        &core,
        Command::EditChecklist {
            id: ids[2].clone(),
            title: "联调 Production".into(),
        },
    );
    assert_in_sync(&core, &t, &["Sandbox"], "rename (in-place editor)");

    run(
        &core,
        Command::ReorderChecklist {
            id: ids[3].clone(),
            after: None,
            before: Some(ids[0].clone()),
        },
    );
    assert_in_sync(&core, &t, &["Sandbox"], "reorder");

    run(&core, Command::ToggleChecklist { id: ids[1].clone() });
    assert_in_sync(
        &core,
        &t,
        &["Sandbox"],
        "tick an item (ticked items stay searchable)",
    );

    run(&core, Command::DeleteChecklist { id: ids[0].clone() });
    assert_in_sync(&core, &t, &["Sandbox", "商户号"], "delete");

    undo(&core);
    assert_in_sync(&core, &t, &["Sandbox"], "undo delete");
    run(&core, Command::Redo);
    assert_in_sync(&core, &t, &["Sandbox", "商户号"], "redo delete");
    undo(&core);
    undo(&core); // 勾选
    undo(&core); // 重排
    undo(&core); // 改名
    assert_in_sync(&core, &t, &["Production"], "undo rename");
    undo(&core); // 粘贴
    assert_in_sync(&core, &t, &["菲总", "Sandbox"], "undo paste");
}

#[test]
fn copies_of_a_to_do_carry_their_checklist_into_the_index() {
    let (core, _) = core();
    let t = anytime(&core, "订机票");
    add(&core, &t, &["比价 Skyscanner"]);
    let copy = run(
        &core,
        Command::Duplicate {
            ids: vec![t.clone()],
        },
    )
    .created_id()
    .unwrap();
    let hits: Vec<String> = full(&core, "skyscanner").into_iter().map(|h| h.0).collect();
    assert!(hits.contains(&t) && hits.contains(&copy), "{hits:?}");
}

#[test]
fn checklist_of_a_logged_to_do_is_found_and_flagged_logged() {
    let (core, _) = core();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let t = anytime(&core, "Prep for the team");
    add(&core, &t, &["write the handover doc"]);
    complete(&core, &[&t]);
    let hits = core.search("handover", SearchScope::Full).unwrap();
    let hit = hits
        .iter()
        .find(|h| h.id == t)
        .expect("logged to-do is found");
    assert!(hit.logged);
    assert_eq!(
        hit.snippet.as_ref().map(|s| s.text.as_str()),
        Some("write the handover doc")
    );
    // 两个字走 instr，一样能找到日志里的。
    let t2 = anytime(&core, "报销");
    add(&core, &t2, &["打印发票"]);
    complete(&core, &[&t2]);
    assert!(full(&core, "发票").iter().any(|(id, _)| *id == t2));
}

#[test]
fn width_case_and_punctuation_variants_match_checklist_and_notes() {
    let (core, _) = core();
    let t = anytime(&core, "对接支付");
    add(&core, &t, &["获取秘钥，从菲总那里", "ＡＰＩ　Ｋｅｙ 申请"]);
    let n = anytime(&core, "简历");
    run(
        &core,
        Command::Edit {
            id: n.clone(),
            title: None,
            notes: Some("第一行\nUpdate RÉSUMÉ（英文版）".into()),
        },
    );
    for (q, id, line) in [
        ("菲总", &t, "获取秘钥，从菲总那里"),     // 两个字：instr
        ("秘钥，从", &t, "获取秘钥，从菲总那里"), // 全角逗号
        ("秘钥,从", &t, "获取秘钥，从菲总那里"),  // 半角逗号找全角
        ("api key", &t, "ＡＰＩ　Ｋｅｙ 申请"),   // 全角字母和全角空格
        ("API", &t, "ＡＰＩ　Ｋｅｙ 申请"),
        ("résumé", &n, "Update RÉSUMÉ（英文版）"), // 大小写、重音
        ("(英文版)", &n, "Update RÉSUMÉ（英文版）"), // 全角括号
        ("Update RÉ", &n, "Update RÉSUMÉ（英文版）"), // 中英混排、空格
    ] {
        let hits = full(&core, q);
        let hit = hits.iter().find(|(h, _)| h == id);
        assert_eq!(
            hit.and_then(|h| h.1.as_deref()),
            Some(line),
            "«{q}» finds the line, got {hits:?}"
        );
    }
    // 高亮落在原文上：半角逗号查到的全角逗号也亮。
    let hit = core
        .search("秘钥,从", SearchScope::Full)
        .unwrap()
        .into_iter()
        .find(|h| h.id == t)
        .unwrap();
    let s = hit.snippet.unwrap();
    assert_eq!((s.ranges[0].start, s.ranges[0].len), (2, 4));
}

#[test]
fn notes_of_projects_and_to_dos_in_projects_are_found() {
    let (core, _) = core();
    let p = project(&core, "季度");
    run(
        &core,
        Command::Edit {
            id: p.clone(),
            title: None,
            notes: Some("目标：提高留存".into()),
        },
    );
    let t = new_in(&core, "访谈", CreateTarget::Project(p.clone()));
    add(&core, &t, &["约五位留存用户"]);
    let hits: Vec<String> = full(&core, "留存").into_iter().map(|h| h.0).collect();
    assert_eq!(hits, vec![p, t]);
}
