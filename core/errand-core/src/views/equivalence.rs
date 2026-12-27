//! N11 的关键测试：随机生成的库上，每个视图走新路径（按视图的 SQL 先缩小候选）和旧路径
//! （`legacy`，整库 `load_all` 再在 Rust 里筛）结果完全一样：ID、顺序、每一行的每个字段、分组，
//! 侧边栏、所有项目、标签页、搜索页、排序列表和 DayClock 的成员快照也一样。

use proptest::prelude::*;

use super::legacy;
use crate::{
    Command, Core, CreateTarget, DayStep, ListKey, ListQuery, ListTarget, LogMode, ManualClock,
    NewTodo, OrderList, PageKey, RepeatMode, RepeatSpec, SearchScope, SystemEvent, View, ViewKey,
    WhenInput,
};

const D: &str = "2026-12-18";

/// 一步随机操作：数字是下标，执行时对已有的对象取模。
#[derive(Debug, Clone)]
enum Op {
    Todo(u8, u8),
    Project(u8),
    Area,
    Heading(u8),
    When(u8, u8),
    Shift(u8, bool),
    Deadline(u8, u8),
    Complete(u8),
    Cancel(u8),
    Reopen(u8),
    Log,
    Move(u8, u8),
    Delete(u8),
    Restore(u8),
    Tag(u8, u8),
    TagArea(u8, u8),
    Checklist(u8, bool),
    Repeat(u8, bool),
    Reminder(u8),
    ArchiveHeading(u8),
    Reorder(u8),
    Tombstone(u8),
    LogMode(u8),
    Day,
}

fn op() -> impl Strategy<Value = Op> {
    let i = any::<u8>();
    prop_oneof![
        6 => (i, i).prop_map(|(a, b)| Op::Todo(a, b)),
        2 => i.prop_map(Op::Project),
        1 => Just(Op::Area),
        2 => i.prop_map(Op::Heading),
        4 => (i, i).prop_map(|(a, b)| Op::When(a, b)),
        1 => (i, any::<bool>()).prop_map(|(a, b)| Op::Shift(a, b)),
        2 => (i, i).prop_map(|(a, b)| Op::Deadline(a, b)),
        2 => i.prop_map(Op::Complete),
        1 => i.prop_map(Op::Cancel),
        1 => i.prop_map(Op::Reopen),
        1 => Just(Op::Log),
        3 => (i, i).prop_map(|(a, b)| Op::Move(a, b)),
        2 => i.prop_map(Op::Delete),
        1 => i.prop_map(Op::Restore),
        3 => (i, i).prop_map(|(a, b)| Op::Tag(a, b)),
        1 => (i, i).prop_map(|(a, b)| Op::TagArea(a, b)),
        2 => (i, any::<bool>()).prop_map(|(a, b)| Op::Checklist(a, b)),
        1 => (i, any::<bool>()).prop_map(|(a, b)| Op::Repeat(a, b)),
        1 => i.prop_map(Op::Reminder),
        1 => i.prop_map(Op::ArchiveHeading),
        1 => i.prop_map(Op::Reorder),
        1 => i.prop_map(Op::Tombstone),
        1 => i.prop_map(Op::LogMode),
        1 => Just(Op::Day),
    ]
}

/// 正在建的库：建出来的对象 ID。
struct Lib {
    core: Core,
    clock: ManualClock,
    day: i64,
    items: Vec<String>,
    projects: Vec<String>,
    areas: Vec<String>,
    headings: Vec<String>,
    tags: Vec<String>,
}

fn pick(v: &[String], n: u8) -> Option<&String> {
    (!v.is_empty()).then(|| &v[n as usize % v.len()])
}

/// 今天前后的日子：过去、今天、明天、一周内、一个月后、两个月后。
fn near(today: &str, n: u8) -> String {
    let base = crate::date::Day::parse(today).unwrap();
    let offsets = [-30, -3, -1, 0, 0, 1, 2, 5, 7, 8, 20, 45, 70];
    base.add_days(offsets[n as usize % offsets.len()])
        .to_string()
}

impl Lib {
    fn new() -> Self {
        let clock = ManualClock::new(D);
        let core = Core::open_in_memory(clock.clone()).unwrap();
        core.set_log_mode(LogMode::Manual).unwrap();
        let mut lib = Lib {
            core,
            clock,
            day: 0,
            items: Vec::new(),
            projects: Vec::new(),
            areas: Vec::new(),
            headings: Vec::new(),
            tags: Vec::new(),
        };
        for (title, parent) in [("工作", None), ("家", None), ("紧急", Some(0usize))] {
            let parent = parent.map(|n| lib.tags[n].clone());
            let id = lib
                .core
                .execute(Command::CreateTag {
                    title: title.into(),
                    parent,
                })
                .unwrap()
                .created_id()
                .unwrap();
            lib.tags.push(id);
        }
        lib
    }

    fn today(&self) -> String {
        self.core.clock.today()
    }

    fn command(&mut self, op: &Op) -> Option<Command> {
        let item = |n: &u8| pick(&self.items, *n).cloned();
        let ids = |n: &u8| item(n).map(|i| vec![i]);
        let today = self.today();
        Some(match op {
            Op::Todo(n, t) => {
                let target = match t % 9 {
                    0 => CreateTarget::Inbox,
                    1 => CreateTarget::Today,
                    2 => CreateTarget::Evening,
                    3 => CreateTarget::Upcoming,
                    4 => CreateTarget::Anytime,
                    5 => CreateTarget::Someday,
                    6 => CreateTarget::Area(pick(&self.areas, *n)?.clone()),
                    7 => CreateTarget::Project(pick(&self.projects, *n)?.clone()),
                    _ => CreateTarget::Heading(pick(&self.headings, *n)?.clone()),
                };
                let new = NewTodo {
                    title: format!("任务 {n} report"),
                    notes: if n % 3 == 0 {
                        "备注 report".into()
                    } else {
                        String::new()
                    },
                    target,
                    after: None,
                };
                // 四个里有一个是注（N31）：计数、进度和成员的规则两条路径要一致。
                if n % 4 == 1 {
                    Command::CreateNote(new)
                } else {
                    Command::Create(new)
                }
            }
            Op::Project(n) => Command::CreateProject {
                title: format!("项目 {n} report"),
                notes: String::new(),
                area: if n % 2 == 0 {
                    pick(&self.areas, *n).cloned()
                } else {
                    None
                },
            },
            Op::Area => Command::CreateArea {
                title: format!("领域 {}", self.areas.len()),
            },
            Op::Heading(n) => Command::CreateHeading {
                project: pick(&self.projects, *n)?.clone(),
                title: format!("分组 {n}"),
            },
            Op::When(n, w) => Command::SetWhen {
                ids: ids(n)?,
                when: match w % 6 {
                    0 => WhenInput::Today,
                    1 => WhenInput::Evening,
                    2 => WhenInput::Anytime,
                    3 => WhenInput::Someday,
                    _ => WhenInput::On(near(&today, *w / 6)),
                },
            },
            Op::Shift(n, fwd) => Command::ShiftWhen {
                ids: ids(n)?,
                step: if *fwd {
                    DayStep::NextDay
                } else {
                    DayStep::PrevDay
                },
            },
            Op::Deadline(n, d) => {
                if d % 5 == 0 {
                    Command::ClearDeadline { ids: ids(n)? }
                } else {
                    Command::SetDeadline {
                        ids: ids(n)?,
                        deadline: near(&today, *d),
                    }
                }
            }
            Op::Complete(n) => Command::Complete { ids: ids(n)? },
            Op::Cancel(n) => Command::Cancel { ids: ids(n)? },
            Op::Reopen(n) => Command::Reopen { ids: ids(n)? },
            Op::Log => Command::LogCompleted,
            Op::Move(n, t) => Command::Move {
                ids: ids(n)?,
                to: match t % 6 {
                    0 => ListTarget::Inbox,
                    1 => ListTarget::NoList,
                    2 => ListTarget::Area(pick(&self.areas, *t)?.clone()),
                    3 | 4 => ListTarget::Project(pick(&self.projects, *t)?.clone()),
                    _ => ListTarget::Heading(pick(&self.headings, *t)?.clone()),
                },
            },
            Op::Delete(n) => Command::Delete { ids: ids(n)? },
            Op::Restore(n) => Command::Restore {
                ids: ids(n)?,
                to: None,
            },
            Op::Tag(n, t) => Command::SetTags {
                ids: ids(n)?,
                add: vec![pick(&self.tags, *t)?.clone()],
                remove: vec![],
            },
            Op::TagArea(n, t) => Command::SetTags {
                ids: vec![pick(&self.areas, *n)?.clone()],
                add: vec![pick(&self.tags, *t)?.clone()],
                remove: vec![],
            },
            Op::Checklist(n, done) => {
                let item = item(n)?;
                if *done {
                    // 勾第一项；单数的再删掉最后一项（删掉的清单项不算进计数）。
                    let list = self.core.checklist(&item).ok()?;
                    if n % 2 == 1 && list.len() > 1 {
                        Command::DeleteChecklist {
                            id: list.last()?.id.clone(),
                        }
                    } else {
                        Command::ToggleChecklist {
                            id: list.first()?.id.clone(),
                        }
                    }
                } else {
                    Command::AddChecklist {
                        item,
                        after: None,
                        titles: vec!["一".into(), "二".into()],
                    }
                }
            }
            Op::Repeat(n, after) => Command::SetRepeat {
                id: item(n)?,
                spec: RepeatSpec {
                    mode: if *after {
                        RepeatMode::AfterCompletion
                    } else {
                        RepeatMode::Schedule
                    },
                    rrule: "FREQ=DAILY;INTERVAL=3".into(),
                    anchor: Some(near(&today, *n)),
                    lead_days: None,
                    reminder_time: None,
                },
            },
            Op::Reminder(n) => Command::SetReminder {
                ids: ids(n)?,
                time: "09:30".into(),
            },
            Op::ArchiveHeading(n) => Command::ArchiveHeading {
                id: pick(&self.headings, *n)?.clone(),
                remaining: Some(crate::Remaining::CompleteAll),
            },
            Op::Reorder(n) => Command::Nudge {
                ids: ids(n)?,
                list: OrderList::Anytime,
                direction: crate::Nudge::Top,
            },
            Op::Tombstone(_) | Op::LogMode(_) | Op::Day => return None,
        })
    }

    fn apply(&mut self, op: &Op) {
        match op {
            Op::Tombstone(n) => {
                if let Some(id) = pick(&self.items, *n) {
                    self.core.debug_tombstone(id).unwrap();
                }
                return;
            }
            Op::LogMode(n) => {
                let mode = [LogMode::Immediate, LogMode::NextDay, LogMode::Manual][*n as usize % 3];
                self.core.set_log_mode(mode).unwrap();
                return;
            }
            Op::Day => {
                self.day += 1;
                let d = crate::date::Day::parse(D).unwrap().add_days(self.day);
                self.clock.set(&d.to_string());
                self.core.notify_system_event(SystemEvent::Tick).unwrap();
                return;
            }
            _ => {}
        }
        let Some(command) = self.command(op) else {
            return;
        };
        // 不合法的随机组合（模板里再设重复、往模板里移……）被拒绝，什么都不写：跳过。
        let Ok(outcome) = self.core.execute(command) else {
            return;
        };
        if let Some(id) = outcome.created_id() {
            match op {
                Op::Todo(..) => self.items.push(id),
                Op::Project(_) => {
                    self.projects.push(id.clone());
                    self.items.push(id);
                }
                Op::Area => self.areas.push(id),
                Op::Heading(_) => self.headings.push(id),
                _ => {}
            }
        }
    }
}

/// 一个库此刻能读出来的一切，Debug 打成文本。
fn snapshot(lib: &Lib) -> Vec<String> {
    let core = &lib.core;
    let mut out = Vec::new();
    let mut keys: Vec<ViewKey> = View::ALL.iter().map(|v| ViewKey::System(*v)).collect();
    keys.extend(
        lib.areas
            .iter()
            .map(|a| ViewKey::List(ListKey::Area(a.clone()))),
    );
    keys.extend(
        lib.projects
            .iter()
            .map(|p| ViewKey::List(ListKey::Project(p.clone()))),
    );
    keys.extend(
        lib.headings
            .iter()
            .map(|h| ViewKey::List(ListKey::Heading(h.clone()))),
    );
    for key in &keys {
        out.push(format!("view {key:?} {:?}", core.view(key)));
        for hide_later in [false, true] {
            out.push(format!(
                "page {key:?} {hide_later} {:?}",
                core.list_page(&ListQuery {
                    key: PageKey::View(key.clone()),
                    tag: lib.tags.first().cloned(),
                    hide_later,
                })
            ));
        }
    }
    for tag in &lib.tags {
        out.push(format!(
            "tag {tag} {:?}",
            core.list_page(&ListQuery {
                key: PageKey::Tag(tag.clone()),
                tag: None,
                hide_later: false,
            })
        ));
    }
    let mut lists = vec![
        OrderList::Today,
        OrderList::Evening,
        OrderList::Inbox,
        OrderList::Anytime,
        OrderList::Someday,
        OrderList::AnytimeGroup(None),
        OrderList::SomedayGroup(None),
    ];
    lists.extend(lib.areas.iter().map(|a| OrderList::Area(a.clone())));
    lists.extend(lib.projects.iter().map(|p| OrderList::Project(p.clone())));
    lists.extend(lib.headings.iter().map(|h| OrderList::Heading(h.clone())));
    lists.extend(
        lib.projects
            .iter()
            .map(|p| OrderList::AnytimeGroup(Some(ListKey::Project(p.clone())))),
    );
    lists.extend(
        lib.areas
            .iter()
            .map(|a| OrderList::SomedayGroup(Some(ListKey::Area(a.clone())))),
    );
    let today = crate::views::parse_day(&lib.today()).unwrap();
    for list in &lists {
        out.push(format!(
            "ordered {list:?} {:?}",
            crate::views::ordered(core.store.conn(), list, today).map_err(|e| e.to_string())
        ));
    }
    out.push(format!("sidebar {:?}", core.sidebar()));
    out.push(format!("projects {:?}", core.all_projects()));
    out.push(format!("deadlines {:?}", core.deadlines()));
    out.push(format!("repeating {:?}", core.repeating_list()));
    out.push(format!("templates {:?}", core.repeat_templates()));
    for q in ["report", "备注", "任务"] {
        out.push(format!(
            "search {q} {:?}",
            core.search_page(q, SearchScope::Full, None)
        ));
        out.push(format!(
            "search {q} tag {:?}",
            core.search_page(q, SearchScope::Full, lib.tags.first().map(String::as_str))
        ));
    }
    for id in &lib.items {
        out.push(format!("item {id} {:?}", core.item(id)));
    }
    out.push(format!("tag_states {:?}", core.tag_states(&lib.items)));
    // DayClock 的成员快照：今天和前后几天（跨日、回拨）。
    for offset in [-1, 0, 1, 8] {
        let day = today.add_days(offset);
        let mut m: Vec<_> = crate::views::all_memberships(core.store.conn(), day)
            .unwrap()
            .into_iter()
            .collect();
        m.sort_by(|a, b| a.0.cmp(&b.0));
        out.push(format!("memberships {day} {m:?}"));
    }
    out
}

/// 同一个库，旧路径和新路径的快照；不同时指出第一处不同。
fn compare(lib: &Lib) -> Result<(), TestCaseError> {
    legacy::set(true);
    let old = snapshot(lib);
    legacy::set(false);
    let new = snapshot(lib);
    prop_assert_eq!(old.len(), new.len());
    for (o, n) in old.iter().zip(&new) {
        prop_assert_eq!(o, n);
    }
    Ok(())
}

proptest! {
    #![proptest_config(ProptestConfig { cases: 96, ..ProptestConfig::default() })]

    #[test]
    fn every_view_reads_the_same_as_the_load_all_path(ops in prop::collection::vec(op(), 20..120)) {
        let mut lib = Lib::new();
        for op in &ops {
            lib.apply(op);
        }
        compare(&lib)?;
        // 再往后走几天：开始日到了、截止日过了、下一天归档、重复补生成。
        for n in [1, 6, 40] {
            let d = crate::date::Day::parse(&lib.today()).unwrap().add_days(n);
            lib.clock.set(&d.to_string());
            compare(&lib)?;
            lib.core.notify_system_event(SystemEvent::Launch).unwrap();
            compare(&lib)?;
        }
    }
}

/// 一个手写的库，覆盖随机组合不容易同时碰到的情况：领域里的项目里的分组、继承标签、模板项目和
/// 它的子任务、已关闭的项目里入了日志的任务、回收的项目和它的子项、今晚、到期优先的休眠项。
#[test]
fn a_hand_built_library_reads_the_same_on_both_paths() {
    let mut lib = Lib::new();
    let ops = [
        Op::Area,
        Op::Area,
        Op::Project(0),
        Op::Project(1),
        Op::Project(2),
        Op::Project(4),
        Op::Heading(0),
        Op::Heading(1),
        Op::Heading(2),
    ];
    for op in &ops {
        lib.apply(op);
    }
    for n in 0..60u8 {
        lib.apply(&Op::Todo(n, n));
    }
    for n in 0..60u8 {
        lib.apply(&Op::When(n.wrapping_mul(7), n));
        lib.apply(&Op::Deadline(n.wrapping_mul(11), n.wrapping_mul(3)));
        lib.apply(&Op::Tag(n.wrapping_mul(13), n));
        if n % 4 == 0 {
            lib.apply(&Op::Checklist(n, false));
            lib.apply(&Op::Checklist(n, true));
        }
    }
    lib.apply(&Op::TagArea(0, 1));
    lib.apply(&Op::TagArea(1, 0));
    lib.apply(&Op::Tag(0, 2));
    lib.apply(&Op::Repeat(1, false));
    lib.apply(&Op::Repeat(5, true));
    lib.apply(&Op::Complete(2));
    lib.apply(&Op::Complete(9));
    lib.apply(&Op::Log);
    lib.apply(&Op::Delete(3));
    lib.apply(&Op::Delete(14));
    lib.apply(&Op::Tombstone(20));
    lib.apply(&Op::ArchiveHeading(1));
    lib.apply(&Op::Day);
    compare(&lib).unwrap();
    lib.apply(&Op::Day);
    lib.apply(&Op::Day);
    compare(&lib).unwrap();
}

/// 项目已入日志、里面重开了一个任务：这个任务还是活动的（在项目列表里），项目不是。标签页的筛选条
/// 只能从任务经父项目找到领域的标签（瘦行的 `parent_area`）。随机生成碰不到：关闭有未完成子项的项目要带
/// `remaining`，子项跟着关。
#[test]
fn a_reopened_task_in_a_logged_area_project_keeps_the_area_tag_in_the_tag_bar() {
    let lib = Lib::new();
    let core = &lib.core;
    let run = |c: Command| core.execute(c).unwrap().created_id();
    let area = run(Command::CreateArea {
        title: "家".into()
    })
    .unwrap();
    run(Command::SetTags {
        ids: vec![area.clone()],
        add: vec![lib.tags[1].clone()],
        remove: vec![],
    });
    let project = run(Command::CreateProject {
        title: "搬家".into(),
        notes: String::new(),
        area: Some(area),
    })
    .unwrap();
    let todo = run(Command::Create(NewTodo {
        title: "装箱".into(),
        target: CreateTarget::Project(project.clone()),
        ..NewTodo::default()
    }))
    .unwrap();
    run(Command::Close {
        ids: vec![project.clone()],
        status: crate::ItemStatus::Completed,
        remaining: Some(crate::Remaining::CompleteAll),
    });
    run(Command::LogCompleted);
    run(Command::Reopen { ids: vec![todo] });
    let mut lib = lib;
    lib.projects.push(project);
    compare(&lib).unwrap();
    let page = lib
        .core
        .list_page(&ListQuery {
            key: PageKey::Tag(lib.tags[0].clone()),
            tag: None,
            hide_later: false,
        })
        .unwrap();
    assert_eq!(page.tags, vec![lib.tags[1].clone()]);
}

/// 小视图只读自己的行（N11）：1000 个任务的库里，项目、领域、分组、收件箱、垃圾箱、今天读进来的完整行
/// （带清单计数、标签的那种）不超过视图里的行数加上少量父项目；侧边栏和成员快照一行完整行都不读。
#[test]
fn small_views_read_only_their_own_rows() {
    let clock = ManualClock::new(D);
    let core = Core::open_in_memory(clock).unwrap();
    let ids = core
        .import(crate::seed::generate(&crate::seed::SeedSpec {
            seed: 7,
            todos: 1000,
            projects: 10,
        }))
        .unwrap();
    let project = ids[0].clone();
    let area = core
        .execute(Command::CreateArea {
            title: "领域".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let loose: Vec<String> = ids[10..]
        .iter()
        .filter(|t| core.item(t).unwrap().project_id.is_none())
        .take(20)
        .cloned()
        .collect();
    core.execute(Command::Move {
        ids: loose[..10].to_vec(),
        to: ListTarget::Area(area.clone()),
    })
    .unwrap();
    core.execute(Command::SetWhen {
        ids: loose[10..].to_vec(),
        when: WhenInput::Today,
    })
    .unwrap();
    let heading = core
        .execute(Command::CreateHeading {
            project: project.clone(),
            title: "分组".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let rows = |key: ViewKey| -> (usize, usize) {
        super::reset_full_rows();
        let n: usize = core
            .view(&key)
            .unwrap()
            .sections
            .iter()
            .map(|s| s.rows.len())
            .sum();
        (n, super::full_rows())
    };
    for key in [
        ViewKey::List(ListKey::Project(project.clone())),
        ViewKey::List(ListKey::Area(area.clone())),
        ViewKey::List(ListKey::Heading(heading.clone())),
        ViewKey::System(View::Today),
        ViewKey::System(View::Trash),
    ] {
        let (shown, read) = rows(key.clone());
        assert!(
            read <= shown + 50,
            "{key:?}: {shown} rows shown, {read} full rows read"
        );
    }
    super::reset_full_rows();
    core.sidebar().unwrap();
    crate::views::all_memberships(core.store.conn(), crate::views::parse_day(D).unwrap()).unwrap();
    assert_eq!(
        super::full_rows(),
        0,
        "sidebar and memberships read slim rows"
    );
}
