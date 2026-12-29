//! 重复任务和项目（requirements.md §2.4、design.md §4.3、§4.8）。
//!
//! - 规则计算是纯函数：`Rule::parse` + `Rule::series`。预览（RepeatPicker）、计划视图的预测行、
//!   DayClock 的补生成和提醒排期（C4）都从同一个 `series` 取日期，不各算各的。
//! - 期次键是 `(repeat_rule_id, occurrence_date)`：名义重复日 R，不随副本改期而变。
//!   副本一旦落实（生成、提前完成）或被跳过，这个键就被「消费」，以后任何路径都不会再生成它。

use crate::date::{days_in_month, Day};
use crate::CoreError;

mod reschedule;
pub(crate) use reschedule::{forecast_key, question, rows_to_date, update_rule};
pub use reschedule::{RescheduleQuestion, RescheduleTo};

fn invalid(reason: impl Into<String>) -> CoreError {
    CoreError::Invalid {
        reason: reason.into(),
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Freq {
    Daily,
    Weekly,
    Monthly,
    Yearly,
}

impl Freq {
    fn as_str(self) -> &'static str {
        match self {
            Freq::Daily => "DAILY",
            Freq::Weekly => "WEEKLY",
            Freq::Monthly => "MONTHLY",
            Freq::Yearly => "YEARLY",
        }
    }
}

const WEEKDAYS: [&str; 7] = ["MO", "TU", "WE", "TH", "FR", "SA", "SU"];

/// 一条日期规则（Things 的「＋」添加的一行）：同一频率下的 BY* 部分。
#[derive(Debug, Clone, PartialEq, Eq)]
struct Pattern {
    /// `(序号, 星期几)`：序号 0 表示每周的这一天（WEEKLY，或配 BYSETPOS 的星期几集合），
    /// ±1…±5 表示当月第 N 个（MONTHLY，YEARLY 配 BYMONTH）。
    byday: Vec<(i64, i64)>,
    bymonthday: Vec<i64>,
    /// 只用于 YEARLY：哪几个月。
    bymonth: Vec<i64>,
    /// 只配星期几的集合：当月这些星期几里的第 N 个（-1 = 最后一个），例如最后一个工作日。
    bysetpos: Option<i64>,
}

/// 解析后的规则（RFC 5545 子集）。`UNTIL` 含当日；`UNTIL` 与 `COUNT` 互斥。
/// 规则文本可以有几行（`\n` 分隔），每行一条 RRULE：频率、间隔相同，日期取并集（Things 的
/// 「每月第三个周二」加「每月 1 日」）。`UNTIL` / `COUNT` 作用于并集。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Rule {
    pub(crate) freq: Freq,
    pub(crate) interval: i64,
    patterns: Vec<Pattern>,
    pub(crate) until: Option<Day>,
    pub(crate) count: Option<i64>,
}

/// `YYYYMMDD`、`YYYYMMDDT…`（RFC 5545）或 `YYYY-MM-DD`。
fn parse_until(s: &str) -> Option<Day> {
    if s.len() >= 10 && s.as_bytes()[4] == b'-' {
        return Day::parse(&s[..10]).filter(|_| s.len() == 10);
    }
    let digits = s.get(..8)?;
    let rest = &s[8..];
    if !digits.bytes().all(|b| b.is_ascii_digit()) || !(rest.is_empty() || rest.starts_with('T')) {
        return None;
    }
    Day::parse(&format!(
        "{}-{}-{}",
        &digits[..4],
        &digits[4..6],
        &digits[6..8]
    ))
}

/// 一行 RRULE 解析出来的东西。
struct Line {
    freq: Freq,
    interval: i64,
    pattern: Pattern,
    until: Option<Day>,
    count: Option<i64>,
}

fn int_list(value: &str, key: &str, ok: impl Fn(i64) -> bool) -> Result<Vec<i64>, CoreError> {
    let mut out = Vec::new();
    for item in value.split(',') {
        let n = item
            .parse::<i64>()
            .ok()
            .filter(|n| ok(*n))
            .ok_or_else(|| invalid(format!("{key} `{item}`")))?;
        if !out.contains(&n) {
            out.push(n);
        }
    }
    Ok(out)
}

fn parse_line(text: &str) -> Result<Line, CoreError> {
    let mut freq = None;
    let mut interval = None;
    let mut byday = None;
    let mut bymonthday = None;
    let mut bymonth = None;
    let mut bysetpos = None;
    let mut until = None;
    let mut count = None;
    for part in text.split(';').filter(|p| !p.is_empty()) {
        let (key, value) = part
            .split_once('=')
            .ok_or_else(|| invalid(format!("`{part}` is not KEY=VALUE")))?;
        let dup = || invalid(format!("`{key}` appears twice in `{text}`"));
        match key {
            "FREQ" => {
                let f = match value {
                    "DAILY" => Freq::Daily,
                    "WEEKLY" => Freq::Weekly,
                    "MONTHLY" => Freq::Monthly,
                    "YEARLY" => Freq::Yearly,
                    _ => return Err(invalid(format!("unsupported FREQ `{value}`"))),
                };
                if freq.replace(f).is_some() {
                    return Err(dup());
                }
            }
            "INTERVAL" => {
                let n: i64 = value
                    .parse()
                    .ok()
                    .filter(|n| (1..=999).contains(n))
                    .ok_or_else(|| invalid(format!("INTERVAL `{value}` is not 1–999")))?;
                if interval.replace(n).is_some() {
                    return Err(dup());
                }
            }
            "BYDAY" => {
                let mut days = Vec::new();
                for item in value.split(',') {
                    let split = item.len().saturating_sub(2);
                    let (ord, wd) = item.split_at(split);
                    let wd = WEEKDAYS
                        .iter()
                        .position(|w| *w == wd)
                        .ok_or_else(|| invalid(format!("BYDAY `{item}`")))?
                        as i64;
                    let ord = if ord.is_empty() {
                        0
                    } else {
                        ord.parse::<i64>()
                            .ok()
                            .filter(|n| *n != 0 && n.abs() <= 5)
                            .ok_or_else(|| invalid(format!("BYDAY `{item}`")))?
                    };
                    if !days.contains(&(ord, wd)) {
                        days.push((ord, wd));
                    }
                }
                if byday.replace(days).is_some() {
                    return Err(dup());
                }
            }
            "BYMONTHDAY" => {
                let days = int_list(value, key, |d| d != 0 && d.abs() <= 31)?;
                if bymonthday.replace(days).is_some() {
                    return Err(dup());
                }
            }
            "BYMONTH" => {
                let months = int_list(value, key, |m| (1..=12).contains(&m))?;
                if bymonth.replace(months).is_some() {
                    return Err(dup());
                }
            }
            "BYSETPOS" => {
                let n: i64 = value
                    .parse()
                    .ok()
                    .filter(|n: &i64| *n != 0 && n.abs() <= 5)
                    .ok_or_else(|| invalid(format!("BYSETPOS `{value}` is not ±1–5")))?;
                if bysetpos.replace(n).is_some() {
                    return Err(dup());
                }
            }
            "UNTIL" => {
                let d = parse_until(value)
                    .ok_or_else(|| invalid(format!("UNTIL `{value}` is not a calendar day")))?;
                if until.replace(d).is_some() {
                    return Err(dup());
                }
            }
            "COUNT" => {
                let n: i64 = value
                    .parse()
                    .ok()
                    .filter(|n| *n >= 1)
                    .ok_or_else(|| invalid(format!("COUNT `{value}` is not positive")))?;
                if count.replace(n).is_some() {
                    return Err(dup());
                }
            }
            _ => return Err(invalid(format!("unsupported rule part `{key}`"))),
        }
    }
    let freq = freq.ok_or_else(|| invalid(format!("`{text}` has no FREQ")))?;
    if until.is_some() && count.is_some() {
        return Err(invalid("UNTIL and COUNT are mutually exclusive"));
    }
    let byday = byday.unwrap_or_default();
    let bymonthday = bymonthday.unwrap_or_default();
    let bymonth = bymonth.unwrap_or_default();
    let plain_days = !byday.is_empty() && byday.iter().all(|(o, _)| *o == 0);
    let ordinal_days = byday.iter().all(|(o, _)| *o != 0);
    // BYSETPOS 在一个月里挑：每月，或者每年的一个月份（每年 3 月最后一个工作日）。
    let one_month = freq == Freq::Monthly || (freq == Freq::Yearly && bymonth.len() == 1);
    if bysetpos.is_some() && (!one_month || !plain_days || !bymonthday.is_empty()) {
        return Err(invalid(
            "BYSETPOS only picks from a set of weekdays within one month such as MO,TU,WE,TH,FR",
        ));
    }
    if !bymonth.is_empty() && freq != Freq::Yearly {
        return Err(invalid("BYMONTH only applies to FREQ=YEARLY"));
    }
    match freq {
        Freq::Daily if !byday.is_empty() || !bymonthday.is_empty() => {
            return Err(invalid("FREQ=DAILY takes no BYDAY or BYMONTHDAY"))
        }
        Freq::Yearly if bymonth.is_empty() && (!byday.is_empty() || !bymonthday.is_empty()) => {
            return Err(invalid("yearly BYDAY or BYMONTHDAY needs a BYMONTH"))
        }
        Freq::Weekly if !bymonthday.is_empty() || !plain_days && !byday.is_empty() => {
            return Err(invalid("weekly BYDAY takes plain weekdays only"))
        }
        Freq::Monthly | Freq::Yearly if !byday.is_empty() && !bymonthday.is_empty() => {
            return Err(invalid("BYDAY and BYMONTHDAY cannot be combined"))
        }
        Freq::Monthly | Freq::Yearly if !ordinal_days && bysetpos.is_none() => {
            return Err(invalid(
                "monthly BYDAY needs an ordinal such as 2TU or -1FR",
            ))
        }
        _ => {}
    }
    Ok(Line {
        freq,
        interval: interval.unwrap_or(1),
        pattern: Pattern {
            byday,
            bymonthday,
            bymonth,
            bysetpos,
        },
        until,
        count,
    })
}

/// 当月第 `ord` 个星期 `wd`（负数从月末数）；不存在时 None。
fn nth_weekday(y: i64, m: i64, ord: i64, wd: i64) -> Option<Day> {
    let dim = days_in_month(y, m);
    let day = if ord > 0 {
        let first = Day::from_ymd(y, m, 1)?;
        1 + (wd - first.weekday()).rem_euclid(7) + 7 * (ord - 1)
    } else {
        let last = Day::from_ymd(y, m, dim)?;
        dim - (last.weekday() - wd).rem_euclid(7) - 7 * (-ord - 1)
    };
    Day::from_ymd(y, m, day)
}

impl Pattern {
    /// 这一行在某个月里的日期：第 N 个星期几不存在时跳过（§4.8），第 N 天不存在时落到月末。
    /// `default_day` 是没有 BY* 时用的日子（锚点的日）。
    fn days_in(&self, y: i64, m: i64, default_day: i64) -> Vec<Day> {
        let dim = days_in_month(y, m);
        if let Some(pos) = self.bysetpos {
            let set: Vec<i64> = self.byday.iter().map(|(_, w)| *w).collect();
            let all: Vec<Day> = (1..=dim)
                .filter_map(|d| Day::from_ymd(y, m, d))
                .filter(|d| set.contains(&d.weekday()))
                .collect();
            let at = if pos > 0 {
                usize::try_from(pos - 1).ok()
            } else {
                all.len()
                    .checked_sub(usize::try_from(-pos).unwrap_or(usize::MAX))
            };
            return at.and_then(|i| all.get(i).copied()).into_iter().collect();
        }
        if !self.byday.is_empty() {
            return self
                .byday
                .iter()
                .filter_map(|&(ord, wd)| nth_weekday(y, m, ord, wd))
                .collect();
        }
        let days = if self.bymonthday.is_empty() {
            vec![default_day]
        } else {
            self.bymonthday.clone()
        };
        // 第 N 天不存在时落到当月最后一天；规则不变，下个月照原样算。
        days.into_iter()
            .filter_map(|d| {
                let day = if d > 0 {
                    d.min(dim)
                } else {
                    (dim + 1 + d).max(1)
                };
                Day::from_ymd(y, m, day)
            })
            .collect()
    }

    fn canonical(&self, head: &str) -> String {
        let mut s = head.to_owned();
        if !self.bymonth.is_empty() {
            let items: Vec<String> = self.bymonth.iter().map(|m| m.to_string()).collect();
            s.push_str(&format!(";BYMONTH={}", items.join(",")));
        }
        if !self.byday.is_empty() {
            let mut days = self.byday.clone();
            days.sort();
            let items: Vec<String> = days
                .iter()
                .map(|(o, w)| {
                    let w = WEEKDAYS[*w as usize];
                    if *o == 0 {
                        w.to_owned()
                    } else {
                        format!("{o}{w}")
                    }
                })
                .collect();
            s.push_str(&format!(";BYDAY={}", items.join(",")));
        }
        if !self.bymonthday.is_empty() {
            let items: Vec<String> = self.bymonthday.iter().map(|d| d.to_string()).collect();
            s.push_str(&format!(";BYMONTHDAY={}", items.join(",")));
        }
        if let Some(pos) = self.bysetpos {
            s.push_str(&format!(";BYSETPOS={pos}"));
        }
        s
    }
}

impl Rule {
    pub(crate) fn parse(text: &str) -> Result<Rule, CoreError> {
        let lines: Vec<&str> = text
            .split('\n')
            .map(str::trim)
            .filter(|l| !l.is_empty())
            .collect();
        if lines.is_empty() {
            return Err(invalid(format!("`{text}` has no FREQ")));
        }
        let mut rule: Option<Rule> = None;
        for text in lines {
            let line = parse_line(text)?;
            let Some(r) = rule.as_mut() else {
                rule = Some(Rule {
                    freq: line.freq,
                    interval: line.interval,
                    patterns: vec![line.pattern],
                    until: line.until,
                    count: line.count,
                });
                continue;
            };
            if line.freq != r.freq || line.interval != r.interval {
                return Err(invalid("all day rules share one FREQ and INTERVAL"));
            }
            match (r.until, line.until) {
                (Some(a), Some(b)) if a != b => {
                    return Err(invalid("day rules have different UNTIL dates"))
                }
                (None, Some(b)) => r.until = Some(b),
                _ => {}
            }
            match (r.count, line.count) {
                (Some(a), Some(b)) if a != b => {
                    return Err(invalid("day rules have different COUNT values"))
                }
                (None, Some(b)) => r.count = Some(b),
                _ => {}
            }
            if r.until.is_some() && r.count.is_some() {
                return Err(invalid("UNTIL and COUNT are mutually exclusive"));
            }
            if !r.patterns.contains(&line.pattern) {
                r.patterns.push(line.pattern);
            }
        }
        Ok(rule.expect("at least one line"))
    }

    /// 规则本身（不含 `UNTIL` / `COUNT`，它们存在单独的列里，design.md §4.8）。几条日期规则各占一行。
    pub(crate) fn canonical(&self) -> String {
        let mut head = format!("FREQ={}", self.freq.as_str());
        if self.interval != 1 {
            head.push_str(&format!(";INTERVAL={}", self.interval));
        }
        self.patterns
            .iter()
            .map(|p| p.canonical(&head))
            .collect::<Vec<_>>()
            .join("\n")
    }

    /// 一个周期里的名义日期（几条日期规则的并集），升序；`k` 是第几个周期（0 = 锚点所在周期）。
    fn period(&self, anchor: Day, k: i64) -> Vec<Day> {
        let step = k * self.interval;
        let (ay, am, ad) = anchor.ymd();
        let mut out: Vec<Day> = match self.freq {
            Freq::Daily => vec![anchor.add_days(step)],
            Freq::Weekly => {
                // 以锚点所在周（周一开始）为第 0 周，只在周序号 % INTERVAL == 0 的周取 BYDAY。
                let week0 = anchor.add_days(-anchor.weekday());
                self.patterns
                    .iter()
                    .flat_map(|p| {
                        if p.byday.is_empty() {
                            vec![anchor.weekday()]
                        } else {
                            p.byday.iter().map(|(_, w)| *w).collect()
                        }
                    })
                    .map(|w| week0.add_days(7 * step + w))
                    .collect()
            }
            Freq::Monthly => {
                let months = am - 1 + step;
                let (y, m) = (ay + months.div_euclid(12), months.rem_euclid(12) + 1);
                self.patterns
                    .iter()
                    .flat_map(|p| p.days_in(y, m, ad))
                    .collect()
            }
            Freq::Yearly => {
                let y = ay + step;
                self.patterns
                    .iter()
                    .flat_map(|p| {
                        if p.bymonth.is_empty() {
                            // 2 月 29 日在非闰年落到 2 月 28 日。
                            Day::from_ymd(y, am, ad.min(days_in_month(y, am)))
                                .into_iter()
                                .collect()
                        } else {
                            p.bymonth
                                .iter()
                                .flat_map(|m| p.days_in(y, *m, ad))
                                .collect::<Vec<_>>()
                        }
                    })
                    .collect()
            }
        };
        out.sort();
        out.dedup();
        out
    }

    /// 从锚点起的名义期次，升序，含锚点（如果它本身是期次）。受 `UNTIL` 和 `COUNT` 约束。
    pub(crate) fn series(&self, anchor: Day) -> impl Iterator<Item = Day> + '_ {
        let mut k = 0;
        let mut buffer: std::collections::VecDeque<Day> = Default::default();
        let mut emitted = 0;
        std::iter::from_fn(move || loop {
            if self.count.is_some_and(|c| emitted >= c) {
                return None;
            }
            if let Some(d) = buffer.pop_front() {
                if self.until.is_some_and(|u| d > u) {
                    return None;
                }
                emitted += 1;
                return Some(d);
            }
            let period = self.period(anchor, k);
            k += 1;
            // 防止空转：周期已过 UNTIL 或超出可表示的年份就结束。
            let past = |d: &Day| self.until.is_some_and(|u| *d > u) || d.ymd().0 > 9999;
            if period.first().is_some_and(past) || k > 200_000 {
                return None;
            }
            buffer.extend(period.into_iter().filter(|d| *d >= anchor));
        })
    }

    /// 完成后模式：从 `day`（关闭日）加一个间隔。月、年遇到不存在的日期落到月末。
    pub(crate) fn step_after(&self, day: Day) -> Day {
        let (y, m, d) = day.ymd();
        match self.freq {
            Freq::Daily => day.add_days(self.interval),
            Freq::Weekly => day.add_days(7 * self.interval),
            Freq::Monthly | Freq::Yearly => {
                let months = m - 1
                    + if self.freq == Freq::Monthly {
                        self.interval
                    } else {
                        12 * self.interval
                    };
                let (y, m) = (y + months.div_euclid(12), months.rem_euclid(12) + 1);
                Day::from_ymd(y, m, d.min(days_in_month(y, m))).expect("clamped day exists")
            }
        }
    }
}

/// 纯函数：规则 `rrule`（可含 `UNTIL` / `COUNT`）从 `anchor` 起的名义期次中，晚于 `after`
/// 的前 `limit` 个（`after` 为空时从锚点开始）。日期都是 `YYYY-MM-DD`。
/// 规则或日期不合法时返回 `invalid_argument`。
pub fn repeat_dates(
    rrule: &str,
    anchor: &str,
    after: Option<&str>,
    limit: usize,
) -> Result<Vec<String>, CoreError> {
    let rule = Rule::parse(rrule)?;
    let anchor = crate::views::parse_day(anchor)?;
    let after = after.map(crate::views::parse_day).transpose()?;
    Ok(rule
        .series(anchor)
        .filter(|d| after.is_none_or(|a| *d > a))
        .take(limit)
        .map(|d| d.to_string())
        .collect())
}

// ---------------------------------------------------------------------------
// 模板、副本与命令（design.md §4.3）
// ---------------------------------------------------------------------------

use rusqlite::types::Value;
use rusqlite::{params, Connection, OptionalExtension};

use crate::domain::{ItemRow, ItemStatus, Section, SectionKind, When};
use crate::ops::{text, Ctx};
use crate::views::{self, Loaded};
use crate::{Command, View};

/// 两种模式（requirements §2.4）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RepeatMode {
    /// 固定日程：按锚点独立生成，未完成也继续，允许积压。
    Schedule,
    /// 完成后：首份立即出现，完成当前副本才以完成日计算下一份。
    AfterCompletion,
}

impl RepeatMode {
    pub fn as_str(&self) -> &'static str {
        match self {
            RepeatMode::Schedule => "schedule",
            RepeatMode::AfterCompletion => "after_completion",
        }
    }

    pub fn parse(s: &str) -> Option<RepeatMode> {
        match s {
            "schedule" => Some(RepeatMode::Schedule),
            "after_completion" => Some(RepeatMode::AfterCompletion),
            _ => None,
        }
    }
}

/// 规则状态：`Waiting` 是完成后模式在等当前副本完成；`Stopped` 的模板已转为普通项。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RepeatState {
    Active,
    Waiting,
    Paused,
    Stopped,
}

impl RepeatState {
    pub fn as_str(&self) -> &'static str {
        match self {
            RepeatState::Active => "active",
            RepeatState::Waiting => "waiting",
            RepeatState::Paused => "paused",
            RepeatState::Stopped => "stopped",
        }
    }

    fn parse(s: &str) -> RepeatState {
        match s {
            "waiting" => RepeatState::Waiting,
            "paused" => RepeatState::Paused,
            "stopped" => RepeatState::Stopped,
            _ => RepeatState::Active,
        }
    }
}

/// 设置或修改重复（RepeatPicker 的内容）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepeatSpec {
    pub mode: RepeatMode,
    /// RFC 5545 子集，可含 `UNTIL`（含当日）或 `COUNT`，写库时提取到列。
    pub rrule: String,
    /// 规则起点；为空时取任务的开始日，没有开始日取今天。
    pub anchor: Option<String>,
    /// 提前天数，仅固定日程：有值时重复日是截止日，出现日提前这么多天；`Some(0)` 当天截止。
    pub lead_days: Option<i64>,
    /// 副本的提醒时刻 `HH:MM`（C4 用）。
    pub reminder_time: Option<String>,
}

/// 行的重复身份：模板、副本，或计划视图里尚未生成的预测行。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RepeatKind {
    Template,
    Copy,
    Forecast,
}

impl RepeatKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            RepeatKind::Template => "template",
            RepeatKind::Copy => "copy",
            RepeatKind::Forecast => "forecast",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepeatInfo {
    pub kind: RepeatKind,
    pub rule_id: String,
    /// 模板的 ID：副本和预测行据此跳转到模板。
    pub template_id: String,
    /// 期次键（名义重复日），副本和预测行才有；改期不改变它。
    pub occurrence_date: Option<String>,
    /// 模板的下一次出现日（「重复」列表行首的灰色日期，I4）；只在 `Core::repeating_list` 里填，
    /// 暂停、等待中（完成后模式）、没有下一次时为空。
    pub next_appear: Option<String>,
}

/// 一条重复规则的当前值。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepeatRule {
    pub id: String,
    pub template_id: String,
    pub state: RepeatState,
    pub mode: RepeatMode,
    /// 不含 `UNTIL` / `COUNT` 的规则文本。
    pub rrule: String,
    pub anchor_date: String,
    pub lead_days: Option<i64>,
    pub reminder_time: Option<String>,
    pub until_date: Option<String>,
    /// 从 `next_date` 起还剩几个名义期次；`None` 不限次数。
    pub remaining_count: Option<i64>,
    /// 下一个尚未经过的名义重复日（固定日程的游标）；完成后模式是当前副本的日期。
    pub next_date: Option<String>,
}

/// RepeatPicker 预览的一次：出现日与截止日。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RepeatPreview {
    pub occurrence_date: String,
    pub appear: String,
    pub deadline: Option<String>,
}

/// 尚未落实的未来期次（C4 的提醒排期用）。期次键是 `(rule_id, occurrence_date)`。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct Occurrence {
    pub rule_id: String,
    pub template_id: String,
    pub title: String,
    pub occurrence_date: String,
    /// 出现日（副本的开始日）= 期次 − 提前天数。
    pub appear: String,
    pub deadline: Option<String>,
    pub reminder_time: Option<String>,
}

/// 视图读一行时附上重复身份。`template_rule` 是模板自己的未停止规则。
pub(crate) fn info(
    id: &str,
    template_rule: Option<String>,
    rule_id: Option<String>,
    occurrence: Option<String>,
    template_id: Option<String>,
) -> Option<RepeatInfo> {
    if let Some(rule_id) = template_rule {
        return Some(RepeatInfo {
            kind: RepeatKind::Template,
            rule_id,
            template_id: id.to_owned(),
            occurrence_date: None,
            next_appear: None,
        });
    }
    Some(RepeatInfo {
        kind: RepeatKind::Copy,
        rule_id: rule_id?,
        template_id: template_id.unwrap_or_default(),
        occurrence_date: occurrence,
        next_appear: None,
    })
}

/// 库里的一条规则。
#[derive(Debug, Clone)]
struct RuleRow {
    id: String,
    template_id: String,
    state: RepeatState,
    mode: RepeatMode,
    rrule: String,
    anchor: Day,
    lead_days: Option<i64>,
    reminder_time: Option<String>,
    until: Option<Day>,
    remaining: Option<i64>,
    next: Option<Day>,
}

impl RuleRow {
    /// 不带 COUNT 的规则：次数由 `remaining` 从游标往后数。
    fn rule(&self) -> Result<Rule, CoreError> {
        let mut rule = Rule::parse(&self.rrule)?;
        rule.until = self.until;
        rule.count = None;
        Ok(rule)
    }

    fn appear(&self, key: Day) -> Day {
        key.add_days(-self.lead_days.unwrap_or(0))
    }

    fn deadline(&self, key: Day) -> Option<Day> {
        self.lead_days.map(|_| key)
    }

    fn public(&self) -> RepeatRule {
        RepeatRule {
            id: self.id.clone(),
            template_id: self.template_id.clone(),
            state: self.state,
            mode: self.mode,
            rrule: self.rrule.clone(),
            anchor_date: self.anchor.to_string(),
            lead_days: self.lead_days,
            reminder_time: self.reminder_time.clone(),
            until_date: self.until.map(|d| d.to_string()),
            remaining_count: self.remaining,
            next_date: self.next.map(|d| d.to_string()),
        }
    }
}

/// 游标起的名义期次，受 `UNTIL` 和剩余次数约束。
fn keys<'r>(row: &RuleRow, rule: &'r Rule) -> impl Iterator<Item = Day> + 'r {
    let next = row.next;
    let limit = match (next, row.remaining) {
        (None, _) => 0,
        (Some(_), Some(n)) => n.max(0) as usize,
        (Some(_), None) => usize::MAX,
    };
    rule.series(row.anchor)
        .skip_while(move |d| next.is_some_and(|n| *d < n))
        .take(limit)
}

const RULE_COLUMNS: &str = "id, template_item_id, state, mode, rrule, anchor_date, lead_days,
    reminder_time, until_date, remaining_count, next_date";

fn read_rule(r: &rusqlite::Row<'_>) -> rusqlite::Result<RuleRow> {
    let day = |s: Option<String>| s.as_deref().and_then(Day::parse);
    Ok(RuleRow {
        id: r.get(0)?,
        template_id: r.get(1)?,
        state: RepeatState::parse(&r.get::<_, String>(2)?),
        mode: RepeatMode::parse(&r.get::<_, String>(3)?).unwrap_or(RepeatMode::Schedule),
        rrule: r.get(4)?,
        anchor: day(r.get(5)?).unwrap_or(Day::parse("1970-01-01").expect("epoch")),
        lead_days: r.get(6)?,
        reminder_time: r.get(7)?,
        until: day(r.get(8)?),
        remaining: r.get(9)?,
        next: day(r.get(10)?),
    })
}

fn load_rule(conn: &Connection, rule_id: &str) -> Result<RuleRow, CoreError> {
    conn.query_row(
        &format!("SELECT {RULE_COLUMNS} FROM repeat_rules WHERE id = ?1 AND deleted_at IS NULL"),
        [rule_id],
        read_rule,
    )
    .optional()?
    .ok_or_else(|| CoreError::NotFound {
        id: rule_id.to_owned(),
    })
}

/// 还在生效（未停止）的规则，用于 DayClock、预测行和提醒。
fn live_rules(conn: &Connection) -> Result<Vec<RuleRow>, CoreError> {
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {RULE_COLUMNS} FROM repeat_rules
         WHERE state != 'stopped' AND deleted_at IS NULL ORDER BY id"
    ))?;
    let rows = stmt.query_map([], read_rule)?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// 一行对应的规则：模板或副本都行，普通项返回 `invalid_argument`。
fn rule_of(loaded: &Loaded) -> Result<String, CoreError> {
    loaded
        .row
        .repeat
        .as_ref()
        .filter(|r| r.kind != RepeatKind::Forecast)
        .map(|r| r.rule_id.clone())
        .ok_or_else(|| invalid(format!("`{}` does not repeat", loaded.row.id)))
}

/// 期次键已被消费：有过副本（含已删除、已永久删除的墓碑）或被跳过。
fn consumed(conn: &Connection, rule_id: &str, key: Day) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM items WHERE repeat_rule_id = ?1 AND occurrence_date = ?2)
             OR EXISTS(SELECT 1 FROM skipped_occurrences
                       WHERE rule_id = ?1 AND occurrence_date = ?2 AND deleted_at IS NULL)",
        params![rule_id, key.to_string()],
        |r| r.get(0),
    )?)
}

fn copy_with_key(conn: &Connection, rule_id: &str, key: Day) -> Result<Option<String>, CoreError> {
    Ok(conn
        .query_row(
            "SELECT id FROM items WHERE repeat_rule_id = ?1 AND occurrence_date = ?2
               AND deleted_at IS NULL",
            params![rule_id, key.to_string()],
            |r| r.get(0),
        )
        .optional()?)
}

fn open_copies(conn: &Connection, rule_id: &str) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE repeat_rule_id = ?1 AND status = 'open'
               AND deleted_at IS NULL AND trashed_at IS NULL ORDER BY occurrence_date, id",
        )?
        .query_map([rule_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 模板不在（回收、永久删除）：DayClock 只推进游标，不生成。
fn template_gone(conn: &Connection, template_id: &str) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT NOT EXISTS(SELECT 1 FROM items WHERE id = ?1
           AND trashed_at IS NULL AND deleted_at IS NULL)",
        [template_id],
        |r| r.get(0),
    )?)
}

fn set_rule(ctx: &mut Ctx<'_>, rule_id: &str, cols: &[(&str, Value)]) -> Result<(), CoreError> {
    ctx.group.touch(ctx.conn, "repeat_rules", rule_id)?;
    crate::store::update_row(ctx.conn, "repeat_rules", rule_id, cols, ctx.now)?;
    Ok(())
}

fn day_value(d: Option<Day>) -> Value {
    d.map(|d| Value::Text(d.to_string())).unwrap_or(Value::Null)
}

fn int_value(n: Option<i64>) -> Value {
    n.map(Value::Integer).unwrap_or(Value::Null)
}

/// 校验后的设置。
struct Valid {
    mode: RepeatMode,
    rule: Rule,
    anchor: Option<Day>,
    lead_days: Option<i64>,
    reminder_time: Option<String>,
}

fn validate(spec: &RepeatSpec) -> Result<Valid, CoreError> {
    let rule = Rule::parse(&spec.rrule)?;
    let anchor = spec
        .anchor
        .as_deref()
        .map(crate::views::parse_day)
        .transpose()?;
    if let Some(n) = spec.lead_days {
        if spec.mode == RepeatMode::AfterCompletion {
            return Err(invalid("lead days only apply to a fixed schedule"));
        }
        if !(0..=365).contains(&n) {
            return Err(invalid(format!("lead days {n} is not 0–365")));
        }
    }
    if let Some(t) = &spec.reminder_time {
        if !crate::reminder::is_clock_time(t) {
            return Err(invalid(format!("`{t}` is not HH:MM")));
        }
    }
    Ok(Valid {
        mode: spec.mode,
        rule,
        anchor,
        lead_days: spec.lead_days,
        reminder_time: spec.reminder_time.clone(),
    })
}

/// 固定日程的起始游标：锚点起第一个不早于 `from` 的名义期次，及其后剩余的次数（含它）。
fn first_key_from(rule: &Rule, anchor: Day, from: Day) -> (Option<Day>, Option<i64>) {
    match rule.series(anchor).enumerate().find(|(_, d)| *d >= from) {
        Some((i, d)) => (Some(d), rule.count.map(|c| c - i as i64)),
        None => (None, rule.count.map(|_| 0)),
    }
}

/// ops::run 调用：命令开始前拒绝作用于模板的截止日、取消、重开命令，以及嵌套重复。
/// 改计划日期（`when.*`）作用于模板的下一期（`rows_to_date`）。
pub(crate) fn check(
    conn: &Connection,
    command: &Command,
    ids: &[String],
    _today: Day,
) -> Result<(), CoreError> {
    let template_ids = || -> Result<Vec<String>, CoreError> {
        Ok(conn
            .prepare_cached(
                "SELECT id FROM items WHERE is_template = 1
                   AND id IN (SELECT value FROM json_each(?1))",
            )?
            .query_map([views::serde_json_array(ids)], |r| r.get(0))?
            .collect::<Result<_, _>>()?)
    };
    match command {
        Command::SetDeadline { .. }
        | Command::ClearDeadline { .. }
        | Command::ShiftDeadline { .. }
        | Command::Cancel { .. }
        | Command::Reopen { .. } => {
            if let Some(t) = template_ids()?.first() {
                return Err(invalid(format!(
                    "`{t}` is a repeating template; change its rule or a copy instead"
                )));
            }
        }
        Command::Move { to, .. } => {
            let project = match to {
                crate::ListTarget::Project(p) => Some(p.clone()),
                crate::ListTarget::Heading(h) => conn
                    .query_row("SELECT project_id FROM headings WHERE id = ?1", [h], |r| {
                        r.get(0)
                    })
                    .optional()?,
                _ => None,
            };
            let into_template = match &project {
                Some(p) => conn
                    .query_row("SELECT is_template FROM items WHERE id = ?1", [p], |r| {
                        r.get::<_, bool>(0)
                    })
                    .optional()?
                    .unwrap_or(false),
                None => false,
            };
            if into_template && !template_ids()?.is_empty() {
                return Err(invalid(
                    "a repeating to-do cannot go inside a repeating project",
                ));
            }
        }
        _ => {}
    }
    Ok(())
}

/// 重复命令（ops::apply 分派过来）。
pub(crate) fn apply(ctx: &mut Ctx<'_>, command: &Command) -> Result<Option<String>, CoreError> {
    ctx.views.push(View::Upcoming);
    match command {
        Command::SetRepeat { id, spec } => {
            set_repeat(ctx, id, spec)?;
            Ok(None)
        }
        Command::EditRepeat { id, spec } => {
            edit_repeat(ctx, id, spec)?;
            Ok(None)
        }
        Command::PauseRepeat { ids } => {
            for rule_id in rules_of(ctx, ids)? {
                let row = load_rule(ctx.conn, &rule_id)?;
                if row.state != RepeatState::Stopped {
                    set_rule(ctx, &rule_id, &[("state", text("paused"))])?;
                }
            }
            Ok(None)
        }
        Command::ResumeRepeat { ids, next } => {
            let next = next.as_deref().map(crate::views::parse_day).transpose()?;
            for rule_id in rules_of(ctx, ids)? {
                resume(ctx, &rule_id, next)?;
            }
            Ok(None)
        }
        Command::StopRepeat { ids } => {
            for rule_id in rules_of(ctx, ids)? {
                let row = load_rule(ctx.conn, &rule_id)?;
                if row.state == RepeatState::Stopped {
                    continue;
                }
                set_rule(ctx, &rule_id, &[("state", text("stopped"))])?;
                // 停止：模板转普通项，保留已有副本与规则历史。
                ctx.set(&row.template_id, &[("is_template", Value::Integer(0))])?;
            }
            Ok(None)
        }
        Command::CreateNextOccurrence { id } => {
            let rule_id = rule_of(&ctx.item(id)?)?;
            let row = load_rule(ctx.conn, &rule_id)?;
            create_next(ctx, &row).map(Some)
        }
        Command::SkipOccurrence { id, date } => {
            let key = crate::views::parse_day(date)?;
            let rule_id = rule_of(&ctx.item(id)?)?;
            let row = load_rule(ctx.conn, &rule_id)?;
            if row.mode != RepeatMode::Schedule {
                return Err(invalid("only a fixed schedule has occurrences to skip"));
            }
            ensure_pending_key(ctx.conn, &row, key)?;
            reschedule::skip(ctx, &rule_id, key)?;
            Ok(None)
        }
        Command::CompleteOccurrence { id, date } => {
            let key = crate::views::parse_day(date)?;
            let rule_id = rule_of(&ctx.item(id)?)?;
            let row = load_rule(ctx.conn, &rule_id)?;
            complete_key(ctx, &row, key).map(Some)
        }
        Command::MaterialiseOccurrence { id, date } => {
            // 点击预测期次的通知（C4）：按期次键落实副本、不完成，再由界面定位。
            let key = crate::views::parse_day(date)?;
            let rule_id = rule_of(&ctx.item(id)?)?;
            let row = load_rule(ctx.conn, &rule_id)?;
            if row.mode != RepeatMode::Schedule || row.state == RepeatState::Stopped {
                return Err(invalid(format!("{key} is not an upcoming occurrence")));
            }
            ensure_pending_key(ctx.conn, &row, key)?;
            materialise(ctx, &row, key, row.appear(key)).map(Some)
        }
        Command::RescheduleRule { ids, to } => update_rule(ctx, ids, to),
        _ => unreachable!("not a repeat command"),
    }
}

/// 选中的模板或副本对应的规则，去重、保持顺序。
fn rules_of(ctx: &Ctx<'_>, ids: &[String]) -> Result<Vec<String>, CoreError> {
    let mut out: Vec<String> = Vec::new();
    for id in ids {
        let rule = rule_of(&ctx.item(id)?)?;
        if !out.contains(&rule) {
            out.push(rule);
        }
    }
    Ok(out)
}

/// 是游标之后（含游标）尚未消费的名义期次。
fn ensure_pending_key(conn: &Connection, row: &RuleRow, key: Day) -> Result<(), CoreError> {
    let rule = row.rule()?;
    let is_key = keys(row, &rule).take_while(|d| *d <= key).any(|d| d == key);
    if !is_key {
        return Err(invalid(format!("{key} is not an upcoming occurrence")));
    }
    if consumed(conn, &row.id, key)? {
        return Err(invalid(format!("{key} already has a copy or was skipped")));
    }
    Ok(())
}

fn set_repeat(ctx: &mut Ctx<'_>, id: &str, spec: &RepeatSpec) -> Result<(), CoreError> {
    let v = validate(spec)?;
    let item = ctx.item(id)?;
    let r = &item.row;
    if item.note() {
        return Err(invalid(format!("`{id}` is a note; notes do not repeat")));
    }
    if r.repeat.is_some() {
        return Err(invalid(format!(
            "`{id}` already repeats; edit its rule instead"
        )));
    }
    if r.status != ItemStatus::Open || r.trashed {
        return Err(invalid(format!("`{id}` is closed or in the trash")));
    }
    // 重复项目下的任务不再嵌套重复；含重复任务的项目也不能设重复。
    if let Some(p) = &r.project_id {
        if ctx.item(p)?.template() {
            return Err(invalid("a to-do inside a repeating project cannot repeat"));
        }
    }
    if item.project() {
        let nested: bool = ctx.conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM items WHERE project_id = ?1 AND is_template = 1
               AND deleted_at IS NULL)",
            [id],
            |row| row.get(0),
        )?;
        if nested {
            return Err(invalid("this project contains a repeating to-do"));
        }
    }
    let anchor = v.anchor.or_else(|| item.start_day()).unwrap_or(ctx.today);
    ctx.set(id, &[("is_template", Value::Integer(1))])?;
    let rule_id = uuid::Uuid::now_v7().to_string();
    ctx.group.touch(ctx.conn, "repeat_rules", &rule_id)?;
    ctx.conn.execute(
        "INSERT INTO repeat_rules (id, template_item_id, state, mode, rrule, anchor_date,
                                   lead_days, reminder_time, until_date, created_at, updated_at)
         VALUES (?1, ?2, 'active', ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?9)",
        params![
            rule_id,
            id,
            v.mode.as_str(),
            v.rule.canonical(),
            anchor.to_string(),
            v.lead_days,
            v.reminder_time,
            v.rule.until.map(|d| d.to_string()),
            ctx.now
        ],
    )?;
    start(ctx, &rule_id, &v.rule, anchor)
}

/// 新规则（或改过的规则）开始：固定日程把游标放在第一个不早于今天的名义期次并补齐今天；
/// 完成后模式在今天生成首份（已有开放副本时不再生成）。
fn start(ctx: &mut Ctx<'_>, rule_id: &str, rule: &Rule, anchor: Day) -> Result<(), CoreError> {
    let row = load_rule(ctx.conn, rule_id)?;
    match row.mode {
        RepeatMode::Schedule => {
            let (next, remaining) = first_key_from(rule, anchor, ctx.today);
            let state = if row.state == RepeatState::Paused {
                "paused"
            } else {
                "active"
            };
            set_rule(
                ctx,
                rule_id,
                &[
                    ("state", text(state)),
                    ("next_date", day_value(next)),
                    ("remaining_count", int_value(remaining)),
                ],
            )?;
            let row = load_rule(ctx.conn, rule_id)?;
            catch_up(ctx, &row)?;
        }
        RepeatMode::AfterCompletion => {
            let state = if row.state == RepeatState::Paused {
                "paused"
            } else {
                "waiting"
            };
            let mut remaining = rule.count;
            let mut next = None;
            if state == "waiting" && open_copies(ctx.conn, rule_id)?.is_empty() {
                let today = ctx.today;
                if !consumed(ctx.conn, rule_id, today)? {
                    materialise(ctx, &row, today, today)?;
                    remaining = remaining.map(|n| n - 1);
                }
                next = Some(today);
            }
            set_rule(
                ctx,
                rule_id,
                &[
                    ("state", text(state)),
                    ("next_date", day_value(next)),
                    ("remaining_count", int_value(remaining)),
                ],
            )?;
        }
    }
    Ok(())
}

fn edit_repeat(ctx: &mut Ctx<'_>, id: &str, spec: &RepeatSpec) -> Result<(), CoreError> {
    let v = validate(spec)?;
    let rule_id = rule_of(&ctx.item(id)?)?;
    let row = load_rule(ctx.conn, &rule_id)?;
    if row.state == RepeatState::Stopped {
        return Err(invalid("this rule was stopped"));
    }
    let anchor = v.anchor.unwrap_or(ctx.today);
    set_rule(
        ctx,
        &rule_id,
        &[
            ("mode", text(v.mode.as_str())),
            ("rrule", text(&v.rule.canonical())),
            ("anchor_date", text(&anchor.to_string())),
            ("lead_days", int_value(v.lead_days)),
            (
                "reminder_time",
                v.reminder_time
                    .clone()
                    .map(Value::Text)
                    .unwrap_or(Value::Null),
            ),
            ("until_date", day_value(v.rule.until)),
        ],
    )?;
    start(ctx, &rule_id, &v.rule, anchor)
}

fn resume(ctx: &mut Ctx<'_>, rule_id: &str, next: Option<Day>) -> Result<(), CoreError> {
    let row = load_rule(ctx.conn, rule_id)?;
    if row.state != RepeatState::Paused {
        return Ok(());
    }
    match row.mode {
        RepeatMode::Schedule => {
            // 暂停期间不补：从未过去的出现日继续。
            let rule = row.rule()?;
            let today = ctx.today;
            let mut passed = 0;
            let mut cursor = None;
            for key in keys(&row, &rule) {
                if row.appear(key) >= today {
                    cursor = Some(key);
                    break;
                }
                passed += 1;
            }
            set_rule(
                ctx,
                rule_id,
                &[
                    ("state", text("active")),
                    ("next_date", day_value(cursor)),
                    (
                        "remaining_count",
                        int_value(row.remaining.map(|n| n - passed)),
                    ),
                ],
            )?;
            let row = load_rule(ctx.conn, rule_id)?;
            catch_up(ctx, &row)?;
        }
        RepeatMode::AfterCompletion => {
            // 取消后暂停的完成后规则：恢复时显式选择下一日，默认今天。
            let day = next.unwrap_or(ctx.today);
            let mut remaining = row.remaining;
            if open_copies(ctx.conn, rule_id)?.is_empty() && !consumed(ctx.conn, rule_id, day)? {
                if remaining == Some(0) {
                    return Err(invalid("this rule has no occurrences left"));
                }
                materialise(ctx, &row, day, day)?;
                remaining = remaining.map(|n| n - 1);
            }
            set_rule(
                ctx,
                rule_id,
                &[
                    ("state", text("waiting")),
                    ("next_date", day_value(Some(day))),
                    ("remaining_count", int_value(remaining)),
                ],
            )?;
        }
    }
    Ok(())
}

/// 固定日程：游标起出现日不晚于今天的期次逐个补齐（不跳过积压），推进游标和剩余次数。
/// 模板不在时只推进、不生成。返回新副本的 ID。
fn catch_up(ctx: &mut Ctx<'_>, row: &RuleRow) -> Result<Vec<String>, CoreError> {
    if row.state != RepeatState::Active || row.mode != RepeatMode::Schedule {
        return Ok(Vec::new());
    }
    let rule = row.rule()?;
    let today = ctx.today;
    let mut due = Vec::new();
    let mut cursor = None;
    for key in keys(row, &rule) {
        if row.appear(key) > today {
            cursor = Some(key);
            break;
        }
        due.push(key);
    }
    if due.is_empty() {
        return Ok(Vec::new());
    }
    let generate = !template_gone(ctx.conn, &row.template_id)?;
    let mut made = Vec::new();
    for key in &due {
        if generate && !consumed(ctx.conn, &row.id, *key)? {
            made.push(materialise(ctx, row, *key, row.appear(*key))?);
        }
    }
    set_rule(
        ctx,
        &row.id,
        &[
            ("next_date", day_value(cursor)),
            (
                "remaining_count",
                int_value(row.remaining.map(|n| n - due.len() as i64)),
            ),
        ],
    )?;
    Ok(made)
}

/// 「创建下一份」：固定日程落实游标起第一个未消费的期次；完成后模式在没有开放副本时于今天生成。
fn create_next(ctx: &mut Ctx<'_>, row: &RuleRow) -> Result<String, CoreError> {
    if row.state == RepeatState::Stopped {
        return Err(invalid("this rule was stopped"));
    }
    match row.mode {
        RepeatMode::Schedule => {
            let rule = row.rule()?;
            for key in keys(row, &rule).take(10_000) {
                if !consumed(ctx.conn, &row.id, key)? {
                    return materialise(ctx, row, key, row.appear(key));
                }
            }
            Err(invalid("this rule has no occurrences left"))
        }
        RepeatMode::AfterCompletion => {
            if !open_copies(ctx.conn, &row.id)?.is_empty() {
                return Err(invalid("the current copy is still open"));
            }
            let today = ctx.today;
            if consumed(ctx.conn, &row.id, today)? {
                return Err(invalid("today's copy already exists"));
            }
            let id = materialise(ctx, row, today, today)?;
            set_rule(
                ctx,
                &row.id,
                &[
                    ("state", text("waiting")),
                    ("next_date", day_value(Some(today))),
                    ("remaining_count", int_value(row.remaining.map(|n| n - 1))),
                ],
            )?;
            Ok(id)
        }
    }
}

/// 提前完成一个期次：按期次键取出已有副本或新建，然后完成。同一事务，同一期次只有一份。
fn complete_key(ctx: &mut Ctx<'_>, row: &RuleRow, key: Day) -> Result<String, CoreError> {
    let id = match copy_with_key(ctx.conn, &row.id, key)? {
        Some(id) => id,
        None => {
            if row.mode != RepeatMode::Schedule || row.state == RepeatState::Stopped {
                return Err(invalid(format!("{key} is not an upcoming occurrence")));
            }
            ensure_pending_key(ctx.conn, row, key)?;
            materialise(ctx, row, key, row.appear(key))?
        }
    };
    crate::ops::close(ctx, std::slice::from_ref(&id), ItemStatus::Completed)?;
    Ok(id)
}

/// 勾选模板：完成最近一期（最早的开放副本，没有则游标起第一个未消费的期次），模板本身不关闭。
pub(crate) fn complete_template(ctx: &mut Ctx<'_>, template_id: &str) -> Result<(), CoreError> {
    let rule_id = rule_of(&ctx.item(template_id)?)?;
    let row = load_rule(ctx.conn, &rule_id)?;
    if let Some(open) = open_copies(ctx.conn, &rule_id)?.first() {
        return crate::ops::close(ctx, std::slice::from_ref(open), ItemStatus::Completed)
            .map(|_| ());
    }
    if row.mode != RepeatMode::Schedule {
        return Ok(());
    }
    let rule = row.rule()?;
    let next = keys(&row, &rule)
        .take(10_000)
        .find(|k| !consumed(ctx.conn, &rule_id, *k).unwrap_or(true));
    if let Some(key) = next {
        complete_key(ctx, &row, key)?;
    }
    Ok(())
}

/// 关闭一个副本之后（ops::close 调用）：完成后模式以关闭日加间隔生成下一份；取消则暂停。
/// 只有当前这一份（没有其他开放副本）才推动规则。
pub(crate) fn after_close(
    ctx: &mut Ctx<'_>,
    item: &Loaded,
    status: ItemStatus,
) -> Result<(), CoreError> {
    let Some(info) = item
        .row
        .repeat
        .as_ref()
        .filter(|r| r.kind == RepeatKind::Copy)
    else {
        return Ok(());
    };
    let row = load_rule(ctx.conn, &info.rule_id)?;
    if row.mode != RepeatMode::AfterCompletion || row.state != RepeatState::Waiting {
        return Ok(());
    }
    if !open_copies(ctx.conn, &row.id)?.is_empty() {
        return Ok(());
    }
    if status == ItemStatus::Canceled {
        // Errand 取消策略：暂停等待用户恢复，不擅自视为完成。
        return set_rule(ctx, &row.id, &[("state", text("paused"))]);
    }
    let next = row.rule()?.step_after(ctx.today);
    let exhausted = row.remaining.is_some_and(|n| n <= 0) || row.until.is_some_and(|u| next > u);
    if exhausted || consumed(ctx.conn, &row.id, next)? {
        return set_rule(ctx, &row.id, &[("next_date", Value::Null)]);
    }
    materialise(ctx, &row, next, next)?;
    set_rule(
        ctx,
        &row.id,
        &[
            ("next_date", day_value(Some(next))),
            ("remaining_count", int_value(row.remaining.map(|n| n - 1))),
        ],
    )
}

/// 按期次键生成一份副本：复制模板的标题、备注、容器、清单（不带勾选），项目连同分组标题和
/// 子任务（新 ID、勾选清空）。出现日为开始日；有提前天数时期次就是截止日。
fn materialise(
    ctx: &mut Ctx<'_>,
    row: &RuleRow,
    key: Day,
    appear: Day,
) -> Result<String, CoreError> {
    let (kind, title, notes, area, project, heading): (
        String,
        String,
        String,
        Option<String>,
        Option<String>,
        Option<String>,
    ) = ctx.conn.query_row(
        "SELECT kind, title, notes, area_id, project_id, heading_id FROM items WHERE id = ?1",
        [&row.template_id],
        |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
            ))
        },
    )?;
    let id = uuid::Uuid::now_v7().to_string();
    ctx.touch(&id)?;
    ctx.conn.execute(
        "INSERT INTO items (id, kind, title, notes, area_id, project_id, heading_id, start_bucket,
                            start_date, deadline, reminder_time, sort_order, repeat_rule_id,
                            occurrence_date, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, 'dated', ?8, ?9, ?10, ?11, ?12, ?13, ?14, ?14)",
        params![
            id,
            kind,
            title,
            notes,
            area,
            project,
            heading,
            appear.to_string(),
            row.deadline(key).map(|d| d.to_string()),
            row.reminder_time,
            ctx.next_sort()?,
            row.id,
            key.to_string(),
            ctx.now
        ],
    )?;
    copy_checklist(ctx, &row.template_id, &id)?;
    copy_tags(ctx, &row.template_id, &id)?;
    if kind == "project" {
        copy_subtree(ctx, &row.template_id, &id)?;
    }
    Ok(id)
}

/// 清单子项复制到副本，勾选清空（模板内清单不可勾选，副本从未完成开始）。
pub(crate) fn copy_checklist(ctx: &mut Ctx<'_>, from: &str, to: &str) -> Result<(), CoreError> {
    let lines: Vec<(String, f64)> = ctx
        .conn
        .prepare_cached(
            "SELECT title, sort_order FROM checklist_items
             WHERE item_id = ?1 AND deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([from], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    for (title, order) in lines {
        let cid = uuid::Uuid::now_v7().to_string();
        ctx.group.touch(ctx.conn, "checklist_items", &cid)?;
        ctx.conn.execute(
            "INSERT INTO checklist_items (id, item_id, title, done, sort_order, created_at, updated_at)
             VALUES (?1, ?2, ?3, 0, ?4, ?5, ?5)",
            params![cid, to, title, order, ctx.now],
        )?;
    }
    Ok(())
}

/// 标签关系复制到副本（item_tags 从第 5 版起有 `id`，撤销栈能记录它的行）。规则见 organize.rs。
fn copy_tags(ctx: &mut Ctx<'_>, from: &str, to: &str) -> Result<(), CoreError> {
    crate::organize::copy_tags(ctx, from, to)
}

/// 项目副本：分组标题和子任务都用新 ID，子任务的分组标题重映射到副本的分组标题。
fn copy_subtree(ctx: &mut Ctx<'_>, from: &str, to: &str) -> Result<(), CoreError> {
    let headings: Vec<(String, String, f64)> = ctx
        .conn
        .prepare_cached(
            "SELECT id, title, sort_order FROM headings
             WHERE project_id = ?1 AND deleted_at IS NULL AND archived_at IS NULL
             ORDER BY sort_order, id",
        )?
        .query_map([from], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<Result<_, _>>()?;
    let mut mapped = std::collections::HashMap::new();
    for (old, title, order) in headings {
        let hid = uuid::Uuid::now_v7().to_string();
        ctx.group.touch(ctx.conn, "headings", &hid)?;
        ctx.conn.execute(
            "INSERT INTO headings (id, project_id, title, sort_order, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?5)",
            params![hid, to, title, order, ctx.now],
        )?;
        mapped.insert(old, hid);
    }
    let children: Vec<(String, String, String, String, Option<String>, String)> = ctx
        .conn
        .prepare_cached(
            "SELECT id, kind, title, notes, heading_id, start_bucket FROM items
             WHERE project_id = ?1 AND deleted_at IS NULL AND trashed_at IS NULL
               -- 归档分组里的注留在原项目（N31）；那里的任务都已关闭。
               AND NOT (kind = 'note' AND heading_id IS NOT NULL AND heading_id IN
                        (SELECT id FROM headings WHERE archived_at IS NOT NULL))
             ORDER BY sort_order, id",
        )?
        .query_map([from], |r| {
            Ok((
                r.get(0)?,
                r.get(1)?,
                r.get(2)?,
                r.get(3)?,
                r.get(4)?,
                r.get(5)?,
            ))
        })?
        .collect::<Result<_, _>>()?;
    for (old, kind, title, notes, heading, bucket) in children {
        let cid = uuid::Uuid::now_v7().to_string();
        let heading = heading.and_then(|h| mapped.get(&h).cloned());
        // 模板子树里的日期对副本没有意义：某天保留，其余都是随时。
        let bucket = if bucket == "someday" {
            "someday"
        } else {
            "anytime"
        };
        ctx.touch(&cid)?;
        ctx.conn.execute(
            "INSERT INTO items (id, kind, title, notes, project_id, heading_id, start_bucket,
                                sort_order, created_at, updated_at)
             VALUES (?1, ?9, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?8)",
            params![
                cid,
                title,
                notes,
                to,
                heading,
                bucket,
                ctx.next_sort()?,
                ctx.now,
                kind
            ],
        )?;
        copy_checklist(ctx, &old, &cid)?;
        copy_tags(ctx, &old, &cid)?;
    }
    Ok(())
}

/// DayClock（design.md §4.2 第 1 步）：每条生效的固定日程规则按出现日补齐到今天。
/// 系统维护，不进撤销栈；副本、子树、游标与剩余次数和补归档同一事务提交。返回新副本的 ID。
pub(crate) fn generate_due(conn: &Connection, today: Day) -> Result<Vec<String>, CoreError> {
    let mut ctx = Ctx::new(conn, "dayclock", today);
    let mut made = Vec::new();
    for row in live_rules(conn)? {
        made.extend(catch_up(&mut ctx, &row)?);
    }
    for id in &ctx.touched {
        crate::store::index_item(conn, id)?;
    }
    Ok(made)
}

/// 新副本连同项目副本里的子任务：它们都是这次新出现的行。
pub(crate) fn with_children(
    conn: &Connection,
    copies: &[String],
) -> Result<Vec<String>, CoreError> {
    let mut all = copies.to_vec();
    if !copies.is_empty() {
        let mut stmt = conn.prepare_cached(
            "SELECT id FROM items WHERE project_id IN (SELECT value FROM json_each(?1))",
        )?;
        let children = stmt.query_map([views::serde_json_array(copies)], |r| r.get(0))?;
        all.extend(children.collect::<Result<Vec<_>, _>>()?);
    }
    Ok(all)
}

/// 预测行和提醒共用：生效的固定日程规则中，出现日在 `[from, to]` 内、未落实也未跳过的期次。
/// 模板不在（回收、删除）的规则没有预测。
fn pending(conn: &Connection, from: Day, to: Day) -> Result<Vec<(RuleRow, Day)>, CoreError> {
    let mut out = Vec::new();
    for row in live_rules(conn)? {
        if row.state != RepeatState::Active
            || row.mode != RepeatMode::Schedule
            || template_gone(conn, &row.template_id)?
        {
            continue;
        }
        let rule = row.rule()?;
        for key in keys(&row, &rule) {
            let appear = row.appear(key);
            if appear > to {
                break;
            }
            if appear >= from && !consumed(conn, &row.id, key)? {
                out.push((row.clone(), key));
            }
        }
    }
    Ok(out)
}

/// 预测期次的窗口终点：当前月份之后第 `FORECAST_MONTHS_AHEAD` 个月的月末。
fn window_end(today: Day) -> Day {
    let mut m = today.first_of_month();
    for _ in 0..=views::FORECAST_MONTHS_AHEAD {
        m = m.next_month();
    }
    m.add_days(-1)
}

/// 一批期次的预测行（虚线框），连同出现日：模板的内容，排期和截止日是这一期的。
fn forecast_rows(
    conn: &Connection,
    pending: Vec<(RuleRow, Day)>,
    today: Day,
) -> Result<Vec<(Day, ItemRow)>, CoreError> {
    let mut templates: std::collections::HashMap<String, ItemRow> = Default::default();
    let mut out = Vec::with_capacity(pending.len());
    for (row, key) in pending {
        let template = match templates.get(&row.template_id) {
            Some(t) => t.clone(),
            None => {
                let t = views::load_one(conn, &row.template_id, today)?.row;
                templates.insert(row.template_id.clone(), t.clone());
                t
            }
        };
        let appear = row.appear(key);
        out.push((appear, forecast_of(&template, &row, key)));
    }
    Ok(out)
}

/// 一期的预测行：模板的内容，出现日、截止日、提醒是这一期的。预测行的数学只有这一处
/// （出现日、截止日走 `RuleRow::appear`/`deadline`），列表和单行读法都用它。
fn forecast_of(template: &ItemRow, row: &RuleRow, key: Day) -> ItemRow {
    ItemRow {
        id: format!("{}@{key}", row.template_id),
        status: ItemStatus::Open,
        when: When::On {
            date: row.appear(key).to_string(),
            evening: false,
        },
        deadline: row.deadline(key).map(|d| d.to_string()),
        reminder_time: row.reminder_time.clone(),
        closed_day: None,
        logged: false,
        trashed: false,
        in_today: false,
        overdue: false,
        version: 0,
        repeat: Some(RepeatInfo {
            kind: RepeatKind::Forecast,
            rule_id: row.id.clone(),
            template_id: row.template_id.clone(),
            occurrence_date: Some(key.to_string()),
            next_appear: None,
        }),
        ..template.clone()
    }
}

/// 一期的预测行（N56，`模板ID@期次`）：选中一行时读它，和计划视图里同一期的行逐字段相同。
/// 不是预测行的 ID、模板不存在或已彻底删除、模板没有规则时为 `None`（调用方照 `item()` 报 `not_found`）。
pub(crate) fn forecast_row(
    conn: &Connection,
    id: &str,
    today: Day,
) -> Result<Option<ItemRow>, CoreError> {
    let Some((template_id, key)) = forecast_key(id) else {
        return Ok(None);
    };
    let Some(template) = views::load_ids(conn, &[template_id.to_owned()], today)?.pop() else {
        return Ok(None);
    };
    let Some(info) = template.row.repeat.as_ref().filter(|_| !template.deleted()) else {
        return Ok(None);
    };
    let row = load_rule(conn, &info.rule_id)?;
    Ok(Some(forecast_of(&template.row, &row, key)))
}

/// 模板下一期的出现日（N56，「重复」列表行首的日期块）：暂停、等待中、停止、没有下一期时为 `None`。
/// 只读一条规则，不查整张「重复」表。
pub(crate) fn next_appear(
    conn: &Connection,
    id: &str,
    today: Day,
) -> Result<Option<String>, CoreError> {
    let item = views::load_one(conn, id, today)?;
    let Some(info) = item.row.repeat.as_ref() else {
        return Ok(None);
    };
    Ok(occurrence_dates(conn, &info.rule_id, None)?.map(|d| d.appear.to_string()))
}

/// 某一天的页（N34）里的预测行：在 `day` 出现、未落实也未跳过的期次，多远的一天都算。
pub(crate) fn forecasts_on(
    conn: &Connection,
    day: Day,
    today: Day,
) -> Result<Vec<ItemRow>, CoreError> {
    let rows = forecast_rows(conn, pending(conn, day, day)?, today)?;
    Ok(rows.into_iter().map(|(_, row)| row).collect())
}

/// 计划视图：把窗口内未落实、未跳过的未来期次作为预测行插进对应的天或月（虚线框）。
pub(crate) fn add_forecasts(
    conn: &Connection,
    sections: &mut Vec<Section>,
    today: Day,
) -> Result<(), CoreError> {
    let last_daily = today.add_days(views::UPCOMING_DAYS);
    let pending = pending(conn, today.add_days(1), window_end(today))?;
    for (appear, forecast) in forecast_rows(conn, pending, today)? {
        let kind = if appear <= last_daily {
            SectionKind::Day(appear.to_string())
        } else {
            SectionKind::Month(appear.first_of_month().to_string())
        };
        let section = match sections.iter_mut().position(|s| s.kind == kind) {
            Some(n) => &mut sections[n],
            None => {
                sections.push(Section {
                    kind,
                    rows: Vec::new(),
                });
                sections.last_mut().expect("just pushed")
            }
        };
        // 月份分组按日期排；同一天里预测行排在真实行后面。
        let at = section
            .rows
            .iter()
            .position(|r| row_day(r).is_some_and(|d| d > appear))
            .unwrap_or(section.rows.len());
        section.rows.insert(at, forecast);
    }
    // 新加的月份分组（例如本月余下的日子）要排回日期顺序：逐日分组在前，月份在后。
    sections.sort_by_key(|s| match &s.kind {
        SectionKind::Day(d) => (0, d.clone()),
        SectionKind::Month(d) => (1, d.clone()),
        _ => (2, String::new()),
    });
    Ok(())
}

/// 计划视图里一行归到的日期：开始日优先，否则截止日。
fn row_day(r: &ItemRow) -> Option<Day> {
    match &r.when {
        When::On { date, .. } => Day::parse(date),
        _ => r.deadline.as_deref().and_then(Day::parse),
    }
}

// ---------- 只读查询（Core 的公开方法调用） ----------

pub(crate) fn rule_for(conn: &Connection, id: &str, today: Day) -> Result<RepeatRule, CoreError> {
    let item = views::load_one(conn, id, today)?;
    let rule_id = match &item.row.repeat {
        Some(r) => r.rule_id.clone(),
        None => {
            return Err(CoreError::NotFound {
                id: format!("repeat rule of {id}"),
            })
        }
    };
    Ok(load_rule(conn, &rule_id)?.public())
}

pub(crate) fn copies(
    conn: &Connection,
    rule_id: &str,
    today: Day,
) -> Result<Vec<ItemRow>, CoreError> {
    let ids: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM items WHERE repeat_rule_id = ?1 AND deleted_at IS NULL
             ORDER BY occurrence_date, id",
        )?
        .query_map([rule_id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let mut rows: Vec<ItemRow> = views::load_ids(conn, &ids, today)?
        .into_iter()
        .map(|l| l.row)
        .collect();
    rows.sort_by(|a, b| {
        let key = |r: &ItemRow| r.repeat.as_ref().and_then(|x| x.occurrence_date.clone());
        key(a).cmp(&key(b)).then_with(|| a.id.cmp(&b.id))
    });
    Ok(rows)
}

/// 「重复任务」列表：未回收的模板，按标题。
pub(crate) fn templates(conn: &Connection, today: Day) -> Result<Vec<ItemRow>, CoreError> {
    let ids: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM items WHERE is_template = 1 AND deleted_at IS NULL
               AND trashed_at IS NULL ORDER BY title, id",
        )?
        .query_map([], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let mut rows: Vec<ItemRow> = views::load_ids(conn, &ids, today)?
        .into_iter()
        .map(|l| l.row)
        .collect();
    rows.sort_by(|a, b| a.title.cmp(&b.title).then_with(|| a.id.cmp(&b.id)));
    Ok(rows)
}

/// 「重复」列表（I4，Things 的 Repeating）：未回收的模板，分组像随时——先是不属于领域和项目的，
/// 再按侧栏顺序每个领域、项目一组；组内按下一次出现日（最近的在前），没有下一次的排在组尾。
/// 暂停的、等待中的（完成后模式等当前副本完成）在最后的「已暂停」组，按标题。
/// N13：提前生成、排在以后的未完成副本也列进来（Things：「Templates and their copies appear in the Repeating list」），
/// 按它的开始日和模板一起排；`next_appear` 是它的开始日（行首的日期块）。
pub(crate) fn repeating_list(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    let mut active: Vec<(Option<Day>, ItemRow)> = Vec::new();
    let mut paused: Vec<ItemRow> = Vec::new();
    for mut row in templates(conn, today)? {
        let Some(info) = row.repeat.as_mut() else {
            continue;
        };
        let rule = load_rule(conn, &info.rule_id)?;
        if rule.state != RepeatState::Stopped {
            active.extend(upcoming_copies(conn, &rule.id, today)?);
        }
        match (rule.state, rule.mode) {
            (RepeatState::Active, RepeatMode::Schedule) => {
                let next = next_unconsumed(conn, &rule)?.map(|k| rule.appear(k));
                info.next_appear = next.map(|d| d.to_string());
                active.push((next, row));
            }
            (RepeatState::Stopped, _) => {}
            _ => paused.push(row),
        }
    }
    active.sort_by(|(a, ra), (b, rb)| {
        (a.is_none(), a)
            .cmp(&(b.is_none(), b))
            .then_with(|| ra.title.cmp(&rb.title))
            .then_with(|| ra.id.cmp(&rb.id))
    });
    let mut sections =
        views::group_by_container(conn, active.into_iter().map(|(_, r)| r).collect())?;
    if !paused.is_empty() {
        sections.push(Section {
            kind: SectionKind::Paused,
            rows: paused,
        });
    }
    Ok(sections)
}

/// 一条规则开始日在今天以后、还没关闭的副本（「重复」列表，N13），带上开始日。
fn upcoming_copies(
    conn: &Connection,
    rule_id: &str,
    today: Day,
) -> Result<Vec<(Option<Day>, ItemRow)>, CoreError> {
    let ids = open_copies(conn, rule_id)?;
    let mut out = Vec::new();
    for loaded in views::load_ids(conn, &ids, today)? {
        let mut row = loaded.row;
        let When::On { date, .. } = &row.when else {
            continue;
        };
        let Some(start) = Day::parse(date).filter(|d| *d > today) else {
            continue;
        };
        if row.logged {
            continue;
        }
        if let Some(info) = row.repeat.as_mut() {
            info.next_appear = Some(start.to_string());
        }
        out.push((Some(start), row));
    }
    Ok(out)
}

/// 游标起第一个尚未消费（没有副本、没被跳过）的名义期次。
fn next_unconsumed(conn: &Connection, row: &RuleRow) -> Result<Option<Day>, CoreError> {
    let rule = row.rule()?;
    for key in keys(row, &rule).take(10_000) {
        if !consumed(conn, &row.id, key)? {
            return Ok(Some(key));
        }
    }
    Ok(None)
}

/// 模板一期的日子（N30，拷贝为文本、JSON）。
pub(crate) struct OccurrenceDates {
    pub(crate) appear: Day,
    pub(crate) deadline: Option<Day>,
    pub(crate) reminder_time: Option<String>,
}

/// 模板的一期（`key` 为 `None` 是它的下一期）的出现日、截止日、提醒。
/// 暂停、等待中、没有下一期时为 `None`。
pub(crate) fn occurrence_dates(
    conn: &Connection,
    rule_id: &str,
    key: Option<Day>,
) -> Result<Option<OccurrenceDates>, CoreError> {
    let row = load_rule(conn, rule_id)?;
    let key = match key {
        None if row.state == RepeatState::Active && row.mode == RepeatMode::Schedule => {
            next_unconsumed(conn, &row)?
        }
        key => key,
    };
    Ok(key.map(|k| OccurrenceDates {
        appear: row.appear(k),
        deadline: row.deadline(k),
        reminder_time: row.reminder_time.clone(),
    }))
}

/// RepeatPicker 的实时预览：固定日程是接下来最多 4 次（出现日与截止日）；
/// 完成后模式只有一次：假设今天完成，下一份出现在哪天。
pub(crate) fn preview(spec: &RepeatSpec, today: Day) -> Result<Vec<RepeatPreview>, CoreError> {
    let v = validate(spec)?;
    match v.mode {
        RepeatMode::AfterCompletion => {
            let next = v.rule.step_after(today);
            Ok(vec![RepeatPreview {
                occurrence_date: next.to_string(),
                appear: next.to_string(),
                deadline: None,
            }])
        }
        RepeatMode::Schedule => {
            let anchor = v.anchor.unwrap_or(today);
            Ok(v.rule
                .series(anchor)
                .filter(|d| *d >= today)
                .take(4)
                .map(|key| RepeatPreview {
                    occurrence_date: key.to_string(),
                    appear: key.add_days(-v.lead_days.unwrap_or(0)).to_string(),
                    deadline: v.lead_days.map(|_| key.to_string()),
                })
                .collect())
        }
    }
}

/// 交给 C4：出现日在 `[from, to]` 内、尚未落实的期次（已生成的副本是普通任务，按任务排提醒）。
pub(crate) fn occurrences(
    conn: &Connection,
    from: Day,
    to: Day,
) -> Result<Vec<Occurrence>, CoreError> {
    let mut titles: std::collections::HashMap<String, String> = Default::default();
    let mut out = Vec::new();
    for (row, key) in pending(conn, from, to)? {
        let title = match titles.get(&row.template_id) {
            Some(t) => t.clone(),
            None => {
                let t: String = conn.query_row(
                    "SELECT title FROM items WHERE id = ?1",
                    [&row.template_id],
                    |r| r.get(0),
                )?;
                titles.insert(row.template_id.clone(), t.clone());
                t
            }
        };
        out.push(Occurrence {
            rule_id: row.id.clone(),
            template_id: row.template_id.clone(),
            title,
            occurrence_date: key.to_string(),
            appear: row.appear(key).to_string(),
            deadline: row.deadline(key).map(|d| d.to_string()),
            reminder_time: row.reminder_time.clone(),
        });
    }
    out.sort_by(|a, b| {
        (&a.appear, &a.template_id, &a.occurrence_date).cmp(&(
            &b.appear,
            &b.template_id,
            &b.occurrence_date,
        ))
    });
    Ok(out)
}
