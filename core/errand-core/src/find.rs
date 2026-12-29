//! Find Items（N43，Things 支持文章 9596775 的 Find Items）：只读查询，返回命中的 ID。
//!
//! 和界面上的搜索（`search.rs`、快速查找、继续搜索）是两回事：那两处一行没改。
//! 这里照文章那张筛选表判定，标题和备注是「含有这段文字」（大小写、全角、重音不论，
//! 用 `normalize_for_search`，和搜索同一套规范化），不是全文检索的分词。
//!
//! 范围：库里所有没有打墓碑的行——任务、笔记、项目（含垃圾箱里的、已入日志的、重复模板）、
//! 分组标题（含已归档的）、领域。和 N41 用「各列表取并集」得到的范围一致。
//!
//! 时间：创建 / 修改 / 完成在库里是绝对时间戳（毫秒），区间也按毫秒给，比较与时区无关。
//! 提醒在库里是「开始日 + 本地时刻」，没有绝对时间戳，所以它的区间按本地墙上时间
//! `YYYY-MM-DDTHH:MM` 给（定长，可以直接比字符串），由平台层把绝对时刻换算成本地。

use std::collections::HashMap;

use rusqlite::Connection;

use crate::date::Day;
use crate::domain::{ItemKind, ItemStatus};
use crate::search::normalize_for_search;
use crate::store::now_ms;
use crate::{views, CoreError, When};

/// 结果上限（Things：「Results are limited to a maximum of 500 items」）。
pub const FIND_LIMIT: usize = 500;

/// 项的类型。笔记（N31）在快捷指令里算任务，和 N41 一样。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindKind {
    Todo,
    Heading,
    Project,
    Area,
}

impl FindKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            FindKind::Todo => "todo",
            FindKind::Heading => "heading",
            FindKind::Project => "project",
            FindKind::Area => "area",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "todo" => Some(FindKind::Todo),
            "heading" => Some(FindKind::Heading),
            "project" => Some(FindKind::Project),
            "area" => Some(FindKind::Area),
            _ => None,
        }
    }
}

/// Things 的 Start：On Date / Anytime / Someday。收件箱另看 `is_inbox`。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindStart {
    OnDate,
    Anytime,
    Someday,
}

impl FindStart {
    pub fn as_str(&self) -> &'static str {
        match self {
            FindStart::OnDate => "on_date",
            FindStart::Anytime => "anytime",
            FindStart::Someday => "someday",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "on_date" => Some(FindStart::OnDate),
            "anytime" => Some(FindStart::Anytime),
            "someday" => Some(FindStart::Someday),
            _ => None,
        }
    }
}

/// Sort by（文章的八种）。都是升序；没有值的排在最后。`None` 是库里的顺序（手动排序值）。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum FindSort {
    Title,
    Start,
    Reminder,
    Deadline,
    Completion,
    Creation,
    Modification,
    Random,
}

impl FindSort {
    pub fn as_str(&self) -> &'static str {
        match self {
            FindSort::Title => "title",
            FindSort::Start => "start",
            FindSort::Reminder => "reminder",
            FindSort::Deadline => "deadline",
            FindSort::Completion => "completion",
            FindSort::Creation => "creation",
            FindSort::Modification => "modification",
            FindSort::Random => "random",
        }
    }

    pub fn parse(name: &str) -> Option<Self> {
        match name {
            "title" => Some(FindSort::Title),
            "start" => Some(FindSort::Start),
            "reminder" => Some(FindSort::Reminder),
            "deadline" => Some(FindSort::Deadline),
            "completion" => Some(FindSort::Completion),
            "creation" => Some(FindSort::Creation),
            "modification" => Some(FindSort::Modification),
            "random" => Some(FindSort::Random),
            _ => None,
        }
    }
}

/// 绝对时间戳的区间，两端都含；`None` 的那一端不设限。两端相同就是「等于这一刻」。
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct StampRange {
    pub from: Option<i64>,
    pub to: Option<i64>,
}

impl StampRange {
    fn holds(&self, at: Option<i64>) -> bool {
        match at {
            None => false,
            Some(at) => {
                self.from.is_none_or(|from| at >= from) && self.to.is_none_or(|to| at <= to)
            }
        }
    }
}

/// 提醒的区间：本地墙上时间 `YYYY-MM-DDTHH:MM`，两端都含。
#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct ReminderRange {
    pub from: Option<String>,
    pub to: Option<String>,
}

impl ReminderRange {
    fn holds(&self, at: Option<&str>) -> bool {
        match at {
            None => false,
            Some(at) => {
                self.from.as_deref().is_none_or(|from| at >= from)
                    && self.to.as_deref().is_none_or(|to| at <= to)
            }
        }
    }
}

/// Find Items 的筛选。`None` / 空的字段不筛。标签给 ID（名字由平台层解析，库里没有时报错）。
#[derive(Debug, Clone, PartialEq)]
pub struct FindQuery {
    pub kind: Option<FindKind>,
    pub title: Option<String>,
    pub notes: Option<String>,
    /// 所属：任务的项目或领域、分组标题的项目、项目的领域。
    pub parent_id: Option<String>,
    pub is_inbox: Option<bool>,
    pub start: Option<FindStart>,
    /// 开始日等于这一天（`YYYY-MM-DD`）。
    pub start_date: Option<String>,
    /// 今晚（开始日是今天且标了今晚）。
    pub evening: Option<bool>,
    pub reminder_date: Option<ReminderRange>,
    /// 截止日等于这一天。
    pub deadline: Option<String>,
    /// 直接打上的标签。
    pub tag: Option<String>,
    /// 直接打上的或从领域、项目继承的标签（Things 的 All Matching Tags）。
    pub all_matching_tags: Option<String>,
    pub status: Option<ItemStatus>,
    pub completion_date: Option<StampRange>,
    pub is_logged: Option<bool>,
    pub creation_date: Option<StampRange>,
    pub modification_date: Option<StampRange>,
    pub id: Option<String>,
    pub sort: Option<FindSort>,
    pub limit: usize,
}

impl Default for FindQuery {
    fn default() -> Self {
        FindQuery {
            kind: None,
            title: None,
            notes: None,
            parent_id: None,
            is_inbox: None,
            start: None,
            start_date: None,
            evening: None,
            reminder_date: None,
            deadline: None,
            tag: None,
            all_matching_tags: None,
            status: None,
            completion_date: None,
            is_logged: None,
            creation_date: None,
            modification_date: None,
            id: None,
            sort: None,
            limit: FIND_LIMIT,
        }
    }
}

/// 一行候选：筛选和排序要用的字段，任务、分组标题、领域凑成同一个形状。
struct Candidate {
    id: String,
    kind: FindKind,
    title: String,
    notes: String,
    parent_id: Option<String>,
    is_inbox: bool,
    start: Option<FindStart>,
    start_date: Option<String>,
    /// 今晚这一组只在当天成立。
    evening_today: bool,
    /// 本地墙上时间 `YYYY-MM-DDTHH:MM`。
    reminder: Option<String>,
    deadline: Option<String>,
    tags: Vec<String>,
    all_tags: Vec<String>,
    status: ItemStatus,
    logged: bool,
    created: i64,
    updated: i64,
    closed: Option<i64>,
    /// 手动排序值：不指定排序时按它，指定了排序时用它定同值的先后。
    order: f64,
}

impl Candidate {
    fn keeps(&self, q: &FindQuery, title: Option<&str>, notes: Option<&str>) -> bool {
        if let Some(kind) = q.kind {
            if self.kind != kind {
                return false;
            }
        }
        if let Some(needle) = title {
            if !normalize_for_search(&self.title).contains(needle) {
                return false;
            }
        }
        if let Some(needle) = notes {
            if !normalize_for_search(&self.notes).contains(needle) {
                return false;
            }
        }
        if let Some(parent) = &q.parent_id {
            if self.parent_id.as_deref() != Some(parent.as_str()) {
                return false;
            }
        }
        if let Some(inbox) = q.is_inbox {
            if self.is_inbox != inbox {
                return false;
            }
        }
        if let Some(start) = q.start {
            if self.start != Some(start) {
                return false;
            }
        }
        if let Some(day) = &q.start_date {
            if self.start_date.as_deref() != Some(day.as_str()) {
                return false;
            }
        }
        if let Some(evening) = q.evening {
            if self.evening_today != evening {
                return false;
            }
        }
        if let Some(range) = &q.reminder_date {
            if !range.holds(self.reminder.as_deref()) {
                return false;
            }
        }
        if let Some(day) = &q.deadline {
            if self.deadline.as_deref() != Some(day.as_str()) {
                return false;
            }
        }
        if let Some(tag) = &q.tag {
            if !self.tags.contains(tag) {
                return false;
            }
        }
        if let Some(tag) = &q.all_matching_tags {
            if !self.all_tags.contains(tag) {
                return false;
            }
        }
        if let Some(status) = q.status {
            if self.status != status {
                return false;
            }
        }
        if let Some(range) = &q.completion_date {
            if !range.holds(self.closed) {
                return false;
            }
        }
        if let Some(logged) = q.is_logged {
            if self.logged != logged {
                return false;
            }
        }
        if let Some(range) = &q.creation_date {
            if !range.holds(Some(self.created)) {
                return false;
            }
        }
        if let Some(range) = &q.modification_date {
            if !range.holds(Some(self.updated)) {
                return false;
            }
        }
        if let Some(id) = &q.id {
            if &self.id != id {
                return false;
            }
        }
        true
    }
}

pub(crate) fn find(
    conn: &Connection,
    query: &FindQuery,
    today: Day,
) -> Result<Vec<String>, CoreError> {
    let mut rows = items(conn, today)?;
    rows.extend(headings(conn)?);
    rows.extend(areas(conn)?);
    let needle = |text: &Option<String>| {
        text.as_deref()
            .map(normalize_for_search)
            .filter(|s| !s.trim().is_empty())
    };
    let title = needle(&query.title);
    let notes = needle(&query.notes);
    rows.retain(|row| row.keeps(query, title.as_deref(), notes.as_deref()));
    match query.sort {
        None => rows.sort_by(tie),
        Some(FindSort::Random) => shuffle(&mut rows),
        Some(sort) => rows.sort_by(|a, b| compare(sort, a, b)),
    }
    rows.truncate(query.limit.min(FIND_LIMIT));
    Ok(rows.into_iter().map(|row| row.id).collect())
}

/// 不指定排序时的顺序：库里的手动排序值（`sort_order`）。分组标题跟着所在项目的位置，
/// 排在组里的项前面；领域在最后。同值的用 ID 定序，所以结果稳定。
fn tie(a: &Candidate, b: &Candidate) -> std::cmp::Ordering {
    a.order.total_cmp(&b.order).then_with(|| a.id.cmp(&b.id))
}

/// 升序，没有值的排在最后（Things 只给排序方式，不给方向）。
fn ranked<T: Ord>(a: Option<T>, b: Option<T>) -> std::cmp::Ordering {
    match (a, b) {
        (Some(a), Some(b)) => a.cmp(&b),
        (Some(_), None) => std::cmp::Ordering::Less,
        (None, Some(_)) => std::cmp::Ordering::Greater,
        (None, None) => std::cmp::Ordering::Equal,
    }
}

fn compare(sort: FindSort, a: &Candidate, b: &Candidate) -> std::cmp::Ordering {
    let by = match sort {
        FindSort::Title => normalize_for_search(&a.title).cmp(&normalize_for_search(&b.title)),
        FindSort::Start => ranked(a.start_date.as_deref(), b.start_date.as_deref()),
        FindSort::Reminder => ranked(a.reminder.as_deref(), b.reminder.as_deref()),
        FindSort::Deadline => ranked(a.deadline.as_deref(), b.deadline.as_deref()),
        FindSort::Completion => ranked(a.closed, b.closed),
        FindSort::Creation => a.created.cmp(&b.created),
        FindSort::Modification => a.updated.cmp(&b.updated),
        FindSort::Random => std::cmp::Ordering::Equal,
    };
    by.then_with(|| tie(a, b))
}

/// By Random：xorshift64* 的 Fisher–Yates，种子取当前毫秒。不引入随机数依赖。
fn shuffle(rows: &mut [Candidate]) {
    let mut state = (now_ms() as u64) | 1;
    let mut next = move || {
        state ^= state >> 12;
        state ^= state << 25;
        state ^= state >> 27;
        state.wrapping_mul(0x2545_F491_4F6C_DD1D)
    };
    for i in (1..rows.len()).rev() {
        let j = (next() % (i as u64 + 1)) as usize;
        rows.swap(i, j);
    }
}

/// 任务、笔记、项目：完整行（标签和继承的标签由 `views` 补齐），时间戳另取一次。
fn items(conn: &Connection, today: Day) -> Result<Vec<Candidate>, CoreError> {
    let mut stamps: HashMap<String, (i64, i64, Option<i64>)> = HashMap::new();
    let mut stmt = conn.prepare_cached(
        "SELECT id, created_at, updated_at, closed_at FROM items WHERE deleted_at IS NULL",
    )?;
    for row in stmt.query_map([], |r| {
        Ok((r.get::<_, String>(0)?, (r.get(1)?, r.get(2)?, r.get(3)?)))
    })? {
        let (id, at) = row?;
        stamps.insert(id, at);
    }
    let day = today.to_string();
    let mut out: Vec<Candidate> = Vec::new();
    for loaded in views::all_rows(conn, today)? {
        let order = loaded.sort_order;
        let row = loaded.row;
        let (start, start_date, evening_today) = match &row.when {
            When::Inbox => (None, None, false),
            When::Anytime => (Some(FindStart::Anytime), None, false),
            When::Someday => (Some(FindStart::Someday), None, false),
            When::On { date, evening } => (
                Some(FindStart::OnDate),
                Some(date.clone()),
                *evening && date == &day,
            ),
        };
        let reminder = match (&start_date, &row.reminder_time) {
            (Some(day), Some(time)) => Some(format!("{day}T{time}")),
            _ => None,
        };
        let Some((created, updated, closed)) = stamps.get(&row.id).copied() else {
            continue;
        };
        let mut all_tags = row.tag_ids.clone();
        all_tags.extend(row.inherited_tag_ids.iter().cloned());
        out.push(Candidate {
            kind: if row.kind == ItemKind::Project {
                FindKind::Project
            } else {
                FindKind::Todo
            },
            parent_id: row.project_id.clone().or(row.area_id.clone()),
            is_inbox: row.when == When::Inbox,
            start,
            start_date,
            evening_today,
            reminder,
            deadline: row.deadline.clone(),
            tags: row.tag_ids.clone(),
            all_tags,
            status: row.status,
            logged: row.logged,
            created,
            updated,
            closed,
            id: row.id,
            title: row.title,
            notes: row.notes,
            order,
        });
    }
    Ok(out)
}

/// 分组标题：已归档的算已完成、已入日志（和 `ErrandItem` 的映射一致），归档时间就是完成时间。
fn headings(conn: &Connection) -> Result<Vec<Candidate>, CoreError> {
    let mut stmt = conn.prepare_cached(
        "SELECT h.id, h.project_id, h.title, h.archived_at, h.created_at, h.updated_at,
                p.sort_order + h.sort_order / 1000.0
         FROM headings h JOIN items p ON p.id = h.project_id
         WHERE h.deleted_at IS NULL ORDER BY p.sort_order, h.sort_order, h.id",
    )?;
    let rows = stmt.query_map([], |r| {
        let archived: Option<i64> = r.get(3)?;
        Ok(Candidate {
            id: r.get(0)?,
            kind: FindKind::Heading,
            title: r.get(2)?,
            notes: String::new(),
            parent_id: Some(r.get(1)?),
            is_inbox: false,
            start: None,
            start_date: None,
            evening_today: false,
            reminder: None,
            deadline: None,
            tags: Vec::new(),
            all_tags: Vec::new(),
            status: if archived.is_some() {
                ItemStatus::Completed
            } else {
                ItemStatus::Open
            },
            logged: archived.is_some(),
            created: r.get(4)?,
            updated: r.get(5)?,
            closed: archived,
            order: r.get(6)?,
        })
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}

/// 领域：没有排期、没有完成状态；标签是它自己打的（K4）。
fn areas(conn: &Connection) -> Result<Vec<Candidate>, CoreError> {
    let mut tags: HashMap<String, Vec<String>> = HashMap::new();
    let mut stmt =
        conn.prepare_cached("SELECT area_id, tag_id FROM area_tags WHERE deleted_at IS NULL")?;
    for row in stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))? {
        let (area, tag) = row?;
        tags.entry(area).or_default().push(tag);
    }
    let mut stmt = conn.prepare_cached(
        "SELECT id, title, created_at, updated_at FROM areas WHERE deleted_at IS NULL
         ORDER BY sort_order, id",
    )?;
    let rows = stmt.query_map([], |r| {
        let id: String = r.get(0)?;
        let mine = tags.get(&id).cloned().unwrap_or_default();
        Ok(Candidate {
            kind: FindKind::Area,
            title: r.get(1)?,
            notes: String::new(),
            parent_id: None,
            is_inbox: false,
            start: None,
            start_date: None,
            evening_today: false,
            reminder: None,
            deadline: None,
            all_tags: mine.clone(),
            tags: mine,
            status: ItemStatus::Open,
            logged: false,
            created: r.get(2)?,
            updated: r.get(3)?,
            closed: None,
            id,
            // 领域排在任务和分组标题之后：手动顺序里它们在最后一段。
            order: f64::MAX,
        })
    })?;
    Ok(rows.collect::<Result<_, _>>()?)
}
