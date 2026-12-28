//! 主视图的 1 万条基线（N10；N11 起每个视图只读自己的候选行，见 N11 报告）。
//! 计时测试，默认忽略，用 Release 跑：
//!
//! ```sh
//! cargo test --release -p errand-core --test views_bench -- --ignored --nocapture
//! ```
//!
//! 只测核心查询（`Core::view`、`Core::sidebar`），不含 FFI 与绘制；冷 = 刚打开库后的第一次查询。

use std::time::{Duration, Instant};

use errand_core::seed::{generate, SeedSpec};
use errand_core::{
    Clock, Command, Core, FixedClock, ListKey, ListQuery, ListTarget, ManualClock, PageKey,
    SystemEvent, View, ViewKey, WhenInput,
};

const ROUNDS: usize = 30;

/// 热测的轮数；`ERRAND_BENCH_ROUNDS` 可以调大，给采样器（`sample`）留时间。
fn rounds() -> usize {
    std::env::var("ERRAND_BENCH_ROUNDS")
        .ok()
        .and_then(|n| n.parse().ok())
        .unwrap_or(ROUNDS)
}

fn open(path: &std::path::Path) -> Core {
    Core::open(path, FixedClock::at("2026-12-18", "09:00")).unwrap()
}

fn open_at(path: &std::path::Path, clock: &ManualClock) -> Core {
    Core::open(path, clock.clone()).unwrap()
}

fn ms(d: Duration) -> f64 {
    d.as_secs_f64() * 1000.0
}

fn percentile(sorted: &[Duration], p: f64) -> Duration {
    let rank = ((sorted.len() as f64) * p).ceil() as usize;
    sorted[rank.clamp(1, sorted.len()) - 1]
}

/// 种子之外再把数据摊到各个视图上：10 个领域（每个 2 个项目、200 个任务），500 个今天、
/// 500 个散在未来两个月、2000 个完成入日志。N11 加上：300 个某天，一个标签打在一个领域和 300 个任务上，
/// 第一个项目的 30 个任务放进它的第一个分组，200 个任务进垃圾箱。
struct Spread {
    project: String,
    area: String,
    heading: String,
    tag: String,
}

fn spread(core: &Core, ids: &[String]) -> Spread {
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
    let mut first_heading = None;
    for p in projects {
        for k in 0..2 {
            let h = core
                .execute(Command::CreateHeading {
                    project: p.clone(),
                    title: format!("阶段 {k}"),
                })
                .unwrap()
                .created_id()
                .unwrap();
            first_heading.get_or_insert(h);
        }
    }
    let heading = first_heading.unwrap();
    let in_project: Vec<String> = todos
        .iter()
        .filter(|t| core.item(t).unwrap().project_id.as_deref() == Some(projects[0].as_str()))
        .take(30)
        .cloned()
        .collect();
    core.execute(Command::Move {
        ids: in_project,
        to: ListTarget::Heading(heading.clone()),
    })
    .unwrap();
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
    let someday: Vec<String> = todos
        .iter()
        .skip(11)
        .step_by(29)
        .take(300)
        .cloned()
        .collect();
    core.execute(Command::SetWhen {
        ids: someday,
        when: WhenInput::Someday,
    })
    .unwrap();
    let done: Vec<String> = todos.iter().skip(3).step_by(5).cloned().collect();
    core.set_log_mode(errand_core::LogMode::Immediate).unwrap();
    core.execute(Command::Complete { ids: done }).unwrap();
    let tag = core
        .execute(Command::CreateTag {
            title: "工作".into(),
            parent: None,
        })
        .unwrap()
        .created_id()
        .unwrap();
    let mut tagged: Vec<String> = todos
        .iter()
        .skip(1)
        .step_by(31)
        .take(300)
        .cloned()
        .collect();
    tagged.push(areas[0].clone());
    core.execute(Command::SetTags {
        ids: tagged,
        add: vec![tag.clone()],
        remove: vec![],
    })
    .unwrap();
    let trashed: Vec<String> = todos
        .iter()
        .skip(2)
        .step_by(47)
        .take(200)
        .cloned()
        .collect();
    core.execute(Command::Delete { ids: trashed }).unwrap();
    Spread {
        project: projects[0].clone(),
        area: areas[0].clone(),
        heading,
        tag,
    }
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
    let Spread {
        project,
        area,
        heading,
        tag,
    } = spread(&core, &ids);
    println!("seed + spread: {:.0} ms", ms(start.elapsed()));
    drop(core);
    // 留一份种子库给 EXPLAIN QUERY PLAN 用（N10 报告）。
    if let Ok(keep) = std::env::var("ERRAND_BENCH_KEEP") {
        std::fs::copy(&path, keep).unwrap();
    }

    let clock = ManualClock::new("2026-12-18");
    let shared = clock.clone();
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
        ("someday", view(ViewKey::System(View::Someday))),
        ("inbox", view(ViewKey::System(View::Inbox))),
        ("logbook", view(ViewKey::System(View::Logbook))),
        ("trash", view(ViewKey::System(View::Trash))),
        ("project", view(ViewKey::List(ListKey::Project(project)))),
        ("area", view(ViewKey::List(ListKey::Area(area)))),
        ("heading", view(ViewKey::List(ListKey::Heading(heading)))),
        (
            "tag",
            Box::new(move |c: &Core| {
                c.list_page(&ListQuery {
                    key: PageKey::Tag(tag.clone()),
                    tags: Vec::new(),
                    hide_later: false,
                })
                .unwrap()
                .sections
                .iter()
                .map(|s| s.rows.len())
                .sum()
            }),
        ),
        (
            "projects",
            Box::new(|c: &Core| {
                c.all_projects()
                    .unwrap()
                    .sections
                    .iter()
                    .map(|s| s.rows.len())
                    .sum()
            }),
        ),
        (
            "sidebar",
            Box::new(|c: &Core| c.sidebar().unwrap().projects.len()),
        ),
        // DayClock 的启动检查，同一天（N32 之前也做两次全部成员快照），返回归档数。
        (
            "dayclock",
            Box::new(|c: &Core| {
                c.notify_system_event(SystemEvent::Launch)
                    .unwrap()
                    .archived
                    .len()
            }),
        ),
        // 真的跨日：每次在 12-18 和 1 月 4 日之间换一次「今天」，返回通知里的项数（种子把日期摊在前后几十天）。
        (
            "nextday",
            Box::new(move |c: &Core| {
                let clock = &shared;
                let day = if clock.today() == "2026-12-18" {
                    "2027-01-04"
                } else {
                    "2026-12-18"
                };
                clock.set(day);
                let changed = std::sync::Arc::new(std::sync::atomic::AtomicUsize::new(0));
                let seen = changed.clone();
                c.subscribe(Box::new(move |change| {
                    seen.store(change.ids.len(), std::sync::atomic::Ordering::Relaxed)
                }));
                c.notify_system_event(SystemEvent::Tick).unwrap();
                changed.load(std::sync::atomic::Ordering::Relaxed)
            }),
        ),
    ];

    // 只跑一项：`ERRAND_BENCH_ONLY=anytime`。
    let only = std::env::var("ERRAND_BENCH_ONLY").ok();
    for (name, q) in &queries {
        if only.as_deref().is_some_and(|o| o != *name) {
            continue;
        }
        // 冷：每轮新开一个连接，第一次查询（页缓存空、语句未预编译；OS 文件缓存仍热）。
        let mut cold: Vec<Duration> = (0..5)
            .map(|_| {
                let core = open_at(&path, &clock);
                let start = Instant::now();
                q(&core);
                start.elapsed()
            })
            .collect();
        cold.sort();
        let core = open_at(&path, &clock);
        let rows = q(&core);
        let mut warm: Vec<Duration> = (0..rounds())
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
