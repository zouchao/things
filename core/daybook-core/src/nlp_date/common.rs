//! 不分语言的写法：`2027-01-08` 和 24 小时制 `19:15`。

use super::{digit_end, digits_at, DayRef, Hit, Lexicon, Matcher, Token};

pub(crate) static LEXICON: Lexicon = Lexicon {
    locale: "common",
    matchers: &[iso_date as Matcher, clock_time],
    anytime: &[],
    tokens: &[candidate_tokens],
};

pub(crate) fn iso_date(text: &str, pos: usize) -> Option<Hit> {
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
pub(crate) fn clock_time(text: &str, pos: usize) -> Option<Hit> {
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

// ---- When / 截止日输入框的记号（I3，见 candidates.rs）----

use super::candidates::{time_tok, Tok};

/// 数字（`jul9` 里紧挨字母的也算）、`10-3` / `10/3/2028`、`2027-01-08`、`20:00`、`+`。
fn candidate_tokens(text: &str, pos: usize) -> Vec<(usize, Tok)> {
    let b = text.as_bytes();
    if b[pos] == b'+' {
        return vec![(1, Tok::Plus)];
    }
    if b[pos] == b',' {
        return vec![(1, Tok::Filler)];
    }
    if !b[pos].is_ascii_digit() || (pos > 0 && b[pos - 1].is_ascii_digit()) {
        return Vec::new();
    }
    let run = |at: usize| b[at..].iter().take_while(|c| c.is_ascii_digit()).count();
    let n = run(pos);
    let mut out = Vec::new();
    if n <= 4 {
        if let Ok(value) = text[pos..pos + n].parse() {
            out.push((n, Tok::Num { value, len: n }));
        }
    }
    if let Some(hit) = iso_date(text, pos) {
        if let Token::Day(DayRef::Ymd(y, m, d)) = hit.token {
            out.push((hit.len, Tok::Ymd(y, m, d)));
        }
    }
    out.extend(time_tok(clock_time(text, pos)));
    // 10-3、10/3、10-3-2028：前两个数是月和日（区域设置决定先后）。
    if n <= 2 {
        let sep = |at: usize| b.get(at).filter(|c| **c == b'-' || **c == b'/').is_some();
        let num = |at: usize, l: usize| text[at..at + l].parse::<i64>().ok();
        let mut at = pos + n;
        if sep(at) {
            let l = run(at + 1);
            if (1..=2).contains(&l) {
                let (a, c) = (num(pos, n), num(at + 1, l));
                at += 1 + l;
                let mut year = None;
                if sep(at) {
                    let l = run(at + 1);
                    if l == 2 || l == 4 {
                        year = num(at + 1, l);
                        at += 1 + l;
                    }
                }
                if let (Some(a), Some(c)) = (a, c) {
                    if digit_end(text, at) {
                        out.push((at - pos, Tok::NumDate(a, c, year)));
                    }
                }
            }
        }
    }
    out
}
