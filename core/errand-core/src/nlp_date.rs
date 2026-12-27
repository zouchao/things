//! 自然语言日期（T19、design.md §4.5、§4.7 最后一段）：快速添加、Jump Start、URL scheme、CLI
//! 四个入口共用这一个解析函数。纯函数，"今天"由调用方注入。
//!
//! 框架只负责扫描、取第一个日期和第一个时间、按今天换算、校验真实日历日与时刻；
//! 写法都在按 locale 注册的词典里（`zh`、`en`，另有不分语言的 `common`）。新增语言只加一个词典，
//! 不改这里。
//!
//! 返回日期值和原文里被识别的范围：界面据此高亮，用户撤回某一段时把它放进 `ignored` 重新解析，
//! 那段就按纯文本留在标题里。不存在的日期（2 月 30 日）和时刻（25 点）不进位、不吞原文，
//! 放进 `rejected` 供界面提示（UX10）。

mod candidates;
mod common;
mod en;
mod zh;

pub(crate) use candidates::typed_day;
pub use candidates::{
    candidates, candidates_at, CandidateLabel, CandidateMode, DateCandidate, OffsetUnit,
};

use crate::date::Day;
use crate::CoreError;

/// 识别出的 When。今天就是 `On(今天)`。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ParsedWhen {
    On(String),
    /// 今天的今晚组。
    Evening,
    Someday,
    /// 只在整段解析（`parse_when`）里出现：Jump Start 和外部入口的"随时"。
    Anytime,
}

/// 原文的字节范围 `[start, end)`。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct Span {
    pub start: usize,
    pub end: usize,
}

#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct DateParse {
    /// 去掉识别出的片段后的标题（合并多余空白）。
    pub title: String,
    pub when: Option<ParsedWhen>,
    /// `HH:MM`。带时间即设置提醒；只有时间时 When 为今天。
    pub reminder_time: Option<String>,
    /// 被识别的片段，按位置排序。
    pub spans: Vec<Span>,
    /// 写法像日期或时刻、但不存在的片段：留在标题里，界面提示。
    pub rejected: Vec<Span>,
}

/// 词典里的一次匹配。
pub(crate) struct Hit {
    pub(crate) len: usize,
    pub(crate) token: Token,
}

pub(crate) enum Token {
    Day(DayRef),
    /// `bare`：没有上下午标记的钟点（"8点"、"8:30"），在今晚里按晚上算。
    Time {
        hour: i64,
        minute: i64,
        bare: bool,
    },
    /// 写法完整但数值不可能（"13 月"、"13am"）。
    Invalid,
}

/// 相对今天的日期写法，由框架换算成日历日。
#[derive(Clone, Copy)]
pub(crate) enum DayRef {
    Offset(i64),
    /// 1 = 周一 … 7 = 周日。`next_week`：下一个自然周里的那一天；否则是今天之后最近的那一天。
    Weekday {
        weekday: i64,
        next_week: bool,
    },
    MonthDay(i64, i64),
    DayOfMonth(i64),
    Ymd(i64, i64, i64),
    Evening,
    Someday,
}

/// 词典的一条规则：在 `text`（已转 ASCII 小写）的 `pos` 处尝试匹配。
pub(crate) type Matcher = fn(&str, usize) -> Option<Hit>;

pub(crate) struct Lexicon {
    pub(crate) locale: &'static str,
    pub(crate) matchers: &'static [Matcher],
    /// 整段解析时表示"随时"的写法。
    pub(crate) anytime: &'static [&'static str],
    /// When / 截止日输入框的候选（I3）：在 `pos` 处切出的记号，可以有几种读法（前缀「t」）。
    pub(crate) tokens: &'static [candidates::Tokenizer],
}

/// 注册表：按顺序尝试，同一位置取最长的匹配。
static LEXICONS: &[&Lexicon] = &[&common::LEXICON, &zh::LEXICON, &en::LEXICON];

/// 已注册的语言（不含不分语言的数字日期与 24 小时制时刻）。
pub fn locales() -> Vec<&'static str> {
    LEXICONS
        .iter()
        .map(|l| l.locale)
        .filter(|l| *l != common::LEXICON.locale)
        .collect()
}

/// 解析一段输入（快速添加的标题）。`today` 为 `YYYY-MM-DD`。
pub fn parse(text: &str, today: &str) -> Result<DateParse, CoreError> {
    parse_ignoring(text, today, &[])
}

/// 同 `parse`，但 `ignored` 里的片段（用户撤回的识别，不分大小写、忽略首尾空白）按纯文本处理。
pub fn parse_ignoring(text: &str, today: &str, ignored: &[String]) -> Result<DateParse, CoreError> {
    let today = crate::views::parse_day(today)?;
    let lower = text.to_ascii_lowercase();
    let ignored: Vec<String> = ignored
        .iter()
        .map(|s| s.trim().to_ascii_lowercase())
        .collect();
    let mut date: Option<(Span, ParsedWhen)> = None;
    let mut time: Option<(Span, i64, i64, bool)> = None;
    let mut rejected = Vec::new();
    let mut pos = 0;
    while pos < lower.len() {
        let best = LEXICONS
            .iter()
            .flat_map(|l| l.matchers.iter())
            .filter_map(|m| m(&lower, pos))
            .filter(|h| h.len > 0)
            .fold(None::<Hit>, |best, h| match best {
                Some(b) if b.len >= h.len => Some(b),
                _ => Some(h),
            });
        let Some(hit) = best else {
            pos += lower[pos..].chars().next().map_or(1, char::len_utf8);
            continue;
        };
        let span = Span {
            start: pos,
            end: pos + hit.len,
        };
        pos = span.end;
        if ignored
            .iter()
            .any(|i| *i == lower[span.start..span.end].trim())
        {
            continue;
        }
        match hit.token {
            Token::Day(r) if date.is_none() => match resolve(&r, today) {
                Some(w) => date = Some((span, w)),
                None => rejected.push(span),
            },
            Token::Time { hour, minute, bare } if time.is_none() => {
                if (0..24).contains(&hour) && (0..60).contains(&minute) {
                    time = Some((span, hour, minute, bare));
                } else {
                    rejected.push(span);
                }
            }
            Token::Invalid => rejected.push(span),
            // 只取第一个日期、第一个时间；后面的留在标题里。
            _ => {}
        }
    }

    // 某天没有日期，时间留作标题。
    if matches!(date, Some((_, ParsedWhen::Someday))) {
        time = None;
    }
    let reminder_time = time.map(|(_, h, m, bare)| {
        let h = if bare && h < 12 && matches!(date, Some((_, ParsedWhen::Evening))) {
            h + 12
        } else {
            h
        };
        format!("{h:02}:{m:02}")
    });
    let mut spans: Vec<Span> = date.iter().map(|(s, _)| *s).collect();
    spans.extend(time.iter().map(|(s, ..)| *s));
    spans.sort_by_key(|s| s.start);
    let when = match date {
        Some((_, w)) => Some(w),
        None if reminder_time.is_some() => Some(ParsedWhen::On(today.to_string())),
        None => None,
    };
    Ok(DateParse {
        title: strip(text, &spans),
        when,
        reminder_time,
        spans,
        rejected,
    })
}

/// 整段都是日期（Jump Start 的输入框、URL 的 `when=`、CLI 的 `--when`）：有识别不了的部分、
/// 不存在的日期或者为空时返回 `invalid_argument`，不猜。
pub fn parse_when(text: &str, today: &str) -> Result<(ParsedWhen, Option<String>), CoreError> {
    let trimmed = text.trim();
    let lower = trimmed.to_ascii_lowercase();
    if LEXICONS.iter().any(|l| l.anytime.contains(&lower.as_str())) {
        return Ok((ParsedWhen::Anytime, None));
    }
    let p = parse(trimmed, today)?;
    match p.when {
        Some(when) if p.title.is_empty() && p.rejected.is_empty() => Ok((when, p.reminder_time)),
        _ => Err(CoreError::Invalid {
            reason: format!("`{trimmed}` is not a date"),
        }),
    }
}

fn strip(text: &str, spans: &[Span]) -> String {
    let mut out = String::with_capacity(text.len());
    let mut at = 0;
    for s in spans {
        out.push_str(&text[at..s.start]);
        out.push(' ');
        at = s.end;
    }
    out.push_str(&text[at..]);
    out.split_whitespace().collect::<Vec<_>>().join(" ")
}

fn resolve(r: &DayRef, today: Day) -> Option<ParsedWhen> {
    let (ty, tm, td) = ymd(today);
    let day = match *r {
        DayRef::Offset(n) => today.add_days(n),
        DayRef::Evening => return Some(ParsedWhen::Evening),
        DayRef::Someday => return Some(ParsedWhen::Someday),
        DayRef::Weekday { weekday, next_week } => {
            let now = weekday_of(ty, tm, td);
            if next_week {
                today.add_days(7 - now + weekday)
            } else {
                today.add_days((weekday - now - 1).rem_euclid(7) + 1)
            }
        }
        DayRef::MonthDay(m, d) => {
            let year = if (m, d) >= (tm, td) { ty } else { ty + 1 };
            from_ymd(year, m, d)?
        }
        DayRef::DayOfMonth(d) => {
            let (y, m) = match d >= td {
                true => (ty, tm),
                false if tm == 12 => (ty + 1, 1),
                false => (ty, tm + 1),
            };
            from_ymd(y, m, d)?
        }
        DayRef::Ymd(y, m, d) => from_ymd(y, m, d)?,
    };
    Some(ParsedWhen::On(day.to_string()))
}

fn from_ymd(y: i64, m: i64, d: i64) -> Option<Day> {
    if !(1..=9999).contains(&y) || !(1..=12).contains(&m) || !(1..=31).contains(&d) {
        return None;
    }
    Day::parse(&format!("{y:04}-{m:02}-{d:02}"))
}

fn ymd(day: Day) -> (i64, i64, i64) {
    let s = day.to_string();
    let n = |r: std::ops::Range<usize>| s[r].parse().unwrap_or(0);
    (n(0..4), n(5..7), n(8..10))
}

/// 1 = 周一 … 7 = 周日（Zeller 同余）。
fn weekday_of(y: i64, m: i64, d: i64) -> i64 {
    let (y, m) = if m < 3 { (y - 1, m + 12) } else { (y, m) };
    let h = (d + 13 * (m + 1) / 5 + y + y / 4 - y / 100 + y / 400).rem_euclid(7);
    // h: 0 = 周六，1 = 周日，2 = 周一 …
    (h + 5).rem_euclid(7) + 1
}

// ---- 词典共用的小工具 ----

/// `pos` 处的 ASCII 数字串（前面不能紧挨数字或字母），返回 (值, 字节数)。
pub(crate) fn digits_at(text: &str, pos: usize) -> Option<(i64, usize)> {
    let b = text.as_bytes();
    if pos > 0 && b[pos - 1].is_ascii_alphanumeric() {
        return None;
    }
    let n = b[pos..].iter().take_while(|c| c.is_ascii_digit()).count();
    if n == 0 || n > 4 {
        return None;
    }
    Some((text[pos..pos + n].parse().ok()?, n))
}

/// 数字串后面不能紧接数字或字母。
pub(crate) fn digit_end(text: &str, end: usize) -> bool {
    text.as_bytes()
        .get(end)
        .is_none_or(|c| !c.is_ascii_alphanumeric())
}

/// `pos` 处的英文单词（前后都不是 ASCII 字母或数字），返回单词本身。
pub(crate) fn word_at(text: &str, pos: usize) -> Option<&str> {
    let b = text.as_bytes();
    if pos > 0 && b[pos - 1].is_ascii_alphanumeric() {
        return None;
    }
    let n = b[pos..]
        .iter()
        .take_while(|c| c.is_ascii_alphabetic())
        .count();
    if n == 0 || b.get(pos + n).is_some_and(|c| c.is_ascii_digit()) {
        return None;
    }
    Some(&text[pos..pos + n])
}

/// `pos` 起的空格数（至少 `min` 个才算）。
pub(crate) fn spaces(text: &str, pos: usize) -> usize {
    text.as_bytes()[pos..]
        .iter()
        .take_while(|c| **c == b' ' || **c == b'\t')
        .count()
}

/// `text[pos..]` 以 `prefix` 开头时返回它的长度。
pub(crate) fn lit(text: &str, pos: usize, prefix: &str) -> Option<usize> {
    text[pos..].starts_with(prefix).then_some(prefix.len())
}

#[cfg(test)]
mod tests {
    use super::weekday_of;

    #[test]
    fn weekdays() {
        assert_eq!(weekday_of(2026, 12, 18), 5);
        assert_eq!(weekday_of(2026, 12, 14), 1);
        assert_eq!(weekday_of(2026, 12, 20), 7);
        assert_eq!(weekday_of(2028, 2, 29), 2);
        assert_eq!(weekday_of(2027, 1, 1), 5);
    }
}
