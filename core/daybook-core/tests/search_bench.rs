//! 1 万条基线（design.md §7 第 5 条）。计时测试，默认忽略，用 Release 跑：
//!
//! ```sh
//! cargo test --release -p daybook-core --test search_bench -- --ignored --nocapture
//! ```
//!
//! 只测核心查询耗时（输入提交 → 结果行），不含 FFI 与绘制；冷 = 刚打开库后的第一次查询。

use std::time::{Duration, Instant};

use daybook_core::seed::{generate, SeedSpec};
use daybook_core::{Command, Core, FixedClock, LogMode, SearchScope};

/// 1–2 个标量：走 instr 扫描。
const SHORT: &[&str] = &["茶", "会", "审", "报", "QA", "OS", "pa", "é", "%", "不存"];
/// ≥3 个标量：走 FTS5 trigram 短语。
const LONG: &[&str] = &[
    "标签1",
    "review 4",
    "预算审批",
    "会议室",
    "周报",
    "review",
    "database",
    "café",
    "Straße",
    "100%",
    "客户 email",
    "不存在的词",
];
const ROUNDS: usize = 30;

fn open(path: &std::path::Path) -> Core {
    Core::open(path, FixedClock::at("2026-12-18", "09:00")).unwrap()
}

/// C3 的搜索范围：10 个领域、每个项目 2 个分组标题、20 个标签（每个打在 200 个任务上）、
/// 2000 个任务完成并直接入日志。`ids` 是 `import` 返回的 ID，先项目后任务。
fn organize(core: &Core, ids: &[String]) {
    let spec = SeedSpec::benchmark();
    let (projects, todos) = ids.split_at(spec.projects);
    for n in 0..10 {
        core.execute(Command::CreateArea {
            title: format!("领域 {n} area"),
        })
        .unwrap();
    }
    for (n, p) in projects.iter().enumerate() {
        for k in 0..2 {
            core.execute(Command::CreateHeading {
                project: p.clone(),
                title: format!("阶段 {k} review {n}"),
            })
            .unwrap();
        }
    }
    for n in 0..20 {
        let tag = core
            .execute(Command::CreateTag {
                title: format!("标签{n} tag"),
                parent: None,
            })
            .unwrap()
            .created_id()
            .unwrap();
        let tagged: Vec<String> = todos
            .iter()
            .skip(n)
            .step_by(50)
            .take(200)
            .cloned()
            .collect();
        core.execute(Command::SetTags {
            ids: tagged,
            add: vec![tag],
            remove: vec![],
        })
        .unwrap();
    }
    core.set_log_mode(LogMode::Immediate).unwrap();
    let done: Vec<String> = todos.iter().step_by(5).cloned().collect();
    core.execute(Command::Complete { ids: done }).unwrap();
}

fn percentile(sorted: &[Duration], p: f64) -> Duration {
    let rank = ((sorted.len() as f64) * p).ceil() as usize;
    sorted[rank.clamp(1, sorted.len()) - 1]
}

fn ms(d: Duration) -> f64 {
    d.as_secs_f64() * 1000.0
}

fn measure(core: &Core, terms: &[&str], scope: SearchScope) -> (Vec<Duration>, usize) {
    let mut samples = Vec::with_capacity(terms.len() * ROUNDS);
    let mut max_hits = 0;
    for _ in 0..ROUNDS {
        for term in terms {
            let start = Instant::now();
            let hits = core.search(term, scope).unwrap();
            samples.push(start.elapsed());
            max_hits = max_hits.max(hits.len());
        }
    }
    samples.sort();
    (samples, max_hits)
}

#[test]
#[ignore = "benchmark: run with --release -- --ignored --nocapture"]
fn baseline_10k_search() {
    if cfg!(debug_assertions) {
        eprintln!("warning: debug build, numbers are not the baseline");
    }
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("bench.sqlite");

    let start = Instant::now();
    let batch = generate(&SeedSpec::benchmark());
    let generated = start.elapsed();
    let core = open(&path);
    let start = Instant::now();
    let ids = core.import(batch).unwrap();
    let imported = start.elapsed();
    let start = Instant::now();
    organize(&core, &ids);
    println!(
        "organize (areas, headings, tags, logbook): {:.1} ms",
        ms(start.elapsed())
    );
    drop(core);
    let size = std::fs::metadata(&path).unwrap().len()
        + std::fs::metadata(dir.path().join("bench.sqlite-wal"))
            .map(|m| m.len())
            .unwrap_or(0);
    println!(
        "seed: generate {:.1} ms, import+index {:.1} ms, db+wal {:.1} MiB",
        ms(generated),
        ms(imported),
        size as f64 / 1048576.0
    );

    // 冷：每个词都在新打开的连接上第一次查询（页缓存空，语句未预编译；OS 文件缓存仍热）。
    for (name, terms, scope) in [
        ("short/full", SHORT, SearchScope::Full),
        ("long/full", LONG, SearchScope::Full),
    ] {
        let mut cold: Vec<Duration> = terms
            .iter()
            .map(|term| {
                let core = open(&path);
                let start = Instant::now();
                core.search(term, scope).unwrap();
                start.elapsed()
            })
            .collect();
        cold.sort();
        println!(
            "cold {name:<16} p50 {:>7.2} ms  p95 {:>7.2} ms  (n={})",
            ms(percentile(&cold, 0.5)),
            ms(percentile(&cold, 0.95)),
            cold.len()
        );
    }

    let core = open(&path);
    for (name, terms, scope, target_ms) in [
        ("short/quick_find", SHORT, SearchScope::QuickFind, 50.0),
        ("long/quick_find", LONG, SearchScope::QuickFind, 50.0),
        ("short/full", SHORT, SearchScope::Full, 150.0),
        ("long/full", LONG, SearchScope::Full, 150.0),
    ] {
        let (samples, max_hits) = measure(&core, terms, scope);
        let p95 = percentile(&samples, 0.95);
        println!(
            "warm {name:<16} p50 {:>7.2} ms  p95 {:>7.2} ms  max {:>7.2} ms  (n={}, max hits {}, target p95 < {target_ms} ms: {})",
            ms(percentile(&samples, 0.5)),
            ms(p95),
            ms(*samples.last().unwrap()),
            samples.len(),
            max_hits,
            if ms(p95) < target_ms { "PASS" } else { "FAIL" }
        );
    }

    for term in SHORT.iter().chain(LONG) {
        let (samples, hits) = measure(&core, &[term], SearchScope::Full);
        println!(
            "  term {term:<12} full p50 {:>6.2} ms  hits {hits}",
            ms(percentile(&samples, 0.5))
        );
    }
}
