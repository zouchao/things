//! 基准种子：固定随机种子可复现；形状满足 design.md §7 第 5 条（1 万任务、50 项目、多语言）。

use daybook_core::seed::{generate, SeedSpec};

#[test]
fn same_seed_gives_identical_batch() {
    let spec = SeedSpec::benchmark();
    assert_eq!(generate(&spec), generate(&spec));
    let other = generate(&SeedSpec { seed: 7, ..spec });
    assert_ne!(generate(&spec), other);
}

#[test]
fn benchmark_seed_has_ten_thousand_todos_in_fifty_projects() {
    let batch = generate(&SeedSpec::benchmark());
    assert_eq!(batch.todos.len(), 10_000);
    assert_eq!(batch.projects.len(), 50);
    let in_project = batch.todos.iter().filter(|t| t.project.is_some()).count();
    assert!(
        in_project > 5_000 && in_project < 10_000,
        "mix of inbox and project todos: {in_project}"
    );
    assert!(batch.todos.iter().all(|t| t.project.is_none_or(|p| p < 50)));
}

#[test]
fn benchmark_seed_mixes_languages_and_lengths() {
    let batch = generate(&SeedSpec::benchmark());
    let has_cjk = |s: &str| s.chars().any(|c| ('\u{4e00}'..='\u{9fff}').contains(&c));
    let has_latin = |s: &str| s.chars().any(|c| c.is_ascii_alphabetic());
    let titles: Vec<&str> = batch.todos.iter().map(|t| t.title.as_str()).collect();

    let cjk = titles.iter().filter(|t| has_cjk(t)).count();
    let latin = titles.iter().filter(|t| has_latin(t)).count();
    let mixed = titles.iter().filter(|t| has_cjk(t) && has_latin(t)).count();
    assert!(
        cjk > 3_000 && latin > 3_000 && mixed > 500,
        "{cjk} {latin} {mixed}"
    );

    let short = titles.iter().filter(|t| t.chars().count() <= 6).count();
    let long = titles.iter().filter(|t| t.chars().count() >= 40).count();
    assert!(short > 500 && long > 500, "short {short} long {long}");

    let with_notes = batch.todos.iter().filter(|t| !t.notes.is_empty()).count();
    let long_notes = batch
        .todos
        .iter()
        .filter(|t| t.notes.chars().count() >= 300)
        .count();
    let with_checklist = batch
        .todos
        .iter()
        .filter(|t| !t.checklist.is_empty())
        .count();
    assert!(with_notes > 3_000 && long_notes > 300 && with_checklist > 1_000);
}
