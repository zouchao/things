//! When / 截止日输入框的候选（I3，照 Things 的自然语言表：articles 9780167、2803579）。
//!
//! 和 `parse` 不同，这里整段都是日期，而且边输入边给：最后一个词可以只是前缀（「t」→ 今天、明天、今晚、
//! 星期二、星期四），一段话可以有几种读法（「wed jul」→ 七月的每个星期三）。
//!
//! 词典（`common`、`en`、`zh`）把输入切成记号，一个位置可以有几种切法；框架把整段切完的每一种切法
//! 按下面的语法换算成日子，去重，按切法的先后排好。每个候选带一段规范文字，交给 `parse_when`
//! （Jump Start 命令）得到同一个日期和提醒：界面回车时仍是一条命令、一次撤销。
//!
//! 语法（`[]` 可省）：
//! - 词：今天、明天、今晚、某天、随时、后天；星期 → 下一个（单独一个、只有这一种读法时给接下来的 4 个）
//! - 下 + 星期 / 下 + 周（下周一）；数字 → 这个月的那一天（已过则下个月）和 N 天后
//! - 月日：jul 9、jul9、7月9日、10-3（区域的日月顺序）、10-3-2028、2027-01-08，可带年
//! - 偏移：[in] N 单位 [后]（17d、3w、2mo、1y、in 10 weeks、17天后）；偏移 from 日期、日期 + 偏移
//! - 某月的星期：wed jul、7月周三（这个月的每一个）；3rd wed jul [2026]、[2026年]7月第三个周三；
//!   last fri jul、7月最后一个周五
//! - 时间：放在最前或最后（2p、8am、20:00、下午2点、9点）；日期后面的单独数字是钟点，1–11 点给上午、下午两个。
//!   只有时间时给三天（K2）：今天（那个时刻还没过）、明天、后天；没说上下午的 1–11 点今天上午已过时给今天晚上的那个点。
//!   单独一个数字先是日子，后面也给这三天的钟点（When 模式）。截止日模式丢掉时间，在候选上标明（`time_ignored`）。
//! - 「15pm」：13–23 点后面的 pm 不改意思，就是 15 点（Things 也接受）；「15am」不是时间。

use super::{common, en, zh, ParsedWhen, Token};
use crate::date::Day;
use crate::CoreError;

/// 输入框是 When（带提醒）还是截止日（只有日子）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CandidateMode {
    When,
    Deadline,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum OffsetUnit {
    Day,
    Week,
    Month,
    Year,
}

/// 建议行左边怎么写：词（今天、明天、今晚、某天、随时）、「10 周后」，或者日期本身。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CandidateLabel {
    Today,
    Tomorrow,
    Evening,
    Someday,
    Anytime,
    Date,
    Offset { count: i64, unit: OffsetUnit },
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct DateCandidate {
    pub when: ParsedWhen,
    /// `HH:MM`：When 模式下的提醒。
    pub time: Option<String>,
    pub label: CandidateLabel,
    /// 交给 Jump Start（`parse_when`）的规范写法。
    pub text: String,
    /// 截止日模式里输入带了时间、被丢掉了（截止日没有提醒）。
    pub time_ignored: bool,
}

/// 最多给这么多条。
const LIMIT: usize = 8;
/// 一段输入最多试这么多种切法。
const MAX_PARSES: usize = 64;

/// 只有时间时给几天：今天（还来得及时）、明天、后天。
const TIME_DAYS: i64 = 3;

/// 整段输入的候选，按建议的先后。`today` 为 `YYYY-MM-DD`；`day_first`：区域设置里日在月前（「10-3」是 3 月 10 日）。
/// 不知道现在几点：只有时间的输入总给今天（见 `candidates_at`）。
pub fn candidates(
    text: &str,
    today: &str,
    mode: CandidateMode,
    day_first: bool,
) -> Result<Vec<DateCandidate>, CoreError> {
    run(text, today, None, mode, day_first)
}

/// 同 `candidates`，`now` 是现在的本地时刻 `HH:MM`：只有时间的输入（「3pm」）那个时刻今天已过（或正是现在）就不给今天（K2）。
pub fn candidates_at(
    text: &str,
    today: &str,
    now: &str,
    mode: CandidateMode,
    day_first: bool,
) -> Result<Vec<DateCandidate>, CoreError> {
    let now = crate::reminder::clock_minutes(now).ok_or_else(|| CoreError::Invalid {
        reason: format!("`{now}` is not HH:MM"),
    })?;
    run(text, today, Some(now), mode, day_first)
}

/// 快速查找里输入的日期（N34）：整段是一个日子（没有时间）时给第一种读法。搜索框里输入的多半是标题，
/// 所以比输入框严：最后一个词要写完（或至少三个字母的缩写，「fri」），单独一个数字不算。
pub(crate) fn typed_day(
    text: &str,
    today: &str,
    day_first: bool,
) -> Result<Option<Day>, CoreError> {
    let text = text.trim();
    if text.bytes().all(|c| c.is_ascii_digit()) {
        return Ok(None);
    }
    // 后面跟着逗号（不影响意思），词典就不再把最后一个词当成没输完的前缀。
    let found = candidates(&format!("{text},"), today, CandidateMode::When, day_first)?;
    Ok(found.into_iter().find_map(|c| match (c.when, c.time) {
        (ParsedWhen::On(day), None) => Day::parse(&day),
        _ => None,
    }))
}

fn run(
    text: &str,
    today: &str,
    now: Option<i64>,
    mode: CandidateMode,
    day_first: bool,
) -> Result<Vec<DateCandidate>, CoreError> {
    let today = crate::views::parse_day(today)?;
    let lower = text.trim().to_lowercase();
    let mut parses = Vec::new();
    split(&lower, 0, &mut Vec::new(), &mut parses);
    let ctx = Ctx {
        today,
        now,
        when_mode: mode == CandidateMode::When,
        day_first,
        alone: parses.len() == 1,
    };
    let mut out: Vec<DateCandidate> = Vec::new();
    for toks in &parses {
        for c in interpret(toks, &ctx) {
            let c = match mode {
                CandidateMode::When => c,
                CandidateMode::Deadline => match for_deadline(c, today) {
                    Some(c) => c,
                    None => continue,
                },
            };
            if !out.iter().any(|o| o.when == c.when && o.time == c.time) {
                out.push(c);
            }
        }
    }
    out.truncate(LIMIT);
    Ok(out)
}

fn for_deadline(mut c: DateCandidate, today: Day) -> Option<DateCandidate> {
    match c.when {
        ParsedWhen::Someday | ParsedWhen::Anytime => return None,
        ParsedWhen::Evening => {
            c.when = ParsedWhen::On(today.to_string());
            c.label = CandidateLabel::Today;
        }
        ParsedWhen::On(_) => {}
    }
    if c.time.take().is_some() {
        c.time_ignored = true;
    }
    if let ParsedWhen::On(d) = &c.when {
        c.text = d.clone();
    }
    Some(c)
}

// ---- 记号 ----

/// 词典切出的一个记号。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Tok {
    Word(WordKind),
    /// 1 = 周一 … 7 = 周日；`next`：下一个自然周（「下周三」）。
    Weekday {
        weekday: i64,
        next: bool,
    },
    Month(i64),
    /// 数字，`len` 是位数（4 位的可以是年）。
    Num {
        value: i64,
        len: usize,
    },
    /// 「9日」「9号」。
    DayNum(i64),
    /// 「2026年」。
    Year(i64),
    /// `10-3`、`10/3/2028`：前两个数的意思由区域设置决定。
    NumDate(i64, i64, Option<i64>),
    Ymd(i64, i64, i64),
    Ordinal(i64),
    Last,
    Unit(OffsetUnit),
    /// 「周」「week」本身（下周、next week）。
    WeekWord,
    Next,
    In,
    /// 「后」（17天后）。
    After,
    /// from / after（17d from jul9）。
    From,
    Plus,
    Time {
        hour: i64,
        minute: i64,
        bare: bool,
    },
    /// on / at：不影响意思。
    Filler,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum WordKind {
    Today,
    Tomorrow,
    Evening,
    Someday,
    Anytime,
    /// 后天、大后天。
    DaysAhead(i64),
}

/// 词典的切法：在 `text`（已转小写、去掉首尾空白）的 `pos` 处能切出的记号和长度（字节）。
pub(crate) type Tokenizer = fn(&str, usize) -> Vec<(usize, Tok)>;

/// `pos` 起到末尾是不是只剩空白：最后一个词可以只是前缀（边输入边给）。
pub(crate) fn ends_at(text: &str, end: usize) -> bool {
    text[end..].trim().is_empty()
}

/// 词典里的匹配（`Token::Time`）转成记号。
pub(crate) fn time_tok(hit: Option<super::Hit>) -> Vec<(usize, Tok)> {
    match hit {
        Some(super::Hit {
            len,
            token: Token::Time { hour, minute, bare },
        }) if (0..24).contains(&hour) && (0..60).contains(&minute) => {
            vec![(len, Tok::Time { hour, minute, bare })]
        }
        _ => Vec::new(),
    }
}

fn split(text: &str, pos: usize, acc: &mut Vec<Tok>, out: &mut Vec<Vec<Tok>>) {
    if out.len() >= MAX_PARSES {
        return;
    }
    let pos = pos + text[pos..].len() - text[pos..].trim_start().len();
    if pos >= text.len() {
        if !acc.is_empty() {
            out.push(acc.clone());
        }
        return;
    }
    let mut seen: Vec<(usize, Tok)> = Vec::new();
    let tokenizers = [
        common::LEXICON.tokens,
        en::LEXICON.tokens,
        zh::LEXICON.tokens,
    ];
    for t in tokenizers.iter().flat_map(|l| l.iter()) {
        for (len, tok) in t(text, pos) {
            if len == 0 || seen.contains(&(len, tok)) {
                continue;
            }
            seen.push((len, tok));
            if tok != Tok::Filler {
                acc.push(tok);
            }
            split(text, pos + len, acc, out);
            if tok != Tok::Filler {
                acc.pop();
            }
        }
    }
}

// ---- 语法 ----

struct Ctx {
    today: Day,
    /// 现在的本地时刻（一天里的分钟）；不知道时为 None。
    now: Option<i64>,
    /// When 输入框（单独的数字也读成钟点）；截止日没有提醒，不读。
    when_mode: bool,
    day_first: bool,
    /// 整段只有一种读法（单独的「周三」给接下来的几个）。
    alone: bool,
}

#[derive(Clone, Copy, PartialEq, Eq)]
enum W {
    Day(Day),
    Evening,
    Someday,
    Anytime,
}

#[derive(Clone, Copy)]
struct Dated {
    when: W,
    label: CandidateLabel,
}

fn dated(day: Day) -> Dated {
    Dated {
        when: W::Day(day),
        label: CandidateLabel::Date,
    }
}

fn interpret(toks: &[Tok], ctx: &Ctx) -> Vec<DateCandidate> {
    // 时间在最前或最后。
    let (time, rest): (Option<(i64, i64, bool)>, &[Tok]) = match toks {
        [Tok::Time { hour, minute, bare }, rest @ ..] => (Some((*hour, *minute, *bare)), rest),
        [rest @ .., Tok::Time { hour, minute, bare }] => (Some((*hour, *minute, *bare)), rest),
        _ => (None, toks),
    };
    let mut out = Vec::new();
    if let Some((h, m, bare)) = time {
        if rest.iter().any(|t| matches!(t, Tok::Time { .. })) {
            return out;
        }
        if rest.is_empty() {
            return time_alone(h, m, bare, ctx);
        }
        for d in date_alts(rest, ctx) {
            let h = if bare && h < 12 && d.when == W::Evening {
                h + 12
            } else {
                h
            };
            out.extend(finish(d, Some((h, m)), ctx));
        }
        return out;
    }
    out.extend(
        date_alts(toks, ctx)
            .into_iter()
            .flat_map(|d| finish(d, None, ctx)),
    );
    // 单独一个数字也是钟点（「9」：今天还来得及的 9 点、明天、后天）。
    if let [Tok::Num { value: h, len }] = toks {
        if ctx.when_mode && *len <= 2 && (0..24).contains(h) {
            out.extend(time_alone(*h, 0, true, ctx));
        }
    }
    // 日期后面的单独数字是钟点：1–11 点上午、下午都给（今晚只给晚上）。
    if let [rest @ .., Tok::Num { value: h, len }] = toks {
        if !rest.is_empty() && *len <= 2 && (0..24).contains(h) {
            for d in date_alts(rest, ctx) {
                let hours = match (*h, d.when) {
                    (1..=11, W::Evening) => vec![h + 12],
                    (1..=11, _) => vec![*h, h + 12],
                    _ => vec![*h],
                };
                for hour in hours {
                    out.extend(finish(d, Some((hour, 0)), ctx));
                }
            }
        }
    }
    out
}

/// 只有时间：今天（那个时刻还没过）、明天、后天（K2）。没说上下午的 1–11 点（`bare`），今天上午的已过时给今天晚上的那个点；
/// 明天、后天按写的点。
fn time_alone(h: i64, m: i64, bare: bool, ctx: &Ctx) -> Vec<DateCandidate> {
    let ahead = |h: i64| ctx.now.is_none_or(|now| h * 60 + m > now);
    let today_hour = if ahead(h) {
        Some(h)
    } else if bare && (1..12).contains(&h) && ahead(h + 12) {
        Some(h + 12)
    } else {
        None
    };
    (0..TIME_DAYS)
        .filter_map(|k| {
            let hour = if k == 0 { today_hour? } else { h };
            let label = match k {
                0 => CandidateLabel::Today,
                1 => CandidateLabel::Tomorrow,
                _ => CandidateLabel::Date,
            };
            let d = Dated {
                when: W::Day(ctx.today.add_days(k)),
                label,
            };
            finish(d, Some((hour, m)), ctx)
        })
        .collect()
}

fn finish(d: Dated, time: Option<(i64, i64)>, ctx: &Ctx) -> Option<DateCandidate> {
    let time = match d.when {
        // 某天、随时没有提醒。
        W::Someday | W::Anytime if time.is_some() => return None,
        _ => time,
    };
    let hhmm = time.map(|(h, m)| format!("{h:02}:{m:02}"));
    let (when, text) = match d.when {
        W::Day(day) => (
            ParsedWhen::On(day.to_string()),
            match &hhmm {
                Some(t) => format!("{day} {t}"),
                None => day.to_string(),
            },
        ),
        W::Evening => (
            ParsedWhen::Evening,
            match time {
                // 今晚里不带上下午的钟点按晚上算：上午的时间写成 am。
                Some((h, m)) if h < 12 => {
                    format!("tonight {}:{m:02}am", if h == 0 { 12 } else { h })
                }
                Some(_) => format!("tonight {}", hhmm.clone().unwrap_or_default()),
                None => "tonight".into(),
            },
        ),
        W::Someday => (ParsedWhen::Someday, "someday".into()),
        W::Anytime => (ParsedWhen::Anytime, "anytime".into()),
    };
    if let ParsedWhen::On(day) = &when {
        if Day::parse(day).is_none_or(|d| d < ctx.today) {
            return None;
        }
    }
    Some(DateCandidate {
        when,
        time: hhmm,
        label: d.label,
        text,
        time_ignored: false,
    })
}

/// 一段（不含时间的）记号能读成哪些日子。
fn date_alts(toks: &[Tok], ctx: &Ctx) -> Vec<Dated> {
    let today = ctx.today;
    let (ty, tm, _) = today.ymd();
    // 年份可以在最后（3rd wed jul 2026）或最前（2026年7月第三个周三）。
    let (year, toks) = match toks {
        [rest @ .., Tok::Num { value, len: 4 }] if rest.len() > 1 => (Some(*value), rest),
        [rest @ .., Tok::Year(y)] if !rest.is_empty() => (Some(*y), rest),
        [Tok::Year(y), rest @ ..] if !rest.is_empty() => (Some(*y), rest),
        _ => (None, toks),
    };
    let one = |d: Option<Day>| d.map(dated).into_iter().collect::<Vec<_>>();
    if let Some(y) = year {
        // 带年份的只认月日和某月的星期。
        return match month_expr(toks) {
            Some(MonthExpr::Day(m, d)) => one(Day::from_ymd(y, m, d)),
            Some(MonthExpr::Nth(m, wd, n)) => one(nth_weekday(y, m, wd, n)),
            Some(MonthExpr::All(m, wd)) => weekdays_in(y, m, wd).into_iter().map(dated).collect(),
            None => Vec::new(),
        };
    }
    if let Some(e) = month_expr(toks) {
        // 没写年份：今天以后最近的那一个。
        let pick =
            |f: &dyn Fn(i64) -> Option<Day>| f(ty).filter(|d| *d >= today).or_else(|| f(ty + 1));
        return match e {
            MonthExpr::Day(m, d) => one(pick(&|y| Day::from_ymd(y, m, d))),
            MonthExpr::Nth(m, wd, n) => one(pick(&|y| nth_weekday(y, m, wd, n))),
            MonthExpr::All(m, wd) => {
                let y = if m < tm { ty + 1 } else { ty };
                let mut days: Vec<Day> = weekdays_in(y, m, wd)
                    .into_iter()
                    .filter(|d| *d >= today)
                    .collect();
                if days.is_empty() {
                    days = weekdays_in(y + 1, m, wd);
                }
                days.into_iter().map(dated).collect()
            }
        };
    }
    match toks {
        [Tok::Word(w)] => vec![word(*w, today)],
        [Tok::Weekday {
            weekday,
            next: false,
        }] => {
            let first = next_weekday(today, *weekday);
            let n = if ctx.alone { 4 } else { 1 };
            (0..n).map(|k| dated(first.add_days(7 * k))).collect()
        }
        [Tok::Weekday {
            weekday,
            next: true,
        }]
        | [Tok::Next, Tok::Weekday { weekday, .. }] => one(Some(next_week(today, *weekday))),
        [Tok::Next, Tok::WeekWord] => one(Some(next_week(today, 1))),
        [Tok::Num { value, len }] if *len <= 2 => {
            let mut v = one(day_of_month(today, *value));
            v.extend(one(Some(today.add_days(*value))));
            v
        }
        [Tok::NumDate(a, b, y)] => {
            let (m, d) = if ctx.day_first { (*b, *a) } else { (*a, *b) };
            match y {
                Some(y) => one(Day::from_ymd(if *y < 100 { 2000 + y } else { *y }, m, d)),
                None => one(Day::from_ymd(ty, m, d)
                    .filter(|x| *x >= today)
                    .or_else(|| Day::from_ymd(ty + 1, m, d))),
            }
        }
        [Tok::Ymd(y, m, d)] => one(Day::from_ymd(*y, *m, *d)),
        _ => {
            if let Some((count, unit)) = offset(toks) {
                return one(add(today, count, unit))
                    .into_iter()
                    .map(|d| Dated {
                        label: CandidateLabel::Offset { count, unit },
                        ..d
                    })
                    .collect();
            }
            // 偏移 from 日期；日期 + 偏移。
            for (i, t) in toks.iter().enumerate() {
                let (off, base) = match t {
                    Tok::From => (&toks[..i], &toks[i + 1..]),
                    Tok::Plus => (&toks[i + 1..], &toks[..i]),
                    _ => continue,
                };
                let Some((count, unit)) = offset(off) else {
                    continue;
                };
                return date_alts(base, ctx)
                    .into_iter()
                    .filter_map(|b| match b.when {
                        W::Day(d) => add(d, count, unit).map(dated),
                        _ => None,
                    })
                    .collect();
            }
            Vec::new()
        }
    }
}

enum MonthExpr {
    Day(i64, i64),
    /// 第 n 个星期几；n = -1 是最后一个。
    Nth(i64, i64, i64),
    All(i64, i64),
}

fn month_expr(toks: &[Tok]) -> Option<MonthExpr> {
    use Tok::{DayNum, Last, Month, Num, Ordinal, Weekday};
    Some(match toks {
        [Month(m), Num { value, len }] | [Num { value, len }, Month(m)] if *len <= 2 => {
            MonthExpr::Day(*m, *value)
        }
        [Month(m), Ordinal(d)] | [Month(m), DayNum(d)] => MonthExpr::Day(*m, *d),
        [Weekday {
            weekday,
            next: false,
        }, Month(m)]
        | [Month(m), Weekday {
            weekday,
            next: false,
        }] => MonthExpr::All(*m, *weekday),
        [Ordinal(n), Weekday {
            weekday,
            next: false,
        }, Month(m)]
        | [Month(m), Ordinal(n), Weekday {
            weekday,
            next: false,
        }] => MonthExpr::Nth(*m, *weekday, *n),
        [Last, Weekday {
            weekday,
            next: false,
        }, Month(m)]
        | [Month(m), Last, Weekday {
            weekday,
            next: false,
        }] => MonthExpr::Nth(*m, *weekday, -1),
        _ => return None,
    })
}

/// `[in] N 单位 [后]`。
fn offset(toks: &[Tok]) -> Option<(i64, OffsetUnit)> {
    let toks = match toks {
        [Tok::In, rest @ ..] => rest,
        _ => toks,
    };
    let toks = match toks {
        [rest @ .., Tok::After] => rest,
        _ => toks,
    };
    match toks {
        [Tok::Num { value, len }, Tok::Unit(u)] if *len <= 3 => Some((*value, *u)),
        [Tok::Num { value, len }, Tok::WeekWord] if *len <= 3 => Some((*value, OffsetUnit::Week)),
        _ => None,
    }
}

fn word(w: WordKind, today: Day) -> Dated {
    let (when, label) = match w {
        WordKind::Today => (W::Day(today), CandidateLabel::Today),
        WordKind::Tomorrow => (W::Day(today.add_days(1)), CandidateLabel::Tomorrow),
        WordKind::Evening => (W::Evening, CandidateLabel::Evening),
        WordKind::Someday => (W::Someday, CandidateLabel::Someday),
        WordKind::Anytime => (W::Anytime, CandidateLabel::Anytime),
        WordKind::DaysAhead(n) => (W::Day(today.add_days(n)), CandidateLabel::Date),
    };
    Dated { when, label }
}

/// 1 = 周一 … 7 = 周日。
fn weekday_of(d: Day) -> i64 {
    d.weekday() + 1
}

/// 今天之后最近的那一天（今天不算）。
fn next_weekday(today: Day, wd: i64) -> Day {
    today.add_days((wd - weekday_of(today) - 1).rem_euclid(7) + 1)
}

/// 下一个自然周里的那一天。
fn next_week(today: Day, wd: i64) -> Day {
    today.add_days(7 - weekday_of(today) + wd)
}

/// 这个月的那一天，已过（或不存在）就是下个月的。
fn day_of_month(today: Day, d: i64) -> Option<Day> {
    let (y, m, td) = today.ymd();
    let this = (d >= td).then(|| Day::from_ymd(y, m, d)).flatten();
    this.or_else(|| {
        let (y, m) = if m == 12 { (y + 1, 1) } else { (y, m + 1) };
        Day::from_ymd(y, m, d)
    })
}

fn weekdays_in(y: i64, m: i64, wd: i64) -> Vec<Day> {
    let Some(first) = Day::from_ymd(y, m, 1) else {
        return Vec::new();
    };
    let start = first.add_days((wd - weekday_of(first)).rem_euclid(7));
    (0..5)
        .map(|k| start.add_days(7 * k))
        .filter(|d| d.ymd().1 == m)
        .collect()
}

fn nth_weekday(y: i64, m: i64, wd: i64, n: i64) -> Option<Day> {
    let all = weekdays_in(y, m, wd);
    match n {
        -1 => all.last().copied(),
        n if n >= 1 => all.get(n as usize - 1).copied(),
        _ => None,
    }
}

fn add(day: Day, count: i64, unit: OffsetUnit) -> Option<Day> {
    if !(0..=10_000).contains(&count) {
        return None;
    }
    let months = match unit {
        OffsetUnit::Day => return Some(day.add_days(count)),
        OffsetUnit::Week => return Some(day.add_days(count * 7)),
        OffsetUnit::Month => count,
        OffsetUnit::Year => count * 12,
    };
    let (y, m, d) = day.ymd();
    let total = y * 12 + (m - 1) + months;
    let (y, m) = (total.div_euclid(12), total.rem_euclid(12) + 1);
    Day::from_ymd(y, m, d.min(crate::date::days_in_month(y, m)))
}
