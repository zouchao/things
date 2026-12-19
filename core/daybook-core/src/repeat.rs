//! 重复任务和项目（requirements.md §2.4、design.md §4.3、§4.8）。
//!
//! - 规则计算是纯函数：`Rule::parse` + `Rule::series`。预览（RepeatPicker）、计划视图的预测行、
//!   DayClock 的补生成和提醒排期（C4）都从同一个 `series` 取日期，不各算各的。
//! - 期次键是 `(repeat_rule_id, occurrence_date)`：名义重复日 R，不随副本改期而变。
//!   副本一旦落实（生成、提前完成）或被跳过，这个键就被「消费」，以后任何路径都不会再生成它。

use crate::date::{days_in_month, Day};
use crate::CoreError;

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

/// 解析后的规则（RFC 5545 子集）。`UNTIL` 含当日；`UNTIL` 与 `COUNT` 互斥。
#[derive(Debug, Clone, PartialEq, Eq)]
pub(crate) struct Rule {
    pub(crate) freq: Freq,
    pub(crate) interval: i64,
    /// `(序号, 星期几)`：序号 0 表示每周的这一天（只用于 WEEKLY），±1…±5 表示每月第 N 个（MONTHLY）。
    byday: Vec<(i64, i64)>,
    bymonthday: Vec<i64>,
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

impl Rule {
    pub(crate) fn parse(text: &str) -> Result<Rule, CoreError> {
        let mut freq = None;
        let mut interval = None;
        let mut byday = None;
        let mut bymonthday = None;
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
                    let mut days = Vec::new();
                    for item in value.split(',') {
                        let d = item
                            .parse::<i64>()
                            .ok()
                            .filter(|d| *d != 0 && d.abs() <= 31)
                            .ok_or_else(|| invalid(format!("BYMONTHDAY `{item}`")))?;
                        if !days.contains(&d) {
                            days.push(d);
                        }
                    }
                    if bymonthday.replace(days).is_some() {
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
        match freq {
            Freq::Daily | Freq::Yearly if !byday.is_empty() || !bymonthday.is_empty() => {
                return Err(invalid(format!(
                    "FREQ={} takes no BYDAY or BYMONTHDAY",
                    freq.as_str()
                )))
            }
            Freq::Weekly if !bymonthday.is_empty() || byday.iter().any(|(o, _)| *o != 0) => {
                return Err(invalid("weekly BYDAY takes plain weekdays only"))
            }
            Freq::Monthly if !byday.is_empty() && !bymonthday.is_empty() => {
                return Err(invalid("BYDAY and BYMONTHDAY cannot be combined"))
            }
            Freq::Monthly if byday.iter().any(|(o, _)| *o == 0) => {
                return Err(invalid(
                    "monthly BYDAY needs an ordinal such as 2TU or -1FR",
                ))
            }
            _ => {}
        }
        Ok(Rule {
            freq,
            interval: interval.unwrap_or(1),
            byday,
            bymonthday,
            until,
            count,
        })
    }

    /// 规则本身（不含 `UNTIL` / `COUNT`，它们存在单独的列里，design.md §4.8）。
    pub(crate) fn canonical(&self) -> String {
        let mut s = format!("FREQ={}", self.freq.as_str());
        if self.interval != 1 {
            s.push_str(&format!(";INTERVAL={}", self.interval));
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
        s
    }

    /// 一个周期里的名义日期，升序；`k` 是第几个周期（0 = 锚点所在周期）。
    fn period(&self, anchor: Day, k: i64) -> Vec<Day> {
        let step = k * self.interval;
        let (ay, am, ad) = anchor.ymd();
        match self.freq {
            Freq::Daily => vec![anchor.add_days(step)],
            Freq::Weekly => {
                // 以锚点所在周（周一开始）为第 0 周，只在周序号 % INTERVAL == 0 的周取 BYDAY。
                let week0 = anchor.add_days(-anchor.weekday());
                let mut days: Vec<i64> = if self.byday.is_empty() {
                    vec![anchor.weekday()]
                } else {
                    self.byday.iter().map(|(_, w)| *w).collect()
                };
                days.sort();
                days.into_iter()
                    .map(|w| week0.add_days(7 * step + w))
                    .collect()
            }
            Freq::Monthly => {
                let months = am - 1 + step;
                let (y, m) = (ay + months.div_euclid(12), months.rem_euclid(12) + 1);
                let dim = days_in_month(y, m);
                let mut out: Vec<Day> = if !self.byday.is_empty() {
                    // 第 N 个星期几不存在时跳过该月（§4.8），不回落。
                    self.byday
                        .iter()
                        .filter_map(|&(ord, wd)| {
                            let day = if ord > 0 {
                                let first = Day::from_ymd(y, m, 1)?;
                                1 + (wd - first.weekday()).rem_euclid(7) + 7 * (ord - 1)
                            } else {
                                let last = Day::from_ymd(y, m, dim)?;
                                dim - (last.weekday() - wd).rem_euclid(7) - 7 * (-ord - 1)
                            };
                            Day::from_ymd(y, m, day)
                        })
                        .collect()
                } else {
                    let days = if self.bymonthday.is_empty() {
                        vec![ad]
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
                };
                out.sort();
                out.dedup();
                out
            }
            Freq::Yearly => {
                // 2 月 29 日在非闰年落到 2 月 28 日。
                let y = ay + step;
                Day::from_ymd(y, am, ad.min(days_in_month(y, am)))
                    .into_iter()
                    .collect()
            }
        }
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
