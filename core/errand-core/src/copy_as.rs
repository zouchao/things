//! 拷贝为 JSON、纯文本（N30，Things 3.26 的 Edit › Copy As）。只读。
//!
//! JSON 照 Things URL scheme 的 `json` 命令（文章 2803573「Describing Things objects in JSON」）：对象是 `type` +
//! `attributes`，字段名、取值、先后都用它的；没有值的字段不写（那里每个字段都是可选的）。Errand 自己的 ID 不写：
//! `list-id` 会盖过 `list`，而那边不认识这个 ID。
//!
//! 纯文本 Things 没有公布样子，只知道按文字拷贝重复任务时带截止日（3.7.4 的修复），粘贴时认 `- [ ]`。
//! 这里是标题、备注、清单（`- [ ]` / `- [x]`）、截止日；项目后面列它的任务，分组标题自成一段。
//!
//! 列表里的注（N31）Things 没有公布写法。JSON 写成 `to-do` 加一个它没有的字段 `note: true`：Things 的解码器
//! （ThingsJSONCoder）遇到不认识的 `type` 拒收整个数组，不认识的字段略过，文字不丢。纯文本里没有勾选框。

use rusqlite::Connection;
use serde::Serialize;

use crate::date::{utc_iso, Day};
use crate::quick_entry;
use crate::views::{self, Loaded};
use crate::{queries, repeat, CoreError, ItemKind, ItemRow, ItemStatus, RepeatKind, TagRow, When};

#[derive(Serialize)]
#[serde(tag = "type", content = "attributes", rename_all = "kebab-case")]
enum Object {
    ToDo(Item),
    Project(Item),
    Heading(Heading),
    ChecklistItem(Check),
}

/// 任务和项目：字段几乎一样，各自没有的留空。
#[derive(Serialize, Default)]
#[serde(rename_all = "kebab-case")]
struct Item {
    title: String,
    /// 列表里的注（N31），Errand 自己的字段。
    #[serde(skip_serializing_if = "is_false")]
    note: bool,
    #[serde(skip_serializing_if = "String::is_empty")]
    notes: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    when: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    deadline: Option<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    tags: Vec<String>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    checklist_items: Vec<Object>,
    /// 任务所在的项目或领域。
    #[serde(skip_serializing_if = "Option::is_none")]
    list: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    heading: Option<String>,
    /// 项目所在的领域。
    #[serde(skip_serializing_if = "Option::is_none")]
    area: Option<String>,
    #[serde(skip_serializing_if = "is_false")]
    completed: bool,
    #[serde(skip_serializing_if = "is_false")]
    canceled: bool,
    creation_date: String,
    #[serde(skip_serializing_if = "Option::is_none")]
    completion_date: Option<String>,
    /// 项目里的任务和分组标题。
    #[serde(skip_serializing_if = "Vec::is_empty")]
    items: Vec<Object>,
}

#[derive(Serialize)]
struct Heading {
    title: String,
    #[serde(skip_serializing_if = "is_false")]
    archived: bool,
}

#[derive(Serialize)]
struct Check {
    title: String,
    #[serde(skip_serializing_if = "is_false")]
    completed: bool,
}

fn is_false(b: &bool) -> bool {
    !b
}

pub(crate) fn json(conn: &Connection, ids: &[String], today: Day) -> Result<String, CoreError> {
    let objects = objects(conn, ids, today)?;
    Ok(serde_json::to_string_pretty(&objects).expect("strings and bools always serialize"))
}

pub(crate) fn text(
    conn: &Connection,
    ids: &[String],
    deadline_label: &str,
    today: Day,
) -> Result<String, CoreError> {
    let blocks: Vec<String> = objects(conn, ids, today)?
        .iter()
        .map(|o| block(o, deadline_label))
        .collect();
    Ok(blocks.join("\n\n"))
}

/// 一项的链接（「拷贝链接」，N26）。计划里的预测行还没有自己的任务，链接是它的模板。
pub(crate) fn link(conn: &Connection, id: &str, today: Day) -> Result<String, CoreError> {
    load(conn, id, today)?;
    let item = id.rsplit_once('@').map_or(id, |(template, _)| template);
    Ok(quick_entry::show_link(item))
}

/// 一项，或计划里的预测行（`模板ID@期次`）：它的模板和那一期。
fn load(conn: &Connection, id: &str, today: Day) -> Result<(Loaded, Option<Day>), CoreError> {
    let not_found = || CoreError::NotFound { id: id.to_owned() };
    let (item, key) = match id.rsplit_once('@') {
        Some((template, day)) => (template, Some(Day::parse(day).ok_or_else(not_found)?)),
        None => (id, None),
    };
    let loaded = views::load_one(conn, item, today)?;
    if loaded.deleted() || (key.is_some() && !loaded.template()) {
        return Err(not_found());
    }
    Ok((loaded, key))
}

fn objects(conn: &Connection, ids: &[String], today: Day) -> Result<Vec<Object>, CoreError> {
    let reader = Reader {
        conn,
        today,
        tags: queries::tags(conn)?,
    };
    ids.iter().map(|id| reader.object(id)).collect()
}

struct Reader<'a> {
    conn: &'a Connection,
    today: Day,
    tags: Vec<TagRow>,
}

impl Reader<'_> {
    fn object(&self, id: &str) -> Result<Object, CoreError> {
        let (loaded, key) = load(self.conn, id, self.today)?;
        let row = &loaded.row;
        let fields = self.fields(row, key)?;
        if loaded.project() {
            return Ok(Object::Project(Item {
                area: row.container_title.clone(),
                items: self.contents(&row.id)?,
                ..fields
            }));
        }
        let heading = match (&row.project_id, &row.heading_id) {
            (Some(p), Some(h)) => queries::headings(self.conn, p)?
                .into_iter()
                .find(|x| x.id == *h)
                .map(|x| x.title),
            _ => None,
        };
        Ok(Object::ToDo(Item {
            list: row.container_title.clone(),
            heading,
            ..fields
        }))
    }

    /// 项目里的全部任务和分组标题，按项目页的顺序；含已归档的，不含垃圾箱里的。
    fn contents(&self, project: &str) -> Result<Vec<Object>, CoreError> {
        let rows = views::project_contents(self.conn, project, self.today)?;
        let under = |heading: Option<&str>| -> Result<Vec<Object>, CoreError> {
            rows.iter()
                .filter(|r| r.heading_id.as_deref() == heading)
                .map(|r| Ok(Object::ToDo(self.fields(r, None)?)))
                .collect()
        };
        let mut out = under(None)?;
        for h in queries::headings(self.conn, project)? {
            out.push(Object::Heading(Heading {
                title: h.title,
                archived: h.archived,
            }));
            out.extend(under(Some(&h.id))?);
        }
        Ok(out)
    }

    fn fields(&self, row: &ItemRow, key: Option<Day>) -> Result<Item, CoreError> {
        let mut when = row.when.clone();
        let mut deadline = row.deadline.clone();
        let mut reminder = row.reminder_time.clone();
        // 模板自己没有日子，按规则算：预测行是它那一期，模板是下一期。
        if let Some(info) = row
            .repeat
            .as_ref()
            .filter(|r| r.kind == RepeatKind::Template)
        {
            let dates = repeat::occurrence_dates(self.conn, &info.rule_id, key)?;
            when = dates.as_ref().map_or(When::Anytime, |d| When::On {
                date: d.appear.to_string(),
                evening: false,
            });
            deadline = dates
                .as_ref()
                .and_then(|d| d.deadline)
                .map(|d| d.to_string());
            reminder = dates.and_then(|d| d.reminder_time);
        }
        let info = views::item_info(self.conn, &row.id)?;
        Ok(Item {
            title: row.title.clone(),
            note: row.kind == ItemKind::Note,
            notes: row.notes.clone(),
            when: when_text(&when, reminder.as_deref(), self.today),
            deadline,
            tags: self
                .tags
                .iter()
                .filter(|t| row.tag_ids.contains(&t.id))
                .map(|t| t.title.clone())
                .collect(),
            checklist_items: queries::checklist(self.conn, &row.id)?
                .into_iter()
                .map(|c| {
                    Object::ChecklistItem(Check {
                        title: c.title,
                        completed: c.done,
                    })
                })
                .collect(),
            completed: row.status == ItemStatus::Completed,
            canceled: row.status == ItemStatus::Canceled,
            creation_date: utc_iso(info.created_at),
            completion_date: info.closed_at.map(utc_iso),
            ..Item::default()
        })
    }
}

/// Things 的 `when`。收件箱不写：没有 `when` 也没有 `list` 的就进收件箱。今天写成日期，隔天再粘贴也还是那一天；
/// 今晚只有 `evening` 这一种写法。
fn when_text(when: &When, reminder: Option<&str>, today: Day) -> Option<String> {
    let day = match when {
        When::Inbox => return None,
        When::Anytime => return Some("anytime".into()),
        When::Someday => return Some("someday".into()),
        When::On { date, evening } if *evening && *date == today.to_string() => "evening",
        When::On { date, .. } => date,
    };
    Some(match reminder {
        Some(time) => format!("{day}@{time}"),
        None => day.to_owned(),
    })
}

/// 顶层的一项：标题、备注、清单、截止日各占一行。项目再列里面的任务：不在分组里的一段，每个分组一段，
/// 段与段之间空一行。
fn block(object: &Object, deadline_label: &str) -> String {
    let (Object::ToDo(item) | Object::Project(item)) = object else {
        return String::new();
    };
    let head = [vec![item.title.clone()], details(item, deadline_label)].concat();
    let mut sections = vec![head, Vec::new()];
    for child in &item.items {
        match child {
            Object::Heading(h) => sections.push(vec![h.title.clone()]),
            Object::ToDo(t) => {
                let lines = sections.last_mut().expect("never empty");
                lines.push(if t.note {
                    format!("- {}", t.title)
                } else {
                    check(&t.title, t.completed || t.canceled)
                });
                lines.extend(details(t, deadline_label).iter().map(|d| indent(d)));
            }
            _ => {}
        }
    }
    sections
        .into_iter()
        .map(|lines| {
            let lines: Vec<String> = lines.into_iter().filter(|l| !l.is_empty()).collect();
            lines.join("\n")
        })
        .filter(|s| !s.is_empty())
        .collect::<Vec<_>>()
        .join("\n\n")
}

/// 任务下面的内容缩进两格，空行不留尾随空格。
fn indent(text: &str) -> String {
    text.split('\n')
        .map(|l| {
            if l.is_empty() {
                String::new()
            } else {
                format!("  {l}")
            }
        })
        .collect::<Vec<_>>()
        .join("\n")
}

fn details(item: &Item, deadline_label: &str) -> Vec<String> {
    let mut lines = Vec::new();
    if !item.notes.is_empty() {
        lines.push(item.notes.clone());
    }
    for c in &item.checklist_items {
        if let Object::ChecklistItem(c) = c {
            lines.push(check(&c.title, c.completed));
        }
    }
    if let Some(day) = &item.deadline {
        lines.push(format!("{deadline_label}{day}"));
    }
    lines
}

fn check(title: &str, done: bool) -> String {
    format!("- [{}] {title}", if done { 'x' } else { ' ' })
}
