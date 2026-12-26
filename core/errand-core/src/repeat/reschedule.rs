//! 把重复任务挪到别的日子（N27，Things 3.23 的 Make Exception / Update Rule）。
//!
//! - 「只改这一次」就是日期命令本身：作用于预测行（`模板@期次`）或模板时，先落实那一期的副本，
//!   再改副本的日期（`rows_to_date`）。规则不变。
//! - 「更新规则」（`repeat.reschedule`）：那一期挪到新的日子，以后的跟着走，之前的留在原来的日子。
//! - 要不要问由 `question` 判断。只有固定日程的预测行和模板才问；完成后模式、已生成的副本、
//!   新日子本来就在日程里、某天、随时、一次挪几个重复任务，都不问。

use rusqlite::{params, types::Value};

use super::{
    catch_up, consumed, copy_with_key, day_value, ensure_pending_key, int_value, keys, load_rule,
    materialise, next_unconsumed, open_copies, rule_of, set_rule, text, Freq, Pattern, RepeatKind,
    RepeatMode, RepeatState, Rule, RuleRow,
};
use crate::date::{days_in_month, Day};
use crate::domain::{DayStep, WhenInput};
use crate::nlp_date::{self, ParsedWhen};
use crate::ops::{self, Ctx};
use crate::views::{self, parse_day};
use crate::{Command, CoreError};

/// 改到哪一天：日期命令的三种写法。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RescheduleTo {
    When(WhenInput),
    Step(DayStep),
    /// Jump Start 输入框的文字；带时间时，「更新规则」把时间写进规则的提醒。
    Text(String),
}

/// 要问用户的内容（`Core::reschedule_question`）。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct RescheduleQuestion {
    pub template_id: String,
    pub title: String,
    /// 那一期原来的出现日和要挪到的出现日。
    pub from: String,
    pub to: String,
    /// 更新规则以后，那一期的名义重复日（有截止日时就是截止日）。
    pub occurrence_after: String,
}

/// 解析后的目标。
struct Target {
    day: Option<Day>,
    evening: bool,
    time: Option<String>,
}

fn invalid(reason: impl Into<String>) -> CoreError {
    CoreError::Invalid {
        reason: reason.into(),
    }
}

impl RescheduleTo {
    /// `from`：那一期现在的出现日，±1 天 / ±1 周从它算。
    fn target(&self, from: Day, today: Day) -> Result<Target, CoreError> {
        let on = |day| Target {
            day,
            evening: false,
            time: None,
        };
        Ok(match self {
            RescheduleTo::Step(step) => on(Some(from.add_days(step.days()))),
            RescheduleTo::When(WhenInput::Today) => on(Some(today)),
            RescheduleTo::When(WhenInput::Evening) => Target {
                evening: true,
                ..on(Some(today))
            },
            RescheduleTo::When(WhenInput::On(d)) => on(Some(parse_day(d)?)),
            RescheduleTo::When(WhenInput::Anytime | WhenInput::Someday) => on(None),
            RescheduleTo::Text(t) => {
                let (when, time) = nlp_date::parse_when(t, &today.to_string())?;
                let (day, evening) = match when {
                    ParsedWhen::On(d) => (Some(parse_day(&d)?), false),
                    ParsedWhen::Evening => (Some(today), true),
                    ParsedWhen::Someday | ParsedWhen::Anytime => (None, false),
                };
                Target { day, evening, time }
            }
        })
    }

    /// 作用于 `ids` 的普通日期命令。
    fn command(&self, ids: Vec<String>) -> Command {
        match self.clone() {
            RescheduleTo::When(when) => Command::SetWhen { ids, when },
            RescheduleTo::Step(step) => Command::ShiftWhen { ids, step },
            RescheduleTo::Text(text) => Command::JumpStart { ids, text },
        }
    }
}

/// 预测行的 ID 是 `模板ID@期次`。
pub(crate) fn forecast_key(id: &str) -> Option<(&str, Day)> {
    let (template, day) = id.rsplit_once('@')?;
    Some((template, Day::parse(day)?))
}

/// 预测行或模板指的那一期。
enum Row {
    /// 普通项、已生成的副本：照常改日期。
    Plain,
    /// 固定日程还没落实的一期。
    Pending(RuleRow, Day),
    /// 完成后模式的模板：它现在的副本。
    Current(String),
}

fn resolve(ctx: &Ctx<'_>, id: &str) -> Result<Row, CoreError> {
    if let Some((template, key)) = forecast_key(id) {
        let row = load_rule(ctx.conn, &rule_of(&ctx.item(template)?)?)?;
        if row.mode != RepeatMode::Schedule || row.state != RepeatState::Active {
            return Err(invalid(format!("{key} is not an upcoming occurrence")));
        }
        ensure_pending_key(ctx.conn, &row, key)?;
        return Ok(Row::Pending(row, key));
    }
    let item = ctx.item(id)?;
    let template = item.row.repeat.as_ref();
    let Some(info) = template.filter(|r| r.kind == RepeatKind::Template) else {
        return Ok(Row::Plain);
    };
    let row = load_rule(ctx.conn, &info.rule_id)?;
    let nothing = || invalid(format!("`{id}` has no upcoming occurrence to move"));
    match (row.mode, row.state) {
        (RepeatMode::Schedule, RepeatState::Active) => {
            let key = next_unconsumed(ctx.conn, &row)?.ok_or_else(nothing)?;
            Ok(Row::Pending(row, key))
        }
        (RepeatMode::AfterCompletion, _) => {
            let open = open_copies(ctx.conn, &row.id)?;
            Ok(Row::Current(open.into_iter().next().ok_or_else(nothing)?))
        }
        _ => Err(nothing()),
    }
}

/// 日期命令的对象换成真实的项：预测行和模板指的那一期先落实成副本（同一个撤销组）。
/// `same_day`：命令只设日期时是那一天；本来就在那天的期次不动，也不落实。
/// 返回换好的 ID 和第一份新副本。
pub(crate) fn rows_to_date(
    ctx: &mut Ctx<'_>,
    ids: &[String],
    same_day: Option<Day>,
) -> Result<(Vec<String>, Option<String>), CoreError> {
    let templates: bool = ctx.conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM items WHERE is_template = 1
           AND id IN (SELECT value FROM json_each(?1)))",
        [views::serde_json_array(ids)],
        |r| r.get(0),
    )?;
    if !templates && ids.iter().all(|id| forecast_key(id).is_none()) {
        return Ok((ids.to_vec(), None));
    }
    // 先认出每一行，再落实：同时选中模板和它的下一期时是同一期，只落实一份。
    let rows = ids
        .iter()
        .map(|id| resolve(ctx, id))
        .collect::<Result<Vec<_>, _>>()?;
    let mut out: Vec<String> = Vec::new();
    let mut made = None;
    for (id, row) in ids.iter().zip(rows) {
        let real = match row {
            Row::Plain => id.clone(),
            Row::Current(copy) => copy,
            Row::Pending(row, key) => {
                if same_day == Some(row.appear(key)) {
                    continue;
                }
                match copy_with_key(ctx.conn, &row.id, key)? {
                    Some(copy) => copy,
                    None => {
                        let copy = materialise(ctx, &row, key, row.appear(key))?;
                        ctx.views.push(crate::View::Upcoming);
                        made.get_or_insert_with(|| copy.clone());
                        copy
                    }
                }
            }
        };
        if !out.contains(&real) {
            out.push(real);
        }
    }
    Ok((out, made))
}

/// 一次要改的那条规则、那一期和目标。
struct Move {
    index: usize,
    row: RuleRow,
    key: Day,
    target: Target,
    to: Day,
}

/// 该不该问，问的是哪一期。选中了几条固定日程的期次时不问：重复规则不能批量改（文章 2803564）。
fn askable(ctx: &Ctx<'_>, ids: &[String], to: &RescheduleTo) -> Result<Option<Move>, CoreError> {
    let mut found = None;
    for (index, id) in ids.iter().enumerate() {
        if let Row::Pending(row, key) = resolve(ctx, id)? {
            if found.replace((index, row, key)).is_some() {
                return Ok(None);
            }
        }
    }
    let Some((index, row, key)) = found else {
        return Ok(None);
    };
    let from = row.appear(key);
    let target = to.target(from, ctx.today)?;
    // 过去的日子不能当规则的起点，只能是这一次的例外。
    let Some(to) = target.day.filter(|d| *d != from && *d >= ctx.today) else {
        return Ok(None);
    };
    // 日程里本来就有的日子：没有规则可改（Things iPhone 3.25.3）。
    if row.rule()?.contains(row.anchor, nominal(&row, to)) {
        return Ok(None);
    }
    Ok(Some(Move {
        index,
        row,
        key,
        target,
        to,
    }))
}

/// 出现在 `appear` 的那一期的名义重复日。
fn nominal(row: &RuleRow, appear: Day) -> Day {
    appear.add_days(row.lead_days.unwrap_or(0))
}

pub(crate) fn question(
    ctx: &Ctx<'_>,
    ids: &[String],
    to: &RescheduleTo,
) -> Result<Option<RescheduleQuestion>, CoreError> {
    let Some(m) = askable(ctx, ids, to)? else {
        return Ok(None);
    };
    Ok(Some(RescheduleQuestion {
        title: ctx.item(&m.row.template_id)?.row.title,
        from: m.row.appear(m.key).to_string(),
        to: m.to.to_string(),
        occurrence_after: nominal(&m.row, m.to).to_string(),
        template_id: m.row.template_id,
    }))
}

/// `repeat.reschedule`：选中的重复任务改规则，其余的照常改日期，一个撤销组。
/// 返回那一期的副本（要在今天出现、所以当场落实时）。
pub(crate) fn update_rule(
    ctx: &mut Ctx<'_>,
    ids: &[String],
    to: &RescheduleTo,
) -> Result<Option<String>, CoreError> {
    let m = askable(ctx, ids, to)?.ok_or_else(|| invalid("there is no repeat rule to update"))?;
    let mut rest = ids.to_vec();
    rest.remove(m.index);
    let made = shift(ctx, m)?;
    if !rest.is_empty() {
        ops::apply(ctx, &to.command(rest))?;
    }
    Ok(made)
}

fn shift(ctx: &mut Ctx<'_>, m: Move) -> Result<Option<String>, CoreError> {
    let Move {
        row,
        key,
        target,
        to,
        ..
    } = m;
    let new_key = nominal(&row, to);
    let old = row.rule()?;
    let Moved {
        rule,
        rest,
        from_part,
        to_part,
    } = old.moved(row.anchor, key, new_key);

    // 留在原来日子的期次：它之前的，和它跨过去的、不归它那条日期规则管的。改过的规则不会再产生它们，
    // 所以现在落实；改过的规则里还有的（往前挪时）键相同，不会生成第二份。
    let mut used = 0;
    let stay: Vec<Day> = keys(&row, &old)
        .take_while(|k| *k < key.max(new_key))
        .filter(|k| *k < key || (*k > key && rest.contains(row.anchor, *k)))
        .collect();
    for k in stay {
        if !consumed(ctx.conn, &row.id, k)? {
            materialise(ctx, &row, k, row.appear(k))?;
        }
        if k < new_key || !rule.contains(new_key, k) {
            used += 1;
        }
    }
    // 它后面已经落实或跳过的期次：挪过以后对应的那一期不再生成。
    let last: Option<String> = ctx.conn.query_row(
        "SELECT MAX(d) FROM (
           SELECT occurrence_date AS d FROM items WHERE repeat_rule_id = ?1
           UNION ALL SELECT occurrence_date FROM skipped_occurrences
             WHERE rule_id = ?1 AND deleted_at IS NULL)",
        [&row.id],
        |r| r.get(0),
    )?;
    let last = last.as_deref().and_then(Day::parse).unwrap_or(key);
    let before = from_part.series(row.anchor).skip_while(|k| *k <= key);
    let now = to_part.series(new_key).skip_while(|k| *k <= new_key);
    let followers: Vec<(Day, Day)> = before.take_while(|k| *k <= last).zip(now).collect();
    for (before, now) in followers {
        if consumed(ctx.conn, &row.id, before)? && !consumed(ctx.conn, &row.id, now)? {
            skip(ctx, &row.id, now)?;
        }
    }

    let until = row.until.map(|u| u.max(new_key));
    let mut cols: Vec<(&str, Value)> = vec![
        ("rrule", text(&rule.canonical())),
        ("anchor_date", text(&new_key.to_string())),
        ("until_date", day_value(until)),
        ("next_date", day_value(Some(new_key))),
        (
            "remaining_count",
            int_value(row.remaining.map(|n| n - used)),
        ),
    ];
    if let Some(time) = &target.time {
        cols.push(("reminder_time", text(time)));
    }
    set_rule(ctx, &row.id, &cols)?;
    let row = load_rule(ctx.conn, &row.id)?;

    // 今天、今晚：当场落实。新的期次键已经有副本时（以前的规则留下的）用原来的键，两份都在。
    let taken = consumed(ctx.conn, &row.id, new_key)?;
    let mut made = None;
    if to == ctx.today || taken {
        let id = materialise(ctx, &row, if taken { key } else { new_key }, to)?;
        ctx.set(
            &id,
            &[
                ("evening", Value::Integer(i64::from(target.evening))),
                ("deadline", day_value(row.deadline(new_key))),
            ],
        )?;
        made = Some(id);
    }
    catch_up(ctx, &row)?;
    ctx.views.push(crate::View::Upcoming);
    Ok(made)
}

pub(super) fn skip(ctx: &mut Ctx<'_>, rule_id: &str, key: Day) -> Result<(), CoreError> {
    let id = uuid::Uuid::now_v7().to_string();
    ctx.group.touch(ctx.conn, "skipped_occurrences", &id)?;
    ctx.conn.execute(
        "INSERT INTO skipped_occurrences (id, rule_id, occurrence_date, created_at, updated_at)
         VALUES (?1, ?2, ?3, ?4, ?4)",
        params![id, rule_id, key.to_string(), ctx.now],
    )?;
    Ok(())
}

/// 改过的规则，和它拆开的几部分。
struct Moved {
    rule: Rule,
    /// 没有动的日期规则。
    rest: Rule,
    /// 产生被挪那一期的日期规则（同一天的可能有几条）：挪之前、之后。
    from_part: Rule,
    to_part: Rule,
}

impl Rule {
    /// `day` 是不是这条规则的日子：不看起点（起点之前的同一个星期几也算）和次数，看结束日。
    fn contains(&self, anchor: Day, day: Day) -> bool {
        if self.until.is_some_and(|u| day > u) {
            return false;
        }
        let ((ay, am, _), (y, m, _)) = (anchor.ymd(), day.ymd());
        let steps = match self.freq {
            Freq::Daily => day.epoch_days() - anchor.epoch_days(),
            Freq::Weekly => {
                let monday = |d: Day| d.epoch_days() - d.weekday();
                (monday(day) - monday(anchor)) / 7
            }
            Freq::Monthly => (y - ay) * 12 + m - am,
            Freq::Yearly => y - ay,
        };
        steps % self.interval == 0 && self.period(anchor, steps / self.interval).contains(&day)
    }

    fn with(&self, patterns: Vec<Pattern>) -> Rule {
        Rule {
            patterns,
            until: None,
            count: None,
            ..self.clone()
        }
    }

    /// 期次 `key` 挪到 `to`：只有产生它的那一条日期规则变（「每周一、三」挪周一，周三不动）。
    /// 新规则以 `to` 为起点：每 N 天、每 N 周从它数起。
    fn moved(&self, anchor: Day, key: Day, to: Day) -> Moved {
        let mut parts: Vec<Pattern> = self
            .patterns
            .iter()
            .flat_map(|p| p.split(self, anchor))
            .collect();
        // 短的月份里 30 号、31 号是同一天，是同一期，一起换。
        let hit: Vec<bool> = parts
            .iter()
            .map(|p| self.with(vec![p.clone()]).contains(anchor, key))
            .collect();
        let pick = |want: bool| {
            let zipped = parts.iter().zip(&hit);
            let picked = zipped.filter(|(_, h)| **h == want);
            picked.map(|(p, _)| p.clone()).collect::<Vec<_>>()
        };
        let (from_part, rest) = (self.with(pick(true)), self.with(pick(false)));
        for (p, _) in parts.iter_mut().zip(&hit).filter(|(_, h)| **h) {
            *p = p.moved_to(self.freq, to);
        }
        let new = parts.iter().zip(&hit).filter(|(_, h)| **h);
        let to_part = self.with(new.map(|(p, _)| p.clone()).collect());
        Moved {
            rule: self.with(Pattern::merge(parts)),
            rest,
            from_part,
            to_part,
        }
    }
}

impl Pattern {
    /// 拆成一个日子一条。没有 BY* 的那一条跟着起点走；和别的并列时起点会变，所以写明。
    fn split(&self, rule: &Rule, anchor: Day) -> Vec<Pattern> {
        let one = |byday, bymonthday, bymonth| Pattern {
            byday,
            bymonthday,
            bymonth,
            bysetpos: None,
        };
        let (_, month, day) = anchor.ymd();
        let bare = self.byday.is_empty() && self.bymonthday.is_empty();
        if bare && self.bymonth.is_empty() {
            return vec![match rule.freq {
                Freq::Weekly if rule.patterns.len() > 1 => {
                    one(vec![(0, anchor.weekday())], vec![], vec![])
                }
                Freq::Monthly if rule.patterns.len() > 1 => one(vec![], vec![day], vec![]),
                Freq::Yearly if rule.patterns.len() > 1 => one(vec![], vec![day], vec![month]),
                _ => self.clone(),
            }];
        }
        let months: Vec<Vec<i64>> = match self.bymonth.len() {
            0 => vec![vec![]],
            _ => self.bymonth.iter().map(|m| vec![*m]).collect(),
        };
        let mut out = Vec::new();
        for bymonth in months {
            if self.bysetpos.is_some() {
                out.push(Pattern {
                    bymonth,
                    ..self.clone()
                });
            } else if bare {
                out.push(one(vec![], vec![day], bymonth));
            } else {
                out.extend(
                    self.byday
                        .iter()
                        .map(|d| one(vec![*d], vec![], bymonth.clone())),
                );
                let days = self.bymonthday.iter();
                out.extend(days.map(|d| one(vec![], vec![*d], bymonth.clone())));
            }
        }
        out
    }

    /// 同一种写法、换到 `to` 这一天：星期几还是星期几，每月第 N 个还是第 N 个，每月几号还是几号。
    /// 「最后一个工作日」这种集合没有对应的写法，变成每月几号。
    fn moved_to(&self, freq: Freq, to: Day) -> Pattern {
        let (y, m, d) = to.ymd();
        let bare = self.byday.is_empty() && self.bymonthday.is_empty();
        if bare {
            return self.clone();
        }
        let nth = match self.byday.first() {
            Some(_) if self.bysetpos.is_some() => None,
            Some((0, _)) => Some(0),
            // 第五个不是每个月都有；倒数的规则还落在最后一周时仍是「最后一个」。
            Some((n, _)) => {
                let count = (d - 1) / 7 + 1;
                let last = *n < 0 && d + 7 > days_in_month(y, m);
                Some(if last || count == 5 { -1 } else { count })
            }
            None => None,
        };
        Pattern {
            byday: nth.map(|n| (n, to.weekday())).into_iter().collect(),
            bymonthday: if nth.is_none() { vec![d] } else { vec![] },
            bymonth: if freq == Freq::Yearly {
                vec![m]
            } else {
                vec![]
            },
            bysetpos: None,
        }
    }

    /// 拆开的合回去：同样写法、同样月份的并成一行（设置重复的对话框也是这样写的）。
    fn merge(parts: Vec<Pattern>) -> Vec<Pattern> {
        let mut out: Vec<Pattern> = Vec::new();
        for p in parts {
            let home = out.iter_mut().find(|q| {
                q.bymonth == p.bymonth
                    && q.bysetpos.is_none()
                    && p.bysetpos.is_none()
                    && q.byday.is_empty() == p.byday.is_empty()
            });
            match home {
                None => out.push(p),
                Some(q) => {
                    for d in p.byday {
                        if !q.byday.contains(&d) {
                            q.byday.push(d);
                        }
                    }
                    for d in p.bymonthday {
                        if !q.bymonthday.contains(&d) {
                            q.bymonthday.push(d);
                        }
                    }
                }
            }
        }
        out
    }
}
