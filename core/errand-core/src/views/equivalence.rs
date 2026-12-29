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
    RestoreHeading(u8),
    CloseProject(u8),
    ToNote(u8),
    ToTodo(u8),
    /// 排序（N48）：项、列表、放法。放法覆盖 `ordering` 的每条分支：两邻居之间插值、
    /// 把间隔挤到 `MIN_GAP` 以下触发重排、列表两端、邻居还没排过（`today_order` 是 NULL）。
    Reorder(u8, u8, u8),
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
        1 => i.prop_map(Op::RestoreHeading),
        1 => i.prop_map(Op::CloseProject),
        2 => i.prop_map(Op::ToNote),
        1 => i.prop_map(Op::ToTodo),
        4 => (i, i, i).prop_map(|(a, b, c)| Op::Reorder(a, b, c)),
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
            Op::RestoreHeading(n) => Command::RestoreHeading {
                id: pick(&self.headings, *n)?.clone(),
            },
            // 连同剩下的任务一起完成；里面的注留着、收起来（N31）。
            Op::CloseProject(n) => Command::Close {
                ids: vec![pick(&self.projects, *n)?.clone()],
                status: crate::ItemStatus::Completed,
                remaining: Some(crate::Remaining::CompleteAll),
            },
            Op::ToNote(n) => Command::ConvertToNote { ids: ids(n)? },
            Op::ToTodo(n) => Command::ConvertToTodo { ids: ids(n)? },
            Op::Reorder(..) | Op::Tombstone(_) | Op::LogMode(_) | Op::Day => return None,
        })
    }

    fn apply(&mut self, op: &Op) {
        match op {
            Op::Reorder(n, list, how) => {
                self.reorder(*n, *list, *how);
                return;
            }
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
                day_clock(self, SystemEvent::Tick);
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

    /// 随机选一个可排序列表：和 `snapshot` 里对照的那批一样。
    fn order_list(&self, n: u8) -> OrderList {
        let mut lists = vec![
            OrderList::Today,
            OrderList::Evening,
            OrderList::Inbox,
            OrderList::Anytime,
            OrderList::Someday,
            OrderList::AnytimeGroup(None),
            OrderList::SomedayGroup(None),
        ];
        lists.extend(self.areas.iter().map(|a| OrderList::Area(a.clone())));
        lists.extend(self.projects.iter().map(|p| OrderList::Project(p.clone())));
        lists.extend(self.headings.iter().map(|h| OrderList::Heading(h.clone())));
        lists.extend(
            self.projects
                .iter()
                .map(|p| OrderList::AnytimeGroup(Some(ListKey::Project(p.clone())))),
        );
        lists.extend(
            self.areas
                .iter()
                .map(|a| OrderList::SomedayGroup(Some(ListKey::Area(a.clone())))),
        );
        let len = lists.len();
        lists.into_iter().nth(n as usize % len).expect("有固定列表")
    }

    /// 这个列表此刻的成员和排序值（读不出来就跳过这一步，例如分组已归档）。
    fn ordered(&self, list: &OrderList) -> Option<Vec<(String, Option<f64>)>> {
        let today = crate::views::parse_day(&self.today()).ok()?;
        crate::views::ordered(self.core.store.conn(), list, today).ok()
    }

    /// 一步排序（N48）：真的下 `Nudge` / `Reorder`，再按 `place` 的契约核对落点。
    /// 光靠「两条读路径读出来一样」是拦不住排序算术的：算术改坏后存的值一样错，两条路径照样相等。
    /// 所以这里加的是绝对断言 —— 被移动的行必须真的落在指定的两个邻居之间。
    fn reorder(&mut self, n: u8, list: u8, how: u8) {
        let how = how % 8;
        // NULL 邻居只可能出现在今天/今晚：`today_order` 可空，别的排序列 NOT NULL。
        let list = match how {
            7 if list.is_multiple_of(2) => OrderList::Today,
            7 => OrderList::Evening,
            _ => self.order_list(list),
        };
        let Some(order) = self.ordered(&list) else {
            return;
        };
        // 挤间隔和 NULL 邻居这两步只挪一行，别的偶尔挪两行（批量拖拽）。
        let count = if how >= 6 || !n.is_multiple_of(3) || order.len() < 3 {
            1
        } else {
            2
        };
        if order.len() < count + 1 {
            return;
        }
        let from = (n as usize / 3) % (order.len() - count + 1);
        let moving: Vec<String> = order[from..from + count]
            .iter()
            .map(|(id, _)| id.clone())
            .collect();
        let rest: Vec<String> = order
            .iter()
            .map(|(id, _)| id.clone())
            .filter(|id| !moving.contains(id))
            .collect();
        match how {
            // ⌥⌘↑ ⌥⌘↓ ⌘↑ ⌘↓：两端能核对准确落点，挪一格只核对块完整与其余行顺序。
            0..=3 => {
                let direction = [
                    crate::Nudge::Top,
                    crate::Nudge::Bottom,
                    crate::Nudge::Up,
                    crate::Nudge::Down,
                ][how as usize];
                let command = Command::Nudge {
                    ids: moving.clone(),
                    list: list.clone(),
                    direction,
                };
                if self.core.execute(command).is_err() {
                    return;
                }
                let expect = match direction {
                    crate::Nudge::Top => Some((None, rest.first().cloned())),
                    crate::Nudge::Bottom => Some((rest.last().cloned(), None)),
                    _ => None,
                };
                self.assert_placed(&list, &moving, &rest, expect);
            }
            // 相邻两行之间：ordering 的插值分支。
            4 => {
                if rest.len() < 2 {
                    return;
                }
                let i = (n as usize / 5) % (rest.len() - 1);
                let (a, b) = (rest[i].clone(), rest[i + 1].clone());
                self.place(&list, moving, Some(a), Some(b), rest);
            }
            // 列表两端：上面没有邻居 / 下面没有邻居。
            5 => {
                if n.is_multiple_of(2) {
                    let b = rest.first().cloned();
                    self.place(&list, moving, None, b, rest);
                } else {
                    let a = rest.last().cloned();
                    self.place(&list, moving, a, None, rest);
                }
            }
            // 同一个间隔反复对半切：正确的实现挤到 MIN_GAP 就重排整个列表，
            // 不重排的会在几十步内用尽 f64 精度、出现同值，落点随之出错。
            6 => {
                // 要四行才挤得起来。随机库早期列表常常只有一两行：换到随时并补够，
                // 否则这一步什么都测不到（N48 第一轮就是这样漏掉 MIN_GAP 的）。
                let list = if order.len() >= 4 {
                    list
                } else {
                    OrderList::Anytime
                };
                let mut now = self.ordered(&list).unwrap_or_default();
                let mut k = 0u8;
                while now.len() < 4 && k < 6 {
                    self.apply(&Op::Todo(12 + 2 * k, 4)); // 随时
                    k += 1;
                    now = self.ordered(&list).unwrap_or_default();
                }
                if now.len() < 4 {
                    return;
                }
                let a = now[0].0.clone();
                let b = now[1].0.clone();
                let x = now[2].0.clone();
                let y = now[3].0.clone();
                for k in 0..30 + (n as usize % 20) {
                    let mover = if k % 2 == 0 { x.clone() } else { y.clone() };
                    let hi = if k == 0 {
                        b.clone()
                    } else if k % 2 == 1 {
                        x.clone()
                    } else {
                        y.clone()
                    };
                    let Some(now) = self.ordered(&list) else {
                        return;
                    };
                    let rest: Vec<String> = now
                        .iter()
                        .map(|(id, _)| id.clone())
                        .filter(|id| *id != mover)
                        .collect();
                    let ia = rest.iter().position(|id| *id == a);
                    let ib = rest.iter().position(|id| *id == hi);
                    let (Some(ia), Some(ib)) = (ia, ib) else {
                        return;
                    };
                    if ib != ia + 1 {
                        return;
                    }
                    self.place(
                        &list,
                        vec![mover.clone()],
                        Some(a.clone()),
                        Some(hi.clone()),
                        rest,
                    );
                    self.assert_gap(&list, &a, &mover, &hi);
                }
            }
            // 两个还没排过的行（today_order 是 NULL）之间落一行：ops 与 organize 两份副本
            // 原来就是在这里分歧的（N48）。NULL 排在今天组的最后，所以取末尾两行。
            7 => {
                let target = if list == OrderList::Today { 1 } else { 2 };
                let mut now = self.ordered(&list).unwrap_or_default();
                let mut k = 0u8;
                while now.len() < 3 && k < 6 {
                    self.apply(&Op::Todo(12 + 2 * k, target)); // 今天 / 今晚
                    k += 1;
                    now = self.ordered(&list).unwrap_or_default();
                }
                if now.len() < 3 {
                    return;
                }
                let mover = now[0].0.clone();
                let nulls = now
                    .iter()
                    .filter(|(id, v)| v.is_none() && *id != mover)
                    .count();
                if nulls < 2 {
                    // 造出「还没排过」的行：今天组里刚进来的行本来就是这个状态。
                    let picked: Vec<&String> = now
                        .iter()
                        .map(|(id, _)| id)
                        .filter(|id| **id != mover)
                        .take(2)
                        .collect();
                    if picked.len() < 2 {
                        return;
                    }
                    for id in picked {
                        self.core
                            .store
                            .conn()
                            .execute("UPDATE items SET today_order = NULL WHERE id = ?1", [id])
                            .unwrap();
                    }
                }
                let Some(now) = self.ordered(&list) else {
                    return;
                };
                if now.len() < 3 {
                    return;
                }
                let last = now.len() - 1;
                if now[last].1.is_some() || now[last - 1].1.is_some() {
                    return;
                }
                let (a, b) = (now[last - 1].0.clone(), now[last].0.clone());
                if a == mover || b == mover {
                    return;
                }
                let rest: Vec<String> = now
                    .iter()
                    .map(|(id, _)| id.clone())
                    .filter(|id| *id != mover)
                    .collect();
                self.place(&list, vec![mover], Some(a), Some(b), rest);
            }
            _ => unreachable!(),
        }
    }

    /// 下 `Reorder` 并核对落点；命令被拒（视图过期等）就什么都不核对。
    fn place(
        &mut self,
        list: &OrderList,
        moving: Vec<String>,
        after: Option<String>,
        before: Option<String>,
        rest: Vec<String>,
    ) {
        let command = Command::Reorder {
            ids: moving.clone(),
            list: list.clone(),
            after: after.clone(),
            before: before.clone(),
        };
        if self.core.execute(command).is_err() {
            return;
        }
        self.assert_placed(list, &moving, &rest, Some((after, before)));
    }

    /// `MIN_GAP` 的契约：插进去之后两侧留下的间隔都比 MIN_GAP 宽 —— 挤不下就该先重排整个列表。
    /// 落点断言拦不住把 MIN_GAP 改小（值再密也还是「在两个邻居之间」），只有间隔本身看得出来。
    /// 这里的 1e-6 是 design.md §3 定的数，故意不 import 生产常量：改了生产常量要能被看见。
    fn assert_gap(&self, list: &OrderList, lo: &str, mid: &str, hi: &str) {
        const MIN_GAP: f64 = 1e-6;
        let Some(now) = self.ordered(list) else {
            return;
        };
        let value = |id: &str| now.iter().find(|(x, _)| x == id).and_then(|(_, v)| *v);
        let (Some(l), Some(m), Some(h)) = (value(lo), value(mid), value(hi)) else {
            return;
        };
        assert!(
            m - l > MIN_GAP && h - m > MIN_GAP,
            "{list:?} 挤不下的间隔要先重排：{lo} → {mid} → {hi} 的两侧间隔是 {} 和 {}",
            m - l,
            h - m
        );
    }

    /// `place` 的契约（design.md §3）：被移动的行按给定顺序成为一块，紧贴在 `after` 之后、
    /// `before` 之前，两个都不传就在末尾；其余行的相对顺序不变。两条读路径都要成立。
    /// `expect` 为 `None` 时只核对块完整与其余行顺序（挪一格没有指定邻居）。
    fn assert_placed(
        &self,
        list: &OrderList,
        moving: &[String],
        rest: &[String],
        expect: Option<(Option<String>, Option<String>)>,
    ) {
        for legacy_on in [false, true] {
            legacy::set(legacy_on);
            let now = self.ordered(list);
            legacy::set(false);
            let now = now.unwrap_or_else(|| panic!("{list:?} 排序后读不出来了"));
            let ids: Vec<&str> = now.iter().map(|(id, _)| id.as_str()).collect();
            let block: Vec<&str> = moving.iter().map(String::as_str).collect();
            let at = ids
                .iter()
                .position(|id| *id == block[0])
                .unwrap_or_else(|| panic!("{} 不在 {list:?} 里了：{ids:?}", block[0]));
            assert_eq!(
                &ids[at..at + block.len()],
                &block[..],
                "{list:?} 被移动的行要按给定顺序连成一块（legacy {legacy_on}）：{ids:?}"
            );
            let others: Vec<&str> = ids
                .iter()
                .copied()
                .filter(|id| !block.contains(id))
                .collect();
            let kept: Vec<&str> = rest.iter().map(String::as_str).collect();
            assert_eq!(
                others, kept,
                "{list:?} 其余行的相对顺序不许变（legacy {legacy_on}）"
            );
            let Some((after, before)) = &expect else {
                continue;
            };
            if let Some(a) = after {
                assert!(at > 0, "{list:?} {} 该在 {a} 后面，却到了最前", block[0]);
                assert_eq!(
                    ids[at - 1],
                    a.as_str(),
                    "{list:?} 该紧跟在 {a} 后面（legacy {legacy_on}）：{ids:?}"
                );
            }
            if let Some(b) = before {
                assert!(
                    at + block.len() < ids.len(),
                    "{list:?} {} 该在 {b} 前面，却到了最后",
                    block[0]
                );
                assert_eq!(
                    ids[at + block.len()],
                    b.as_str(),
                    "{list:?} 该紧挨在 {b} 前面（legacy {legacy_on}）：{ids:?}"
                );
            }
            if after.is_none() && before.is_none() {
                assert_eq!(
                    at + block.len(),
                    ids.len(),
                    "{list:?} 两个邻居都不传就该在末尾（legacy {legacy_on}）：{ids:?}"
                );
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
                    tags: lib.tags.first().cloned().into_iter().collect(),
                    hide_later,
                })
            ));
        }
    }
    for tag in &lib.tags {
        for selected in [None, lib.tags.first(), lib.tags.last()] {
            out.push(format!(
                "tag {tag} {selected:?} {:?}",
                core.list_page(&ListQuery {
                    key: PageKey::Tag(tag.clone()),
                    tags: selected.cloned().into_iter().collect(),
                    hide_later: false,
                })
            ));
        }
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
    for p in &lib.projects {
        out.push(format!(
            "contents {p} {:?}",
            crate::views::project_contents(core.store.conn(), p, today)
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
            core.search_page(q, SearchScope::Full, &[])
        ));
        out.push(format!(
            "search {q} tag {:?}",
            core.search_page(
                q,
                SearchScope::Full,
                &lib.tags.first().cloned().into_iter().collect::<Vec<_>>()
            )
        ));
    }
    for id in &lib.items {
        out.push(format!("item {id} {:?}", core.item(id)));
    }
    out.push(format!("tag_states {:?}", core.tag_states(&lib.items)));
    // 命令前后的成员：全部项一次，今天和前后几天；明天的再每个项单独一次（项目带上子项）。
    for offset in [-1, 0, 1, 8] {
        let day = today.add_days(offset);
        let one = if offset == 1 { &lib.items[..] } else { &[] };
        let one = one.iter().map(std::slice::from_ref);
        for ids in one.chain([lib.items.as_slice()]) {
            let mut m: Vec<_> = crate::views::membership_map(core.store.conn(), ids, day)
                .unwrap()
                .into_iter()
                .collect();
            m.sort_by(|a, b| a.0.cmp(&b.0));
            out.push(format!("memberships {day} {} {m:?}", ids.len()));
        }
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

/// 发一个 DayClock 事件，拿它的通知和旧算法对照：事件前后各取一次全库的成员快照（事件前按上次处理的
/// 日期，第一次运行按今天），差异加上归档的、新生成的项，就是通知该列的项、视图和列表（N32 之前的写法）。
fn day_clock(lib: &Lib, event: SystemEvent) {
    let conn = lib.core.store.conn();
    let today = crate::views::parse_day(&lib.today()).unwrap();
    let previous = crate::store::setting(conn, "day_clock.last_day")
        .unwrap()
        .map(|d| crate::views::parse_day(&d).unwrap());
    let before = legacy::all_memberships(conn, previous.unwrap_or(today)).unwrap();
    let (report, change) = crate::day_clock::handle(&lib.core, event).unwrap();
    let after = legacy::all_memberships(conn, today).unwrap();
    let (mut ids, mut views, lists) = crate::views::changed_between(&before, &after);
    for id in report.archived.iter().chain(&report.generated) {
        if !ids.contains(id) {
            ids.push(id.clone());
        }
    }
    let day_changed = previous != Some(today);
    assert_eq!(report.day_changed, day_changed);
    if day_changed {
        for v in [View::Today, View::Upcoming, View::Logbook] {
            if !views.contains(&v) {
                views.push(v);
            }
        }
        views.sort_by_key(|v| crate::views::view_rank(*v));
    }
    let Some(change) = change else {
        assert!(!day_changed && ids.is_empty(), "missing change: {ids:?}");
        return;
    };
    assert_eq!(change.ids, ids, "{previous:?} → {today:?}");
    assert_eq!(change.views, views, "{previous:?} → {today:?}");
    assert_eq!(change.lists, lists, "{previous:?} → {today:?}");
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
            day_clock(&lib, SystemEvent::Launch);
            compare(&lib)?;
            // 同一天再启动一次，再把时钟拨回去、拨回来：成员变了的还是同一批。
            day_clock(&lib, SystemEvent::Launch);
        }
        for n in [-9, 9] {
            let d = crate::date::Day::parse(&lib.today()).unwrap().add_days(n);
            lib.clock.set(&d.to_string());
            day_clock(&lib, SystemEvent::Wake);
        }
    }
}

/// N48：排序算术的定点用例。随机 proptest 覆盖得广，但不保证每一轮都恰好挤到 `MIN_GAP`，
/// 所以这里把 `ordering` 的四条分支各钉一遍：两邻居之间插值、列表两端、把间隔挤到 MIN_GAP
/// 以下触发重排、两个还没排过（NULL）的邻居之间。每一步都按契约核对落点，两条读路径都核对。
#[test]
fn ordering_placements_tight_gaps_and_null_neighbours_hold_on_both_paths() {
    let mut lib = Lib::new();
    for n in [0u8, 2, 3, 4, 6, 7, 8, 10] {
        lib.apply(&Op::Todo(n, 4)); // 随时
    }
    let list = OrderList::Anytime;
    let ids = |lib: &Lib| -> Vec<String> {
        lib.ordered(&list)
            .unwrap()
            .into_iter()
            .map(|(id, _)| id)
            .collect()
    };
    assert_eq!(ids(&lib).len(), 8);
    let without = |order: Vec<String>, mover: &str| -> Vec<String> {
        order.into_iter().filter(|id| id != mover).collect()
    };

    // 末尾那行插到第 2、3 行之间：插值分支。
    let order = ids(&lib);
    let mover = order[7].clone();
    let rest = without(order, &mover);
    lib.place(
        &list,
        vec![mover],
        Some(rest[1].clone()),
        Some(rest[2].clone()),
        rest,
    );

    // 两端：末尾那行放到最前（上面没有邻居），再把最前那行放到最后（下面没有邻居）。
    let order = ids(&lib);
    let mover = order[7].clone();
    let rest = without(order, &mover);
    lib.place(&list, vec![mover], None, rest.first().cloned(), rest);
    let order = ids(&lib);
    let mover = order[0].clone();
    let rest = without(order, &mover);
    lib.place(&list, vec![mover], rest.last().cloned(), None, rest);

    // 同一个间隔对半切 60 次：从 1.0 起，第 20 次左右就挤到 MIN_GAP 以下，
    // 正确的实现重排整个列表、间隔重新变宽；不重排的会用尽精度、出现同值。
    let order = ids(&lib);
    let (a, b, x, y) = (
        order[0].clone(),
        order[1].clone(),
        order[2].clone(),
        order[3].clone(),
    );
    for k in 0..60 {
        let mover = if k % 2 == 0 { x.clone() } else { y.clone() };
        let hi = if k == 0 {
            b.clone()
        } else if k % 2 == 1 {
            x.clone()
        } else {
            y.clone()
        };
        let rest = without(ids(&lib), &mover);
        lib.place(
            &list,
            vec![mover.clone()],
            Some(a.clone()),
            Some(hi.clone()),
            rest,
        );
        lib.assert_gap(&list, &a, &mover, &hi);
    }
    compare(&lib).unwrap();

    // 今天：刚进来的行 `today_order` 都是 NULL，在末尾两行之间落一行。
    // 这正是 ops 与 organize 两份副本原来分歧的地方（N48）。
    let mut today = Lib::new();
    for n in [0u8, 2, 3, 4] {
        today.apply(&Op::Todo(n, 1)); // 今天
    }
    let list = OrderList::Today;
    let order = today.ordered(&list).unwrap();
    assert!(
        order.iter().all(|(_, v)| v.is_none()),
        "刚进今天的行还没排过：{order:?}"
    );
    let mover = order[0].0.clone();
    let rest: Vec<String> = order
        .iter()
        .map(|(id, _)| id.clone())
        .filter(|id| *id != mover)
        .collect();
    let (a, b) = (rest[rest.len() - 2].clone(), rest[rest.len() - 1].clone());
    today.place(&list, vec![mover], Some(a), Some(b), rest);
    compare(&today).unwrap();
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
            tags: Vec::new(),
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
    assert_eq!(super::full_rows(), 0, "the sidebar reads slim rows");
}

/// 一个小库，每个标签只打在一处：标签页的筛选条该有哪些标签（K4、N11 的口径：活动的项自己的、所在项目的、
/// 所在领域的），逐个写明，再和旧路径对照。
#[test]
fn the_tag_bar_lists_exactly_the_tags_of_active_items() {
    let mut lib = Lib::new();
    lib.core.set_log_mode(LogMode::Immediate).unwrap();
    let core = &lib.core;
    let run = |c: Command| core.execute(c).unwrap().created_id();
    let mut expected: Vec<String> = Vec::new();
    let mut tags = Vec::new();
    // 给 `ids`（任务、项目或领域）打一个新标签，`shown` 是它该不该在筛选条上。
    let mut tag = |name: &str, id: &str, shown: bool| {
        let t = run(Command::CreateTag {
            title: name.into(),
            parent: None,
        })
        .unwrap();
        run(Command::SetTags {
            ids: vec![id.to_owned()],
            add: vec![t.clone()],
            remove: vec![],
        });
        if shown {
            expected.push(name.to_owned());
        }
        tags.push((name.to_owned(), t));
    };
    let area = |title: &str| {
        run(Command::CreateArea {
            title: title.into(),
        })
        .unwrap()
    };
    let project = |title: &str, area: Option<&str>| {
        run(Command::CreateProject {
            title: title.into(),
            notes: String::new(),
            area: area.map(str::to_owned),
        })
        .unwrap()
    };
    let todo = |target: CreateTarget| {
        run(Command::Create(NewTodo {
            title: "任务".into(),
            target,
            ..NewTodo::default()
        }))
        .unwrap()
    };
    let complete = |id: &str| {
        run(Command::Complete {
            ids: vec![id.to_owned()],
        });
    };
    let delete = |id: &str| {
        run(Command::Delete {
            ids: vec![id.to_owned()],
        });
    };
    let repeat = |id: &str| {
        // 固定日程、以后才出现：原项变成模板，没有副本。
        run(Command::SetRepeat {
            id: id.to_owned(),
            spec: RepeatSpec {
                mode: RepeatMode::Schedule,
                rrule: "FREQ=DAILY;INTERVAL=3".into(),
                anchor: Some("2027-03-01".into()),
                lead_days: None,
                reminder_time: None,
            },
        });
    };

    tag("收件箱里的", &todo(CreateTarget::Inbox), true);
    tag("某天的", &todo(CreateTarget::Someday), true);
    let logged = todo(CreateTarget::Anytime);
    tag("入了日志的", &logged, false);
    complete(&logged);
    let trashed = todo(CreateTarget::Anytime);
    tag("回收的", &trashed, false);
    delete(&trashed);
    let gone = todo(CreateTarget::Anytime);
    tag("永久删除的", &gone, false);
    core.debug_tombstone(&gone).unwrap();

    // 项目：自己的标签；分组下的任务；回收的项目和它的子项。
    let p = project("项目", None);
    tag("项目自己的", &p, true);
    let heading = run(Command::CreateHeading {
        project: p.clone(),
        title: "分组".into(),
    })
    .unwrap();
    tag("分组下的", &todo(CreateTarget::Heading(heading)), true);
    let p = project("回收的项目", None);
    tag("回收的项目的", &p, false);
    tag(
        "回收的项目的子项",
        &todo(CreateTarget::Project(p.clone())),
        false,
    );
    delete(&p);
    // 入了日志的项目：自己不算，里面重开的任务带来项目的标签；没有重开的就没有。
    for reopened in [true, false] {
        let p = project("入日志的项目", None);
        tag(&format!("入日志的项目 {reopened}"), &p, reopened);
        let t = todo(CreateTarget::Project(p.clone()));
        run(Command::Close {
            ids: vec![p.clone()],
            status: crate::ItemStatus::Completed,
            remaining: Some(crate::Remaining::CompleteAll),
        });
        if reopened {
            run(Command::Reopen { ids: vec![t] });
        }
        lib.projects.push(p);
    }

    // 领域：空的、直接的任务、只有入了日志的任务、只经过项目、项目回收了。
    tag("空领域", &area("空"), false);
    let a = area("有任务");
    tag("有任务的领域", &a, true);
    todo(CreateTarget::Area(a));
    let a = area("只有日志");
    tag("只有日志的领域", &a, false);
    complete(&todo(CreateTarget::Area(a)));
    let a = area("入日志的项目里重开的");
    tag("经过项目的领域", &a, true);
    let p = project("入日志", Some(&a));
    let t = todo(CreateTarget::Project(p.clone()));
    run(Command::Close {
        ids: vec![p],
        status: crate::ItemStatus::Completed,
        remaining: Some(crate::Remaining::CompleteAll),
    });
    run(Command::Reopen { ids: vec![t] });
    let a = area("项目回收了");
    tag("项目回收了的领域", &a, false);
    let p = project("回收", Some(&a));
    todo(CreateTarget::Project(p.clone()));
    delete(&p);

    // 重复模板：不属于任何容器的不在任何列表里；领域里的留在领域。
    let t = todo(CreateTarget::Anytime);
    repeat(&t);
    let template = core.repeat_templates().unwrap()[0].id.clone();
    tag("模板", &template, false);
    let a = area("模板的领域");
    let t = todo(CreateTarget::Area(a.clone()));
    repeat(&t);
    let template = core
        .repeat_templates()
        .unwrap()
        .into_iter()
        .find(|r| r.area_id.as_deref() == Some(a.as_str()))
        .unwrap()
        .id;
    tag("领域里的模板", &template, true);
    tag("只有模板的领域", &a, true);

    // 注（N31）：和任务一样算活动的，但随归档的分组、随关闭的项目收起来的不算，也带不出项目、领域的标签。
    let note = |target: CreateTarget| {
        run(Command::CreateNote(NewTodo {
            title: "注".into(),
            target,
            ..NewTodo::default()
        }))
        .unwrap()
    };
    tag("收件箱里的注", &note(CreateTarget::Inbox), true);
    let a = area("只有注");
    tag("领域里的注", &note(CreateTarget::Area(a.clone())), true);
    tag("只有注的领域", &a, true);
    let p = project("有注的项目", None);
    for archived in [false, true] {
        let h = run(Command::CreateHeading {
            project: p.clone(),
            title: format!("归档 {archived}"),
        })
        .unwrap();
        let n = note(CreateTarget::Heading(h.clone()));
        tag(&format!("分组里的注，归档 {archived}"), &n, !archived);
        if archived {
            run(Command::ArchiveHeading {
                id: h,
                remaining: None,
            });
        }
    }
    let a = area("只剩日志项目里的注");
    tag("只剩收起来的注的领域", &a, false);
    let p = project("入日志、有注", Some(&a));
    tag("只剩收起来的注的项目", &p, false);
    let n = note(CreateTarget::Project(p.clone()));
    tag("关闭的项目里的注", &n, false);
    complete(&p);
    lib.projects.push(p);
    // 重复项目的模板不属于领域时自己不算活动的，里面的行才算；只剩归档分组里的注就没有了。
    for archived in [false, true] {
        let p = project("重复的项目", None);
        let h = run(Command::CreateHeading {
            project: p.clone(),
            title: "分组".into(),
        })
        .unwrap();
        note(CreateTarget::Heading(h.clone()));
        if archived {
            run(Command::ArchiveHeading {
                id: h,
                remaining: None,
            });
        }
        tag(&format!("模板里的注，归档 {archived}"), &p, !archived);
        repeat(&p);
        assert!(core.item(&p).unwrap().repeat.is_some());
    }

    // 去掉的关系和删掉的标签都不算。
    let t = todo(CreateTarget::Inbox);
    tag("去掉的", &t, false);
    let removed = tags.last().unwrap().1.clone();
    run(Command::SetTags {
        ids: vec![t],
        add: vec![],
        remove: vec![removed],
    });

    let page = core
        .list_page(&ListQuery {
            key: PageKey::Tag(tags[0].1.clone()),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    let name = |id: &String| tags.iter().find(|t| t.1 == *id).unwrap().0.clone();
    let mut shown: Vec<String> = page.tags.iter().map(name).collect();
    shown.sort();
    expected.sort();
    assert_eq!(shown, expected);
    lib.tags = tags.into_iter().map(|t| t.1).collect();
    compare(&lib).unwrap();
}

/// 注在每一种地方（N31）：收件箱、今天、今晚、计划、某天、领域、项目、分组、归档的分组、关闭的项目、垃圾箱，
/// 都带标签；任务转过去、再转回来的也有。两条路径一致，计数写明：注从不算作任务。
#[test]
fn notes_everywhere_read_the_same_and_are_never_counted() {
    let mut lib = Lib::new();
    let core = &lib.core;
    let run = |c: Command| core.execute(c).unwrap().created_id();
    let add = |target: CreateTarget, as_note: bool| {
        let new = NewTodo {
            title: "report".into(),
            notes: "备注".into(),
            target,
            after: None,
        };
        let c = if as_note {
            Command::CreateNote(new)
        } else {
            Command::Create(new)
        };
        run(c).unwrap()
    };
    let area = run(Command::CreateArea {
        title: "家".into()
    })
    .unwrap();
    let project = |title: &str| {
        run(Command::CreateProject {
            title: title.into(),
            notes: String::new(),
            area: Some(area.clone()),
        })
        .unwrap()
    };
    let (open, closed) = (project("开着"), project("关闭"));
    let heading = |title: &str| {
        run(Command::CreateHeading {
            project: open.clone(),
            title: title.into(),
        })
        .unwrap()
    };
    let (shown, archived) = (heading("分组"), heading("归档"));
    let places = [
        CreateTarget::Inbox,
        CreateTarget::Today,
        CreateTarget::Evening,
        CreateTarget::Upcoming,
        CreateTarget::Anytime,
        CreateTarget::Someday,
        CreateTarget::Area(area.clone()),
        CreateTarget::Project(open.clone()),
        CreateTarget::Heading(shown.clone()),
    ];
    let mut items = Vec::new();
    // 每处一个任务、一个注、一个任务转成的注，和一个来回转过的任务：两个算数，两个不算。
    for place in &places {
        let ids: Vec<String> = [false, true, false, false]
            .into_iter()
            .map(|as_note| add(place.clone(), as_note))
            .collect();
        run(Command::ConvertToNote {
            ids: ids[2..].to_vec(),
        });
        run(Command::ConvertToTodo {
            ids: ids[3..].to_vec(),
        });
        items.extend(ids);
    }
    let put_away = [
        add(CreateTarget::Heading(archived.clone()), true),
        add(CreateTarget::Project(closed.clone()), true),
        add(CreateTarget::Project(closed.clone()), true),
    ];
    // 收起来的注里有两个排在今天：不能进今天。
    run(Command::SetWhen {
        ids: put_away[..2].to_vec(),
        when: WhenInput::Today,
    });
    run(Command::ArchiveHeading {
        id: archived.clone(),
        remaining: None,
    });
    run(Command::Complete {
        ids: vec![closed.clone()],
    });
    let trashed = add(CreateTarget::Today, true);
    run(Command::Delete {
        ids: vec![trashed.clone()],
    });
    items.extend(put_away.clone());
    items.push(trashed);
    for (n, id) in items.iter().enumerate() {
        run(Command::SetTags {
            ids: vec![id.clone()],
            add: vec![lib.tags[n % 3].clone()],
            remove: vec![],
        });
    }

    let side = core.sidebar().unwrap();
    let count = |v: View| side.counts.iter().find(|c| c.0 == v).unwrap().1;
    assert_eq!(count(View::Inbox), 2);
    assert_eq!(count(View::Today), 4, "today and this evening");
    assert_eq!(count(View::Upcoming), 2);
    assert_eq!(count(View::Someday), 2);
    // 随时：今天、今晚、随时、领域、项目、分组，各两个。
    assert_eq!(count(View::Anytime), 12);
    assert_eq!(count(View::Logbook), 0);
    assert_eq!(side.trash_items, 1, "the Trash lists the note itself");
    let progress = side.projects.iter().find(|p| p.id == open).unwrap();
    assert_eq!((progress.open, progress.completed), (4, 0));
    let row = core.item(&open).unwrap();
    assert_eq!((row.project_open, row.project_completed), (4, 0));
    // 行都在：注在列表里，只是不计数；收起来的不在。
    let rows = |v: View| -> Vec<String> {
        let page = core.view(&ViewKey::System(v)).unwrap();
        let rows = page.sections.into_iter().flat_map(|s| s.rows);
        rows.map(|r| r.id).collect()
    };
    assert_eq!(rows(View::Today).len(), 8);
    assert_eq!(rows(View::Anytime).len(), 24);
    for id in &put_away {
        assert!(!rows(View::Today).contains(id) && !rows(View::Anytime).contains(id));
    }

    // 明天开始的项目：到了那天，里面没有日期的注跟着它进随时。
    let starting = project("明天开始");
    let follows = add(CreateTarget::Project(starting.clone()), true);
    run(Command::SetWhen {
        ids: vec![starting.clone()],
        when: WhenInput::On("2026-12-19".into()),
    });
    assert!(!rows(View::Anytime).contains(&follows));

    lib.items = items;
    lib.items
        .extend([open.clone(), closed.clone(), starting.clone(), follows]);
    lib.projects = vec![open, closed, starting];
    lib.areas = vec![area];
    lib.headings = vec![shown, archived];
    compare(&lib).unwrap();
    // 跨日：明天的注进今天，收起来的不动；入日志的项目把注也带走。先启动一次，核心才知道上一天是哪天。
    day_clock(&lib, SystemEvent::Launch);
    lib.clock.set("2026-12-19");
    day_clock(&lib, SystemEvent::Tick);
    compare(&lib).unwrap();
    lib.core.execute(Command::LogCompleted).unwrap();
    compare(&lib).unwrap();
}

/// 排序值相同的行按 ID 排（命令写不出相同的值，合并别处来的数据会有）：直接改库造出来。
#[test]
fn rows_with_the_same_sort_order_read_the_same_on_both_paths() {
    let mut lib = Lib::new();
    for op in [Op::Area, Op::Area, Op::Project(0), Op::Project(1)] {
        lib.apply(&op);
    }
    for n in 0..60u8 {
        lib.apply(&Op::Todo(n, n));
    }
    lib.core
        .store
        .conn()
        .execute(
            "UPDATE items SET sort_order = CAST(sort_order AS INTEGER) % 3",
            [],
        )
        .unwrap();
    compare(&lib).unwrap();
}

/// 标签页只读带这个标签的行（N32）：筛选条的标签集合直接从 SQL 出，不再读全部活动的行。
#[test]
fn a_tag_page_reads_only_the_tagged_rows() {
    let core = Core::open_in_memory(ManualClock::new(D)).unwrap();
    let ids = core
        .import(crate::seed::generate(&crate::seed::SeedSpec {
            seed: 7,
            todos: 1000,
            projects: 10,
        }))
        .unwrap();
    let mut tags = Vec::new();
    for (title, items) in [("甲", &ids[10..30]), ("乙", &ids[500..700])] {
        let tag = core
            .execute(Command::CreateTag {
                title: title.into(),
                parent: None,
            })
            .unwrap()
            .created_id()
            .unwrap();
        core.execute(Command::SetTags {
            ids: items.to_vec(),
            add: vec![tag.clone()],
            remove: vec![],
        })
        .unwrap();
        tags.push(tag);
    }
    super::reset_rows_read();
    let page = core
        .list_page(&ListQuery {
            key: PageKey::Tag(tags[0].clone()),
            tags: Vec::new(),
            hide_later: false,
        })
        .unwrap();
    assert_eq!(page.sections[0].rows.len(), 20);
    assert_eq!(page.tags, tags, "the bar still lists the other tag");
    assert_eq!(super::rows_read(), 20);
}

/// 筛选条的 SQL 从标签找项，不是每个标签看一遍全部活动的项（N32）：标签从 2 个加到 100 个，
/// 其中只打在入了日志的任务上的（要看完才知道没有）也只多看自己的关系。数 SQLite 执行的步数。
#[test]
fn the_tag_bar_does_not_scan_every_item_for_every_tag() {
    let core = Core::open_in_memory(ManualClock::new(D)).unwrap();
    let ids = core
        .import(crate::seed::generate(&crate::seed::SeedSpec {
            seed: 7,
            todos: 1000,
            projects: 10,
        }))
        .unwrap();
    core.set_log_mode(LogMode::Immediate).unwrap();
    let logged = ids[10..110].to_vec();
    core.execute(Command::Complete {
        ids: logged.clone(),
    })
    .unwrap();
    for (n, id) in logged.iter().enumerate() {
        let tag = core
            .execute(Command::CreateTag {
                title: format!("标签 {n}"),
                parent: None,
            })
            .unwrap()
            .created_id()
            .unwrap();
        core.execute(Command::SetTags {
            ids: vec![id.clone()],
            add: vec![tag],
            remove: vec![],
        })
        .unwrap();
    }
    let mut stmt = core.store.conn().prepare(super::ACTIVE_TAGS).unwrap();
    let shown = stmt.query_map([], |r| r.get::<_, String>(0)).unwrap();
    assert_eq!(shown.count(), 0);
    let steps = stmt.get_status(rusqlite::StatementStatus::VmStep);
    assert!(steps < 100 * 200, "{steps} steps for 100 tags on 100 items");
}

/// DayClock 只读跨日边界上会变的行（N32）：同一天再启动一行都不读；跨日只读日期落在两天之间的、
/// 归档的、新生成的，各在事件前后读一次。
#[test]
fn day_clock_reads_only_the_rows_that_can_change() {
    let clock = ManualClock::new(D);
    let core = Core::open_in_memory(clock.clone()).unwrap();
    let ids = core
        .import(crate::seed::generate(&crate::seed::SeedSpec {
            seed: 7,
            todos: 1000,
            projects: 10,
        }))
        .unwrap();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    super::reset_rows_read();
    core.notify_system_event(SystemEvent::Launch).unwrap();
    assert_eq!(super::rows_read(), 0, "same-day launch");

    let run = |c: Command| core.execute(c).unwrap();
    let free = |n: usize| {
        ids[10..]
            .iter()
            .filter(|t| core.item(t).unwrap().status == crate::ItemStatus::Open)
            .nth(n)
            .unwrap()
            .clone()
    };
    let tomorrow = WhenInput::On("2026-12-19".into());
    run(Command::SetWhen {
        ids: vec![free(0)],
        when: tomorrow.clone(),
    });
    run(Command::SetDeadline {
        ids: vec![free(1)],
        deadline: "2026-12-19".into(),
    });
    // 开始日到了的项目：它自己和里面的一个任务。
    let project = run(Command::CreateProject {
        title: "明天的项目".into(),
        notes: String::new(),
        area: None,
    })
    .created_id()
    .unwrap();
    run(Command::Create(NewTodo {
        title: "子项".into(),
        target: CreateTarget::Project(project.clone()),
        ..NewTodo::default()
    }));
    run(Command::SetWhen {
        ids: vec![project],
        when: tomorrow,
    });
    core.set_log_mode(LogMode::NextDay).unwrap();
    run(Command::Complete { ids: vec![free(2)] });
    let seeded_crossing = core
        .store
        .conn()
        .query_row(
            "SELECT COUNT(*) FROM items i LEFT JOIN items p ON p.id = i.project_id
             WHERE i.status = 'open' AND '2026-12-19' IN (i.start_date, i.deadline, p.start_date)",
            [],
            |r| r.get::<_, i64>(0),
        )
        .unwrap() as usize;
    assert!(seeded_crossing >= 4);

    clock.set("2026-12-19");
    super::reset_rows_read();
    let report = core.notify_system_event(SystemEvent::Tick).unwrap();
    assert_eq!(report.archived.len(), 1);
    assert_eq!(super::rows_read(), 2 * (seeded_crossing + 1));
}
