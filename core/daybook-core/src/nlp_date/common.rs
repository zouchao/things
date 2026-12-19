//! 不分语言的写法：`2027-01-08` 和 24 小时制 `19:15`。

use super::{digit_end, digits_at, DayRef, Hit, Lexicon, Matcher, Token};

pub(crate) static LEXICON: Lexicon = Lexicon {
    locale: "common",
    matchers: &[iso_date as Matcher, clock_time],
    anytime: &[],
};

fn iso_date(text: &str, pos: usize) -> Option<Hit> {
    let (y, n) = digits_at(text, pos)?;
    if n != 4 {
        return None;
    }
    let mut at = pos + n;
    let mut part = || {
        at += super::lit(text, at, "-")?;
        let (v, n) = digits_at_any(text, at)?;
        at += n;
        Some(v)
    };
    let (m, d) = (part()?, part()?);
    digit_end(text, at).then_some(Hit {
        len: at - pos,
        token: Token::Day(DayRef::Ymd(y, m, d)),
    })
}

/// `H:MM` / `HH:MM`。
fn clock_time(text: &str, pos: usize) -> Option<Hit> {
    let (hour, n) = digits_at(text, pos)?;
    if n > 2 {
        return None;
    }
    let mut at = pos + n;
    at += super::lit(text, at, ":")?;
    let (minute, m) = digits_at_any(text, at)?;
    if m != 2 {
        return None;
    }
    at += m;
    digit_end(text, at).then_some(Hit {
        len: at - pos,
        token: Token::Time {
            hour,
            minute,
            bare: true,
        },
    })
}

/// 紧跟在分隔符后面的数字（不检查前一个字符）。
pub(crate) fn digits_at_any(text: &str, pos: usize) -> Option<(i64, usize)> {
    let n = text.as_bytes()[pos..]
        .iter()
        .take_while(|c| c.is_ascii_digit())
        .count();
    if n == 0 || n > 2 {
        return None;
    }
    Some((text[pos..pos + n].parse().ok()?, n))
}
