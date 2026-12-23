//! ReminderPlanner（design.md §4.6）：纯计算，算出该交给系统的提醒预约，由平台层执行。
//!
//! 输入：本地墙钟的「现在」、时区规则、平台实测的预约容量、系统里当前待触发的预约。
//! 输出：
//! - 期望集合：开放、未回收、未入日志、有 When 日期和提醒时刻的项，加上未来重复期次
//!   （C1 的 `occurrences_between`），只取触发时刻还没到的；
//! - 按最近时间填满容量（不按固定天数截断），与系统预约做差：新增、取消、更新；
//! - 已被系统确认的数量、未覆盖数量与最早未覆盖时刻（权限被拒、超容量、系统拒收都算未覆盖）；
//! - 上次对账之后已错过、系统也没替我们弹出的提醒：只汇总一次，不逐条补发。
//!
//! 稳定键：普通项 `item:<id>`，未生成的期次 `occurrence:<rule_id>:<YYYY-MM-DD>`。副本生成后
//! 同一期次的预约由 occurrence: 换成 item:，靠差集完成（C1 报告 §6）。
//!
//! 时刻都是本地墙钟 `YYYY-MM-DDTHH:MM`，平台用不带时区的日期分量预约；`fire_utc` 只用于排序、
//! 比较「已过」和夏令时换算。缺失的时刻（春季拨快）顺延到首个有效分钟，重叠的时刻只取第一次。

use std::collections::HashSet;

use rusqlite::Connection;

use crate::date::Day;
use crate::store::{set_setting, setting};
use crate::CoreError;

/// 期次预约向后看多远。重复规则可能无限生成，期望集合需要一个终点；容量填充不受它影响。
pub const OCCURRENCE_HORIZON_DAYS: i64 = 366;

/// 时区规则：`offset_minutes` 是第一个切换点之前（含现在）的 UTC 偏移，之后按切换点改变。
/// 平台层从系统时区取出规划范围内的切换点（夏令时）。没有切换点就是固定偏移。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TimeZoneRules {
    pub offset_minutes: i32,
    pub transitions: Vec<TzTransition>,
}

/// 从 `utc`（`YYYY-MM-DDTHH:MM`，UTC）起偏移变成 `offset_minutes`。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct TzTransition {
    pub utc: String,
    pub offset_minutes: i32,
}

/// 系统里一条待触发的预约：标识符就是稳定键，`fire` 是预约用的本地墙钟。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PendingReminder {
    pub key: String,
    pub fire: String,
    pub title: String,
}

/// 一条应当存在的预约。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct ReminderEntry {
    pub key: String,
    /// 普通项或已生成的副本；未生成的期次为 `None`。
    pub item_id: Option<String>,
    /// 期次（含副本）的模板与期次键：点通知时先按键落实副本再定位。
    pub template_id: Option<String>,
    pub rule_id: Option<String>,
    pub occurrence_date: Option<String>,
    pub title: String,
    /// 本地墙钟（夏令时缺失时已顺延）。
    pub fire: String,
    pub fire_utc: String,
}

/// 一次对账的结果。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct ReminderPlan {
    /// 系统里没有、要新增的，按触发时刻。
    pub add: Vec<ReminderEntry>,
    /// 系统里有、不再需要的键（关闭、删除、改成某天、被更近的挤出容量）。
    pub remove: Vec<String>,
    /// 系统里有但时刻或标题变了：用同一个标识符重新预约。
    pub update: Vec<ReminderEntry>,
    /// 按容量填充后的目标集合，按触发时刻。
    pub target: Vec<ReminderEntry>,
    /// 期望集合的大小（期次只算到 `OCCURRENCE_HORIZON_DAYS`）。
    pub desired_count: usize,
    /// 系统已确认（`pending` 里键和时刻都一致）的数量。只有它们算已覆盖。
    pub covered: usize,
    pub uncovered_count: usize,
    pub earliest_uncovered: Option<String>,
    /// 其中因为容量不足而没有放进目标集合的。
    pub beyond_capacity: usize,
    pub earliest_beyond_capacity: Option<String>,
    /// 上次对账之后已经过了时刻、系统又没有替我们弹出的提醒（只报告一次）。
    pub missed_count: usize,
    pub earliest_missed: Option<String>,
}

const LAST_RECONCILE: &str = "reminder.last_reconcile_utc";
const CONFIRMED: &str = "reminder.confirmed";

/// 本地墙钟的分钟数（1970-01-01T00:00 起），以及 UTC 分钟数。
type Minute = i64;

fn invalid(reason: impl Into<String>) -> CoreError {
    CoreError::Invalid {
        reason: reason.into(),
    }
}

/// `HH:MM`，00:00–23:59。
pub(crate) fn is_clock_time(s: &str) -> bool {
    parse_clock(s).is_some()
}

/// `HH:MM` → 一天里的分钟数。
pub(crate) fn clock_minutes(s: &str) -> Option<i64> {
    parse_clock(s)
}

fn parse_clock(s: &str) -> Option<Minute> {
    let b = s.as_bytes();
    if b.len() != 5
        || b[2] != b':'
        || !b
            .iter()
            .enumerate()
            .all(|(i, c)| i == 2 || c.is_ascii_digit())
    {
        return None;
    }
    let (h, m): (i64, i64) = (s[..2].parse().ok()?, s[3..].parse().ok()?);
    (h < 24 && m < 60).then_some(h * 60 + m)
}

/// `YYYY-MM-DDTHH:MM` → 分钟数。
pub(crate) fn parse_minute(s: &str) -> Option<Minute> {
    let (day, time) = s.split_once('T')?;
    Some(Day::parse(day)?.epoch_days() * 1440 + parse_clock(time)?)
}

pub(crate) fn format_minute(m: Minute) -> String {
    let day = Day::from_epoch_days(m.div_euclid(1440));
    let t = m.rem_euclid(1440);
    format!("{day}T{:02}:{:02}", t / 60, t % 60)
}

/// 校验后的时区规则：切换点按时间排好。
struct Zone {
    base: i64,
    transitions: Vec<(Minute, i64)>,
}

impl Zone {
    fn new(rules: &TimeZoneRules) -> Result<Zone, CoreError> {
        let mut transitions = Vec::with_capacity(rules.transitions.len());
        for t in &rules.transitions {
            let at = parse_minute(&t.utc)
                .ok_or_else(|| invalid(format!("`{}` is not YYYY-MM-DDTHH:MM", t.utc)))?;
            transitions.push((at, i64::from(t.offset_minutes)));
        }
        transitions.sort();
        Ok(Zone {
            base: i64::from(rules.offset_minutes),
            transitions,
        })
    }

    fn offset_at(&self, utc: Minute) -> i64 {
        self.transitions
            .iter()
            .rev()
            .find(|(at, _)| *at <= utc)
            .map_or(self.base, |(_, o)| *o)
    }

    /// 本地墙钟 → (实际触发的本地墙钟, UTC)。重叠取较早的一次；落在缺口里顺延到切换点。
    fn resolve(&self, local: Minute) -> (Minute, Minute) {
        let mut offsets = vec![self.base];
        offsets.extend(self.transitions.iter().map(|(_, o)| *o));
        let first = offsets
            .iter()
            .map(|o| local - o)
            .filter(|u| self.local(*u) == local)
            .min();
        if let Some(utc) = first {
            return (local, utc);
        }
        let mut before = self.base;
        for (at, after) in &self.transitions {
            if local >= at + before && local < at + after {
                return (at + after, *at);
            }
            before = *after;
        }
        (local, local - self.base)
    }

    fn local(&self, utc: Minute) -> Minute {
        utc + self.offset_at(utc)
    }
}

/// 一条候选：期望集合与错过检查共用。
struct Candidate {
    entry: ReminderEntry,
    utc: Minute,
    /// 副本对应的期次键：系统替它的期次预约弹出过，也算没错过。
    occurrence_key: Option<String>,
}

pub(crate) fn plan(
    conn: &Connection,
    now: &str,
    rules: &TimeZoneRules,
    capacity: usize,
    pending: &[PendingReminder],
) -> Result<ReminderPlan, CoreError> {
    let now_local =
        parse_minute(now).ok_or_else(|| invalid(format!("`{now}` is not YYYY-MM-DDTHH:MM")))?;
    let zone = Zone::new(rules)?;
    let (_, now_utc) = zone.resolve(now_local);
    let today = Day::from_epoch_days(now_local.div_euclid(1440));

    let mut all = candidates(conn, &zone, today)?;
    all.sort_by(|a, b| (a.utc, &a.entry.key).cmp(&(b.utc, &b.entry.key)));

    let missed = missed(conn, &all, now_utc)?;
    let desired: Vec<&Candidate> = all.iter().filter(|c| c.utc > now_utc).collect();
    let target: Vec<ReminderEntry> = desired
        .iter()
        .take(capacity)
        .map(|c| c.entry.clone())
        .collect();

    let ours = |key: &str| key.starts_with("item:") || key.starts_with("occurrence:");
    let target_keys: HashSet<&str> = target.iter().map(|e| e.key.as_str()).collect();
    let mut plan = ReminderPlan {
        desired_count: desired.len(),
        beyond_capacity: desired.len() - target.len(),
        earliest_beyond_capacity: desired.get(capacity).map(|c| c.entry.fire.clone()),
        missed_count: missed.len(),
        earliest_missed: missed.first().cloned(),
        ..ReminderPlan::default()
    };
    for p in pending {
        if ours(&p.key) && !target_keys.contains(p.key.as_str()) {
            plan.remove.push(p.key.clone());
        }
    }
    let confirmed = |e: &ReminderEntry| pending.iter().any(|p| p.key == e.key && p.fire == e.fire);
    for e in &target {
        match pending.iter().find(|p| p.key == e.key) {
            None => plan.add.push(e.clone()),
            Some(p) if p.fire != e.fire || p.title != e.title => plan.update.push(e.clone()),
            Some(_) => {}
        }
    }
    for c in &desired {
        if confirmed(&c.entry) {
            plan.covered += 1;
        } else if plan.earliest_uncovered.is_none() {
            plan.earliest_uncovered = Some(c.entry.fire.clone());
        }
    }
    plan.uncovered_count = desired.len() - plan.covered;
    plan.target = target;

    remember(conn, now_utc, pending)?;
    Ok(plan)
}

fn candidates(conn: &Connection, zone: &Zone, today: Day) -> Result<Vec<Candidate>, CoreError> {
    let mut out = Vec::new();
    let mut stmt = conn.prepare_cached(
        "SELECT i.id, i.title, i.start_date, i.reminder_time, i.repeat_rule_id, i.occurrence_date,
                (SELECT r.template_item_id FROM repeat_rules AS r WHERE r.id = i.repeat_rule_id)
           FROM items AS i LEFT JOIN items AS p ON p.id = i.project_id
          WHERE i.reminder_time IS NOT NULL AND i.start_date IS NOT NULL AND i.status = 'open'
            AND i.trashed_at IS NULL AND i.deleted_at IS NULL AND i.logged_at IS NULL
            AND i.is_template = 0
            AND (p.id IS NULL OR (p.status = 'open' AND p.trashed_at IS NULL
                 AND p.deleted_at IS NULL AND p.is_template = 0))",
    )?;
    let rows = stmt.query_map([], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, String>(1)?,
            r.get::<_, String>(2)?,
            r.get::<_, String>(3)?,
            r.get::<_, Option<String>>(4)?,
            r.get::<_, Option<String>>(5)?,
            r.get::<_, Option<String>>(6)?,
        ))
    })?;
    for row in rows {
        let (id, title, date, time, rule, occurrence, template) = row?;
        let Some(local) = local_minute(&date, &time) else {
            continue;
        };
        let occurrence_key = match (&rule, &occurrence) {
            (Some(r), Some(d)) => Some(occurrence_key(r, d)),
            _ => None,
        };
        out.push(candidate(
            zone,
            local,
            ReminderEntry {
                key: format!("item:{id}"),
                item_id: Some(id),
                template_id: template,
                rule_id: rule,
                occurrence_date: occurrence,
                title,
                fire: String::new(),
                fire_utc: String::new(),
            },
            occurrence_key,
        ));
    }
    let end = today.add_days(OCCURRENCE_HORIZON_DAYS);
    for o in crate::repeat::occurrences(conn, today, end)? {
        let Some(time) = &o.reminder_time else {
            continue;
        };
        let Some(local) = local_minute(&o.appear, time) else {
            continue;
        };
        out.push(candidate(
            zone,
            local,
            ReminderEntry {
                key: occurrence_key(&o.rule_id, &o.occurrence_date),
                item_id: None,
                template_id: Some(o.template_id),
                rule_id: Some(o.rule_id),
                occurrence_date: Some(o.occurrence_date),
                title: o.title,
                fire: String::new(),
                fire_utc: String::new(),
            },
            None,
        ));
    }
    Ok(out)
}

fn occurrence_key(rule: &str, date: &str) -> String {
    format!("occurrence:{rule}:{date}")
}

fn local_minute(date: &str, time: &str) -> Option<Minute> {
    Some(Day::parse(date)?.epoch_days() * 1440 + parse_clock(time)?)
}

fn candidate(
    zone: &Zone,
    local: Minute,
    mut entry: ReminderEntry,
    occurrence_key: Option<String>,
) -> Candidate {
    let (fire, utc) = zone.resolve(local);
    entry.fire = format_minute(fire);
    entry.fire_utc = format_minute(utc);
    Candidate {
        entry,
        utc,
        occurrence_key,
    }
}

/// 上次对账到现在之间到了时刻的提醒，去掉上次对账时系统已确认持有的（系统会替我们弹出）。
/// 第一次对账、时钟回拨时没有区间，不报告。返回本地墙钟，按时刻。
fn missed(conn: &Connection, all: &[Candidate], now_utc: Minute) -> Result<Vec<String>, CoreError> {
    let Some(last) = setting(conn, LAST_RECONCILE)?.and_then(|s| s.parse::<Minute>().ok()) else {
        return Ok(Vec::new());
    };
    let held: HashSet<String> = setting(conn, CONFIRMED)?
        .unwrap_or_default()
        .lines()
        .map(str::to_owned)
        .collect();
    Ok(all
        .iter()
        .filter(|c| c.utc > last && c.utc <= now_utc)
        .filter(|c| {
            !held.contains(&c.entry.key)
                && !c.occurrence_key.as_ref().is_some_and(|k| held.contains(k))
        })
        .map(|c| c.entry.fire.clone())
        .collect())
}

/// 记下这次对账的时刻和系统确认持有的键：下次据此判断哪些是错过的。不进撤销栈、不发通知。
fn remember(
    conn: &Connection,
    now_utc: Minute,
    pending: &[PendingReminder],
) -> Result<(), CoreError> {
    let keys: Vec<&str> = pending.iter().map(|p| p.key.as_str()).collect();
    set_setting(conn, LAST_RECONCILE, &now_utc.to_string())?;
    set_setting(conn, CONFIRMED, &keys.join("\n"))
}

#[cfg(test)]
mod tests {
    use super::*;

    fn zone(base: i32, transitions: &[(&str, i32)]) -> Zone {
        Zone::new(&TimeZoneRules {
            offset_minutes: base,
            transitions: transitions
                .iter()
                .map(|(u, o)| TzTransition {
                    utc: (*u).into(),
                    offset_minutes: *o,
                })
                .collect(),
        })
        .unwrap()
    }

    fn at(s: &str) -> Minute {
        parse_minute(s).unwrap()
    }

    #[test]
    fn minutes_round_trip_and_reject_bad_input() {
        for s in ["1970-01-01T00:00", "2026-12-18T09:05", "2028-02-29T23:59"] {
            assert_eq!(format_minute(at(s)), s);
        }
        for bad in [
            "2026-12-18 09:00",
            "2026-12-18T9:00",
            "2026-12-18T24:00",
            "2026-02-30T08:00",
        ] {
            assert!(parse_minute(bad).is_none(), "{bad}");
        }
    }

    #[test]
    fn us_spring_gap_and_autumn_overlap() {
        // 美东：UTC-5，2027-03-14 07:00Z 起 UTC-4，2027-11-07 06:00Z 起回到 UTC-5。
        let z = zone(
            -300,
            &[("2027-03-14T07:00", -240), ("2027-11-07T06:00", -300)],
        );
        let (fire, utc) = z.resolve(at("2027-03-14T02:15"));
        assert_eq!(
            format_minute(fire),
            "2027-03-14T03:00",
            "first valid minute"
        );
        assert_eq!(format_minute(utc), "2027-03-14T07:00");
        let (fire, utc) = z.resolve(at("2027-11-07T01:30"));
        assert_eq!(format_minute(fire), "2027-11-07T01:30");
        assert_eq!(
            format_minute(utc),
            "2027-11-07T05:30",
            "first of the two 01:30s"
        );
        let (_, utc) = z.resolve(at("2027-03-14T01:59"));
        assert_eq!(format_minute(utc), "2027-03-14T06:59");
        let (_, utc) = z.resolve(at("2027-03-14T03:00"));
        assert_eq!(format_minute(utc), "2027-03-14T07:00");
    }

    #[test]
    fn transitions_are_sorted_before_use() {
        let z = zone(60, &[("2027-10-31T01:00", 60), ("2027-03-28T01:00", 120)]);
        assert_eq!(
            format_minute(z.resolve(at("2027-07-01T12:00")).1),
            "2027-07-01T10:00"
        );
    }
}
