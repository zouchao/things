//! 简体中文：今天、明天、后天、今晚、某天、周三 / 下周三、3号、12月5日、4天后、2周后、
//! 20点、下午3点、上午9点半、8点15分。

use super::common::digits_at_any;
use super::{digit_end, digits_at, lit, DayRef, Hit, Lexicon, Matcher, Token};

pub(crate) static LEXICON: Lexicon = Lexicon {
    locale: "zh-Hans",
    matchers: &[
        words as Matcher,
        weekday,
        month_day,
        day_of_month,
        relative,
        time,
    ],
    anytime: &["随时"],
};

fn words(text: &str, pos: usize) -> Option<Hit> {
    const WORDS: &[(&str, DayRef)] = &[
        ("今天", DayRef::Offset(0)),
        ("明天", DayRef::Offset(1)),
        ("后天", DayRef::Offset(2)),
        ("大后天", DayRef::Offset(3)),
        ("今晚", DayRef::Evening),
        ("某天", DayRef::Someday),
    ];
    WORDS.iter().find_map(|(w, r)| {
        lit(text, pos, w).map(|len| Hit {
            len,
            token: Token::Day(copy(r)),
        })
    })
}

fn copy(r: &DayRef) -> DayRef {
    match *r {
        DayRef::Offset(n) => DayRef::Offset(n),
        DayRef::Evening => DayRef::Evening,
        _ => DayRef::Someday,
    }
}

/// 周三、星期三、礼拜天；前面可带「下」（下一个自然周）或「这 / 本」。
fn weekday(text: &str, pos: usize) -> Option<Hit> {
    let mut at = pos;
    let mut next_week = false;
    if let Some(n) = lit(text, at, "下") {
        at += n;
        next_week = true;
    } else if let Some(n) = lit(text, at, "这").or_else(|| lit(text, at, "本")) {
        at += n;
    }
    at += ["周", "星期", "礼拜"]
        .iter()
        .find_map(|p| lit(text, at, p))?;
    const DAYS: [(&str, i64); 8] = [
        ("一", 1),
        ("二", 2),
        ("三", 3),
        ("四", 4),
        ("五", 5),
        ("六", 6),
        ("日", 7),
        ("天", 7),
    ];
    let (len, weekday) = DAYS
        .iter()
        .find_map(|(c, d)| lit(text, at, c).map(|n| (n, *d)))?;
    Some(Hit {
        len: at + len - pos,
        token: Token::Day(DayRef::Weekday { weekday, next_week }),
    })
}

/// 12月5日、8月1号、12月5。
fn month_day(text: &str, pos: usize) -> Option<Hit> {
    let (m, n) = digits_at(text, pos)?;
    let mut at = pos + n;
    at += lit(text, at, "月")?;
    let (d, n) = digits_at_any(text, at)?;
    at += n;
    at += lit(text, at, "日")
        .or_else(|| lit(text, at, "号"))
        .unwrap_or(0);
    Some(Hit {
        len: at - pos,
        token: if n > 2 {
            Token::Invalid
        } else {
            Token::Day(DayRef::MonthDay(m, d))
        },
    })
}

/// 3号、20日（本月，已过则下个月）。
fn day_of_month(text: &str, pos: usize) -> Option<Hit> {
    let (d, n) = digits_at(text, pos)?;
    if n > 2 {
        return None;
    }
    let len = lit(text, pos + n, "号").or_else(|| lit(text, pos + n, "日"))?;
    Some(Hit {
        len: n + len,
        token: Token::Day(DayRef::DayOfMonth(d)),
    })
}

/// 4天后、2周后、3个星期后。
fn relative(text: &str, pos: usize) -> Option<Hit> {
    let (count, n) = digits_at(text, pos)?;
    let at = pos + n;
    let units: [(&str, i64); 5] = [
        ("天后", 1),
        ("周后", 7),
        ("个星期后", 7),
        ("个礼拜后", 7),
        ("星期后", 7),
    ];
    let (len, days) = units
        .iter()
        .find_map(|(u, d)| lit(text, at, u).map(|l| (l, *d)))?;
    Some(Hit {
        len: n + len,
        token: Token::Day(DayRef::Offset(count * days)),
    })
}

/// [上午|早上|中午|下午|晚上|凌晨] H点[半|M分]，或时段后接 H:MM。
fn time(text: &str, pos: usize) -> Option<Hit> {
    const PERIODS: [(&str, i64); 7] = [
        ("上午", 0),
        ("早上", 0),
        ("凌晨", 0),
        ("中午", 12),
        ("下午", 12),
        ("晚上", 12),
        ("傍晚", 12),
    ];
    let mut at = pos;
    let mut shift = None;
    if let Some((n, s)) = PERIODS
        .iter()
        .find_map(|(p, s)| lit(text, at, p).map(|n| (n, *s)))
    {
        at += n;
        shift = Some(s);
    }
    let (mut hour, n) = digits_at_any(text, at)?;
    if at == pos && digits_at(text, pos).is_none() {
        return None;
    }
    at += n;
    let mut minute = 0;
    if let Some(l) = lit(text, at, "点").or_else(|| lit(text, at, "时")) {
        at += l;
        if let Some(l) = lit(text, at, "半") {
            at += l;
            minute = 30;
        } else if let Some((m, l)) = digits_at_any(text, at) {
            if let Some(f) = lit(text, at + l, "分") {
                minute = m;
                at += l + f;
            }
        }
    } else if shift.is_some() {
        // 下午3:30
        at += lit(text, at, ":")?;
        let (m, l) = digits_at_any(text, at)?;
        if l != 2 || !digit_end(text, at + l) {
            return None;
        }
        minute = m;
        at += l;
    } else {
        return None;
    }
    if let Some(s) = shift {
        // 下午、晚上 1–11 点加 12；中午 12 点就是 12 点。
        if s == 12 && hour < 12 {
            hour += 12;
        }
    }
    Some(Hit {
        len: at - pos,
        token: Token::Time {
            hour,
            minute,
            bare: shift.is_none(),
        },
    })
}
