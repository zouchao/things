//! English: today, tomorrow, tonight, someday, mon / next fri, dec 5, in 4 days, 8pm, at 8:30am.
//! Day and month names also match by prefix (three letters or more): `tom`, `sat`, `thurs`.

use super::common::digits_at_any;
use super::{digit_end, digits_at, spaces, word_at, DayRef, Hit, Lexicon, Matcher, Token};

pub(crate) static LEXICON: Lexicon = Lexicon {
    locale: "en",
    matchers: &[day_word as Matcher, month_day, relative, time],
    anytime: &["anytime"],
    tokens: &[candidate_tokens],
};

const WORDS: [(&str, DayRef); 4] = [
    ("today", DayRef::Offset(0)),
    ("tomorrow", DayRef::Offset(1)),
    ("tonight", DayRef::Evening),
    ("someday", DayRef::Someday),
];

const WEEKDAYS: [&str; 7] = [
    "monday",
    "tuesday",
    "wednesday",
    "thursday",
    "friday",
    "saturday",
    "sunday",
];

const MONTHS: [&str; 12] = [
    "january",
    "february",
    "march",
    "april",
    "may",
    "june",
    "july",
    "august",
    "september",
    "october",
    "november",
    "december",
];

/// 本身是常用词的前缀，不当日期（"buy some milk"）。
const NOT_PREFIXES: [&str; 1] = ["some"];

/// 完整的词或至少三个字母的前缀。
fn prefix_of(word: &str, full: &str) -> bool {
    (word.len() >= 3 || word == full) && full.starts_with(word) && !NOT_PREFIXES.contains(&word)
}

/// `pos` 处的连接词（`on`、`at`、`in`）加空格，返回长度；不是这个词时返回 0。
fn connector(text: &str, pos: usize, words: &[&str]) -> usize {
    match word_at(text, pos) {
        Some(w) if words.contains(&w) => {
            let n = spaces(text, pos + w.len());
            if n > 0 {
                w.len() + n
            } else {
                0
            }
        }
        _ => 0,
    }
}

/// [on] today / tomorrow / tonight / someday / [next] weekday。
fn day_word(text: &str, pos: usize) -> Option<Hit> {
    let mut at = pos + connector(text, pos, &["on"]);
    let mut next_week = false;
    if word_at(text, at) == Some("next") {
        let n = spaces(text, at + 4);
        if n > 0 {
            at += 4 + n;
            next_week = true;
        }
    }
    let word = word_at(text, at)?;
    let len = at + word.len() - pos;
    if let Some(n) = WEEKDAYS.iter().position(|d| prefix_of(word, d)) {
        return Some(Hit {
            len,
            token: Token::Day(DayRef::Weekday {
                weekday: n as i64 + 1,
                next_week,
            }),
        });
    }
    if next_week {
        return None;
    }
    WORDS
        .iter()
        .find(|(w, _)| prefix_of(word, w))
        .map(|(_, r)| Hit {
            len,
            token: Token::Day(match r {
                DayRef::Offset(n) => DayRef::Offset(*n),
                DayRef::Evening => DayRef::Evening,
                _ => DayRef::Someday,
            }),
        })
}

/// [on] dec 5 / december 25th。
pub(crate) fn month_day(text: &str, pos: usize) -> Option<Hit> {
    let at = pos + connector(text, pos, &["on"]);
    let word = word_at(text, at)?;
    let month = MONTHS.iter().position(|m| prefix_of(word, m))? as i64 + 1;
    let mut at = at + word.len();
    let n = spaces(text, at);
    if n == 0 {
        return None;
    }
    at += n;
    let (day, n) = digits_at(text, at)?;
    at += n;
    for suffix in ["st", "nd", "rd", "th"] {
        if text[at..].starts_with(suffix) && digit_end(text, at + 2) {
            at += 2;
            break;
        }
    }
    digit_end(text, at).then_some(Hit {
        len: at - pos,
        token: if n > 2 {
            Token::Invalid
        } else {
            Token::Day(DayRef::MonthDay(month, day))
        },
    })
}

/// in 4 days / in 2 weeks / in 1 day。
fn relative(text: &str, pos: usize) -> Option<Hit> {
    let at = pos + connector(text, pos, &["in"]);
    if at == pos {
        return None;
    }
    let (count, n) = digits_at(text, at)?;
    let mut at = at + n;
    at += spaces(text, at);
    let unit = word_at(text, at)?;
    let days = match unit {
        "d" | "day" | "days" => 1,
        "w" | "wk" | "wks" | "week" | "weeks" => 7,
        _ => return None,
    };
    Some(Hit {
        len: at + unit.len() - pos,
        token: Token::Day(DayRef::Offset(count * days)),
    })
}

/// [at] 8pm / 8 pm / 8:30am / 12am。
pub(crate) fn time(text: &str, pos: usize) -> Option<Hit> {
    let mut at = pos + connector(text, pos, &["at"]);
    let (hour, n) = digits_at(text, at)?;
    if n > 2 {
        return None;
    }
    at += n;
    let mut minute = 0;
    if text[at..].starts_with(':') {
        let (m, l) = digits_at_any(text, at + 1)?;
        if l != 2 {
            return None;
        }
        minute = m;
        at += 1 + l;
    }
    let gap = spaces(text, at);
    at += gap;
    // 「8pm」紧挨数字，不能用 word_at（它要求前一个字符不是字母数字）。
    let n = text.as_bytes()[at..]
        .iter()
        .take_while(|c| c.is_ascii_alphabetic())
        .count();
    // 单字母 a / p 只在紧挨数字时算（"8a"），"3 a day" 里的 a 是冠词。
    let pm = match &text[at..at + n] {
        "am" => false,
        "pm" => true,
        "a" if gap == 0 => false,
        "p" if gap == 0 => true,
        _ => return None,
    };
    at += n;
    if !digit_end(text, at) {
        return None;
    }
    // 「15pm」：24 小时制后面多写了 pm，意思还是 15 点（K2，和 Things 一样宽容）。「15am」不是时间。
    if pm && (13..24).contains(&hour) {
        return Some(Hit {
            len: at - pos,
            token: Token::Time {
                hour,
                minute,
                bare: false,
            },
        });
    }
    if !(1..=12).contains(&hour) {
        return Some(Hit {
            len: at - pos,
            token: Token::Invalid,
        });
    }
    let hour = match (hour, pm) {
        (12, false) => 0,
        (12, true) => 12,
        (h, true) => h + 12,
        (h, false) => h,
    };
    Some(Hit {
        len: at - pos,
        token: Token::Time {
            hour,
            minute,
            bare: false,
        },
    })
}

// ---- When / 截止日输入框的记号（I3，见 candidates.rs）----

use super::candidates::{ends_at, time_tok, OffsetUnit, Tok, WordKind};

/// 记号表，按建议的先后：词、星期、月份，再是连接词和单位。
const TOKENS: &[(&str, Tok)] = &[
    ("today", Tok::Word(WordKind::Today)),
    ("tomorrow", Tok::Word(WordKind::Tomorrow)),
    ("tonight", Tok::Word(WordKind::Evening)),
    ("someday", Tok::Word(WordKind::Someday)),
    ("anytime", Tok::Word(WordKind::Anytime)),
    ("next", Tok::Next),
    ("in", Tok::In),
    ("from", Tok::From),
    ("after", Tok::From),
    ("last", Tok::Last),
    ("on", Tok::Filler),
    ("at", Tok::Filler),
    ("the", Tok::Filler),
    ("of", Tok::Filler),
    ("week", Tok::WeekWord),
    ("weeks", Tok::WeekWord),
    ("w", Tok::Unit(OffsetUnit::Week)),
    ("wk", Tok::Unit(OffsetUnit::Week)),
    ("wks", Tok::Unit(OffsetUnit::Week)),
    ("d", Tok::Unit(OffsetUnit::Day)),
    ("day", Tok::Unit(OffsetUnit::Day)),
    ("days", Tok::Unit(OffsetUnit::Day)),
    ("mo", Tok::Unit(OffsetUnit::Month)),
    ("month", Tok::Unit(OffsetUnit::Month)),
    ("months", Tok::Unit(OffsetUnit::Month)),
    ("y", Tok::Unit(OffsetUnit::Year)),
    ("yr", Tok::Unit(OffsetUnit::Year)),
    ("year", Tok::Unit(OffsetUnit::Year)),
    ("years", Tok::Unit(OffsetUnit::Year)),
    ("first", Tok::Ordinal(1)),
    ("second", Tok::Ordinal(2)),
    ("third", Tok::Ordinal(3)),
    ("fourth", Tok::Ordinal(4)),
    ("fifth", Tok::Ordinal(5)),
];

fn candidate_tokens(text: &str, pos: usize) -> Vec<(usize, Tok)> {
    let b = text.as_bytes();
    let mut out = Vec::new();
    if b[pos].is_ascii_digit() {
        out.extend(time_tok(time(text, pos)));
        // 3rd、9th
        let n = b[pos..].iter().take_while(|c| c.is_ascii_digit()).count();
        let end = pos + n + 2;
        if n <= 2
            && (pos == 0 || !b[pos - 1].is_ascii_digit())
            && end <= text.len()
            && text
                .get(pos + n..end)
                .is_some_and(|s| ["st", "nd", "rd", "th"].contains(&s))
            && b.get(end).is_none_or(|c| !c.is_ascii_alphanumeric())
        {
            if let Ok(v) = text[pos..pos + n].parse() {
                out.push((n + 2, Tok::Ordinal(v)));
            }
        }
        return out;
    }
    if !b[pos].is_ascii_alphabetic() || (pos > 0 && b[pos - 1].is_ascii_alphabetic()) {
        return out;
    }
    out.extend(time_tok(time(text, pos)));
    let n = b[pos..]
        .iter()
        .take_while(|c| c.is_ascii_alphabetic())
        .count();
    let word = &text[pos..pos + n];
    // 边输入边给：最后一个词可以只是前缀，哪怕只有一个字母。
    let at_end = ends_at(text, pos + n);
    // 「some」在句中是常用词，只有在最后时才当 someday 的前缀。
    let matches = |full: &str| {
        word == full || (full.starts_with(word) && (at_end || (word.len() >= 3 && word != "some")))
    };
    let mut push = |tok: Tok| {
        if !out.iter().any(|(_, t)| *t == tok) {
            out.push((n, tok));
        }
    };
    for (full, tok) in &TOKENS[..5] {
        if matches(full) {
            push(*tok);
        }
    }
    for (i, full) in WEEKDAYS.iter().enumerate() {
        if matches(full) {
            push(Tok::Weekday {
                weekday: i as i64 + 1,
                next: false,
            });
        }
    }
    for (i, full) in MONTHS.iter().enumerate() {
        // 月份至少两个字母：「17d」是 17 天，不是 12 月 17 日。
        if matches(full) && word.len() >= 2 {
            push(Tok::Month(i as i64 + 1));
        }
    }
    for (full, tok) in &TOKENS[5..] {
        // 连接词和单位：单位的缩写（d、w、mo、y）只认整个词，其余可以是前缀。
        if word == *full || (at_end && full.len() > 2 && full.starts_with(word)) {
            push(*tok);
        }
    }
    // 整个词就是它的读法排在前缀的读法前面：「17d」是 17 天，不是 12 月 17 日。
    out.sort_by_key(|(_, tok)| !exact(word, *tok));
    out
}

fn exact(word: &str, tok: Tok) -> bool {
    match tok {
        Tok::Weekday { weekday, .. } => WEEKDAYS[weekday as usize - 1] == word,
        Tok::Month(m) => MONTHS[m as usize - 1] == word,
        tok => TOKENS.iter().any(|(w, t)| *w == word && *t == tok),
    }
}
