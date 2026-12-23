//! 主视图的 1 万条基线（N10）：`views::load_all` 每次把全部活动行读进来再在 Rust 里分视图。
//! 计时测试，默认忽略，用 Release 跑：
//!
//! ```sh
//! cargo test --release -p errand-core --test views_bench -- --ignored --nocapture
//! ```
//!
//! 只测核心查询（`Core::view`、`Core::sidebar`），不含 FFI 与绘制；冷 = 刚打开库后的第一次查询。

use std::time::{Duration, Instant};

use errand_core::seed::{generate, SeedSpec};
use errand_core::{Command, Core, FixedClock, ListKey, ListTarget, View, ViewKey, WhenInput};

const ROUNDS: usize = 30;

fn open(path: &std::path::Path) -> Core {
    Core::open(path, FixedClock::at("2026-12-18", "09:00")).unwrap()
}

fn ms(d: Duration) -> f64 {
    d.as_secs_f64() * 1000.0
}

fn percentile(sorted: &[Duration], p: f64) -> Duration {
    let rank = ((sorted.len() as f64) * p).ceil() as usize;
    sorted[rank.clamp(1, sorted.len()) - 1]
}

/// 种子之外再把数据摊到各个视图上：10 个领域（每个 2 个项目、200 个任务），500 个今天、
/// 500 个散在未来两个月、2000 个完成入日志。返回 (一个项目, 一个领域)。
fn spread(core: &Core, ids: &[String]) -> (String, String) {
    let spec = SeedSpec::benchmark();
    let (projects, todos) = ids.split_at(spec.projects);
    let mut areas = Vec::new();
    for n in 0..10 {
        areas.push(
            core.execute(Command::CreateArea {
                title: format!("领域 {n}"),
            })
            .unwrap()
            .created_id()
            .unwrap(),
        );
    }
    for (n, p) in projects.iter().take(20).enumerate() {
        core.execute(Command::Move {
            ids: vec![p.clone()],
            to: ListTarget::Area(areas[n % 10].clone()),
        })
        .unwrap();
    }
    for p in projects {
        for k in 0..2 {
            core.execute(Command::CreateHeading {
                project: p.clone(),
                title: format!("阶段 {k}"),
            })
            .unwrap();
        }
    }
    // 种子里无项目的任务在收件箱：挑一部分放进领域、今天、以后的日子。
    let loose: Vec<&String> = todos
        .iter()
        .filter(|t| core.item(t).unwrap().project_id.is_none())
        .collect();
    let mut it = loose.into_iter();
    for a in &areas {
        let batch: Vec<String> = it.by_ref().take(200).cloned().collect();
        core.execute(Command::Move {
            ids: batch,
            to: ListTarget::Area(a.clone()),
        })
        .unwrap();
    }
    let today: Vec<String> = todos.iter().step_by(19).take(500).cloned().collect();
    core.execute(Command::SetWhen {
        ids: today,
        when: WhenInput::Today,
    })
    .unwrap();
    for (n, t) in todos.iter().skip(7).step_by(17).take(500).enumerate() {
        core.execute(Command::SetWhen {
            ids: vec![t.clone()],
            when: WhenInput::On(format!("2027-{:02}-{:02}", 1 + n % 2, 1 + n % 28)),
        })
        .unwrap();
    }
    let done: Vec<String> = todos.iter().skip(3).step_by(5).cloned().collect();
    core.set_log_mode(errand_core::LogMode::Immediate).unwrap();
    core.execute(Command::Complete { ids: done }).unwrap();
    (projects[0].clone(), areas[0].clone())
}

#[test]
#[ignore = "benchmark: run with --release -- --ignored --nocapture"]
fn baseline_10k_views() {
    if cfg!(debug_assertions) {
        eprintln!("warning: debug build, numbers are not the baseline");
    }
    let dir = tempfile::tempdir().unwrap();
    let path = dir.path().join("bench.sqlite");
    let core = open(&path);
    let start = Instant::now();
    let ids = core.import(generate(&SeedSpec::benchmark())).unwrap();
    let (project, area) = spread(&core, &ids);
    println!("seed + spread: {:.0} ms", ms(start.elapsed()));
    drop(core);
    // 留一份种子库给 EXPLAIN QUERY PLAN 用（N10 报告）。
    if let Ok(keep) = std::env::var("ERRAND_BENCH_KEEP") {
        std::fs::copy(&path, keep).unwrap();
    }

    type Query = Box<dyn Fn(&Core) -> usize>;
    let view = |key: ViewKey| -> Query {
        Box::new(move |c: &Core| {
            c.view(&key)
                .unwrap()
                .sections
                .iter()
                .map(|s| s.rows.len())
                .sum()
        })
    };
    let queries: Vec<(&str, Query)> = vec![
        ("today", view(ViewKey::System(View::Today))),
        ("upcoming", view(ViewKey::System(View::Upcoming))),
        ("anytime", view(ViewKey::System(View::Anytime))),
        ("project", view(ViewKey::List(ListKey::Project(project)))),
        ("area", view(ViewKey::List(ListKey::Area(area)))),
        (
            "sidebar",
            Box::new(|c: &Core| c.sidebar().unwrap().projects.len()),
        ),
    ];

    for (name, q) in &queries {
        // 冷：每轮新开一个连接，第一次查询（页缓存空、语句未预编译；OS 文件缓存仍热）。
        let mut cold: Vec<Duration> = (0..5)
            .map(|_| {
                let core = open(&path);
                let start = Instant::now();
                q(&core);
                start.elapsed()
            })
            .collect();
        cold.sort();
        let core = open(&path);
        let rows = q(&core);
        let mut warm: Vec<Duration> = (0..ROUNDS)
            .map(|_| {
                let start = Instant::now();
                q(&core);
                start.elapsed()
            })
            .collect();
        warm.sort();
        println!(
            "{name:<9} rows {rows:>5}  cold p50 {:>7.2} ms  warm p50 {:>7.2} ms  p95 {:>7.2} ms",
            ms(percentile(&cold, 0.5)),
            ms(percentile(&warm, 0.5)),
            ms(percentile(&warm, 0.95)),
        );
    }
}
