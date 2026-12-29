//! 视图推导（requirements.md §2.2、design.md §4.1）：列表是查询，不保存成员关系。
//!
//! 每个任务的列表成员由 `membership` 一个纯函数决定；视图查询、侧边栏计数和变更通知里的
//! 受影响视图都用它，三处不会各算各的。

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};
use std::rc::Rc;

use rusqlite::{params, Connection, OptionalExtension};

use crate::date::Day;
use crate::domain::{
    AreaRow, ContainerKind, ItemInfo, ItemKind, ItemRow, ItemStatus, ListKey, OrderList,
    ProjectRow, Section, SectionKind, Sidebar, ViewKey, ViewResult, When,
};
use crate::{CoreError, DerivedView, View};

#[cfg(test)]
mod equivalence;
#[cfg(test)]
mod legacy;

/// 旧路径（`legacy`）开着时，入口直接交给它：等价测试用同一个库对照两条路径。
macro_rules! legacy {
    ($f:ident($($arg:expr),*)) => {
        #[cfg(test)]
        if legacy::on() {
            return legacy::$f($($arg),*);
        }
    };
}

#[cfg(test)]
thread_local! {
    static FULL_ROWS: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
    static ROWS_READ: std::cell::Cell<usize> = const { std::cell::Cell::new(0) };
}

/// 测试里数这个线程读了多少完整行（带标签、清单计数的那种）。
#[cfg(test)]
fn reset_full_rows() {
    FULL_ROWS.with(|c| c.set(0));
}

#[cfg(test)]
fn full_rows() -> usize {
    FULL_ROWS.with(|c| c.get())
}

/// 测试里数这个线程从库里解码了多少行（完整的和瘦的，含候选里后来被筛掉的）。
#[cfg(test)]
fn reset_rows_read() {
    ROWS_READ.with(|c| c.set(0));
}

#[cfg(test)]
fn rows_read() -> usize {
    ROWS_READ.with(|c| c.get())
}

/// 计划视图逐日分组的天数（T06）：之后按月。
pub(crate) const UPCOMING_DAYS: i64 = 7;
/// 预测重复期次的窗口：到当前月份之后这么多个月的月末（repeat.rs `window_end`）。
/// 计划视图本身只显示有任务的日子和月份（G2，Things 一样），没有空分组。
pub(crate) const FORECAST_MONTHS_AHEAD: usize = 2;

/// 父项目：推导成员所需的事实，和子行上要显示、继承的（名字、所在领域）。同一项目的子行共用一份。
#[derive(Debug)]
struct Parent {
    open: bool,
    gone: bool,
    bucket: String,
    start_date: Option<Day>,
    /// 父项目是重复模板：子项属于模板子树，不进活动列表。
    template: bool,
    title: String,
    /// 父项目所在的领域：继承的标签（K4）用。
    area_id: Option<String>,
}

/// 一行所在的系统视图的集合，按侧边栏顺序遍历。每读一行都要算，所以不用 `Vec`（N32）。
#[derive(Debug, Clone, Copy, PartialEq, Eq, Default)]
struct Views(u8);

impl Views {
    fn of(v: View) -> Self {
        Views(1 << v as u8)
    }

    fn push(&mut self, v: View) {
        self.0 |= Self::of(v).0;
    }

    fn remove(&mut self, v: View) {
        self.0 &= !Self::of(v).0;
    }

    fn contains(self, v: View) -> bool {
        self.0 & Self::of(v).0 != 0
    }

    fn is_empty(self) -> bool {
        self.0 == 0
    }

    fn iter(self) -> impl Iterator<Item = View> {
        View::ALL.into_iter().filter(move |v| self.contains(*v))
    }
}

/// 一行加上推导所需的全部事实。
#[derive(Debug, Clone)]
pub(crate) struct Loaded {
    pub(crate) row: ItemRow,
    project: bool,
    /// 注（N31）：从不算作任务。
    note: bool,
    /// 注所在的分组已归档。任务归档分组时都关闭了，注没有完成状态，要单独看这一条。
    heading_archived: bool,
    deleted: bool,
    template: bool,
    start_date: Option<Day>,
    evening: bool,
    deadline: Option<Day>,
    closed_day: Option<Day>,
    parent: Option<Rc<Parent>>,
    pub(crate) sort_order: f64,
    pub(crate) today_order: Option<f64>,
    closed_at: Option<i64>,
    trashed_at: Option<i64>,
    log_mode: Option<String>,
}

impl Loaded {
    pub(crate) fn deleted(&self) -> bool {
        self.deleted
    }

    pub(crate) fn project(&self) -> bool {
        self.project
    }

    pub(crate) fn note(&self) -> bool {
        self.note
    }

    /// 随分组归档、随项目关闭收起来的注：不在活动列表里，只在那个分组、项目里看得到。
    fn put_away(&self) -> bool {
        self.note && (self.heading_archived || self.parent.as_ref().is_some_and(|p| !p.open))
    }

    pub(crate) fn template(&self) -> bool {
        self.template
    }

    pub(crate) fn start_day(&self) -> Option<Day> {
        self.start_date
    }

    pub(crate) fn deadline_day(&self) -> Option<Day> {
        self.deadline
    }

    pub(crate) fn closed(&self) -> Option<Day> {
        self.closed_day
    }

    pub(crate) fn log_mode(&self) -> Option<crate::LogMode> {
        self.log_mode.as_deref().and_then(crate::LogMode::parse)
    }

    /// 关闭未归档的项冻结在关闭日（§2.3：按关闭日计算原日期列表）。
    fn day(&self, today: Day) -> Day {
        self.closed_day.unwrap_or(today)
    }

    fn dormant(bucket: &str, start: Option<Day>, d: Day) -> bool {
        bucket == "someday" || start.is_some_and(|s| s > d)
    }

    /// 系统视图成员。优先级：墓碑 → 垃圾箱 → 已归档 → 决策表。
    fn system_views(&self, today: Day) -> Views {
        let r = &self.row;
        if self.deleted || self.template {
            return Views::default();
        }
        if self.parent.as_ref().is_some_and(|p| p.template) {
            return Views::default();
        }
        if r.trashed {
            return Views::of(View::Trash);
        }
        // 项目在垃圾箱或已永久删除：子项随项目出现在垃圾箱，不单独成行。
        if self.parent.as_ref().is_some_and(|p| p.gone) {
            return Views::default();
        }
        if r.logged {
            return Views::of(View::Logbook);
        }
        // 已关闭的项目不再贡献活动子项。
        if self.heading_archived || self.parent.as_ref().is_some_and(|p| !p.open) {
            return Views::default();
        }
        let d = self.day(today);
        let due = self.deadline.is_some_and(|x| x <= d);
        let mut views = Views::default();
        let mut push = |v: View| views.push(v);
        match &r.when {
            When::Inbox => {
                push(View::Inbox);
                // 收件箱项可以带截止日（Things）：到期进今天，未到期同时出现在计划里，像随时的行一样。
                if due {
                    push(View::Today);
                } else if self.deadline.is_some() {
                    push(View::Upcoming);
                }
            }
            When::Anytime => {
                if due {
                    push(View::Today);
                }
                push(View::Anytime);
                if !due && self.deadline.is_some() {
                    push(View::Upcoming);
                }
            }
            When::On { .. } => {
                let start = self.start_date.expect("dated item has a start date");
                if start <= d {
                    push(View::Today);
                    push(View::Anytime);
                } else if due {
                    // 到期优先，临时覆盖休眠；保留原 When，移除截止日后恢复。
                    push(View::Today);
                } else {
                    push(View::Upcoming);
                }
            }
            When::Someday => push(if due { View::Today } else { View::Someday }),
        }
        // 休眠项目里没有独立排期的子项跟着休眠，只保留自己到期带来的今天。
        let parent_dormant = self
            .parent
            .as_ref()
            .is_some_and(|p| Self::dormant(&p.bucket, p.start_date, d));
        if parent_dormant && matches!(r.when, When::Anytime | When::Inbox) {
            views.remove(View::Anytime);
            views.remove(View::Upcoming);
        }
        views
    }

    /// 所在的领域、项目、分组标题列表：已归档和回收的项不在容器的活动列表里。
    /// 模板留在所属容器里（显示为模板行，可在那里编辑），不进系统视图。
    fn listed(&self) -> bool {
        let r = &self.row;
        !(self.deleted || r.trashed || r.logged || self.parent.as_ref().is_some_and(|p| p.gone))
    }

    fn lists(&self) -> Vec<ListKey> {
        let r = &self.row;
        if !self.listed() {
            return Vec::new();
        }
        let mut lists = Vec::new();
        if let Some(a) = &r.area_id {
            lists.push(ListKey::Area(a.clone()));
        }
        if let Some(p) = &r.project_id {
            lists.push(ListKey::Project(p.clone()));
        }
        if let Some(h) = &r.heading_id {
            lists.push(ListKey::Heading(h.clone()));
        }
        lists
    }

    pub(crate) fn membership(&self, today: Day) -> Vec<ViewKey> {
        let mut keys: Vec<ViewKey> = self
            .system_views(today)
            .iter()
            .map(ViewKey::System)
            .collect();
        keys.extend(self.lists().into_iter().map(ViewKey::List));
        keys
    }

    /// `membership` 里有没有 `key`，不建列表：读一个视图时每个候选行问一次。
    fn is_in(&self, key: &ViewKey, today: Day) -> bool {
        let r = &self.row;
        match key {
            ViewKey::System(v) => self.system_views(today).contains(*v),
            ViewKey::List(ListKey::Area(a)) => self.listed() && r.area_id.as_ref() == Some(a),
            ViewKey::List(ListKey::Project(p)) => self.listed() && r.project_id.as_ref() == Some(p),
            ViewKey::List(ListKey::Heading(h)) => self.listed() && r.heading_id.as_ref() == Some(h),
        }
    }

    /// 所在的领域：直接的，或父项目所在的。
    fn area(&self) -> Option<&str> {
        let parent = || self.parent.as_ref().and_then(|p| p.area_id.as_deref());
        self.row.area_id.as_deref().or_else(parent)
    }

    fn finish(&mut self, today: Day) {
        let d = self.day(today);
        self.row.in_today = self.system_views(today).contains(View::Today);
        self.row.overdue = self.deadline.is_some_and(|x| x < d);
    }

    fn is_evening_today(&self, today: Day) -> bool {
        self.evening && self.start_date == Some(today)
    }

    /// 在 `day` 这一天的页里（N34）：计划视图把它归到这一天。
    pub(crate) fn is_on(&self, day: Day, today: Day) -> bool {
        self.system_views(today).contains(View::Upcoming) && self.upcoming_day() == day
    }

    /// 计划视图里归到哪天：开始日优先；只有截止日的随时项按截止日（§4.1）。
    fn upcoming_day(&self) -> Day {
        match self.row.when {
            When::On { .. } => self.start_date.expect("dated"),
            _ => self.deadline.expect("upcoming anytime item has a deadline"),
        }
    }
}

/// 不在侧边栏里的内置列表（前往菜单、快速查找、链接、窗口恢复都认这几个键）；某一天的页另有 `day:` 键。
pub(crate) fn is_special_list(key: &str) -> bool {
    matches!(
        key,
        "tomorrow" | "deadlines" | "repeating" | "all_projects" | "logged_projects" | "notes"
    )
}

/// 一个日子打开哪个视图（N34）：今天、明天有自己的列表，再往后是那一天的页；过去的日子没有。
pub(crate) fn day_view(day: Day, today: Day) -> Option<String> {
    match day {
        d if d < today => None,
        d if d == today => Some(View::Today.as_str().into()),
        d if d == today.add_days(1) => Some("tomorrow".into()),
        d => Some(format!("day:{d}")),
    }
}

/// 视图在通知与侧边栏里的固定顺序。
pub(crate) fn view_rank(v: View) -> usize {
    View::ALL.iter().position(|x| *x == v).unwrap_or(usize::MAX)
}

pub(crate) fn parse_day(s: &str) -> Result<Day, CoreError> {
    Day::parse(s).ok_or_else(|| CoreError::Invalid {
        reason: format!("`{s}` is not a calendar day (YYYY-MM-DD)"),
    })
}

/// 一行的列。标签、清单计数、项目进度、继承的标签不在这里：先按视图缩小候选、按成员规则筛完，
/// 再由 `enrich` 每种一次批量查询合到行上（N11）。父项目也不连：几千行只属于几十个项目，
/// `read_rows` 每个项目读一次（N32）。
const SELECT: &str = "
SELECT i.id, i.kind, i.title, i.notes, i.status, i.start_bucket, i.start_date, i.evening,
       i.reminder_time, i.deadline, i.area_id, i.project_id, i.heading_id, i.closed_day,
       i.logged_at IS NOT NULL, i.trashed_at, i.deleted_at IS NOT NULL, i.is_template,
       i.sort_order, i.today_order, i.closed_at, i.version, i.log_mode,
       i.repeat_rule_id, i.occurrence_date,
       CASE WHEN i.repeat_rule_id IS NOT NULL THEN
         (SELECT r.template_item_id FROM repeat_rules AS r WHERE r.id = i.repeat_rule_id) END,
       CASE WHEN i.is_template = 1 THEN (SELECT r.id FROM repeat_rules AS r
         WHERE r.template_item_id = i.id AND r.state != 'stopped' AND r.deleted_at IS NULL) END,
       i.kind = 'note' AND EXISTS(SELECT 1 FROM headings AS h
         WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL)
FROM items AS i";

/// 只为推导成员和顺序（侧边栏、命令前后的成员、手动排序）：同样的列位置，备注、提醒、重复这些换成空值。
/// 读出来的行不交给界面。
const SLIM: &str = "
SELECT i.id, i.kind, i.title, '', i.status, i.start_bucket, i.start_date, i.evening,
       NULL, i.deadline, i.area_id, i.project_id, i.heading_id, i.closed_day,
       i.logged_at IS NOT NULL, i.trashed_at, i.deleted_at IS NOT NULL, i.is_template,
       i.sort_order, i.today_order, i.closed_at, 0, NULL, NULL, NULL, NULL, NULL,
       i.kind = 'note' AND EXISTS(SELECT 1 FROM headings AS h
         WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL)
FROM items AS i";

/// 一列文本，借用 SQLite 的缓冲区：只比较、不留下的值不必建 String。
fn text<'r>(r: &'r rusqlite::Row<'_>, column: usize) -> rusqlite::Result<&'r str> {
    Ok(r.get_ref(column)?.as_str()?)
}

/// 一行；父项目由 `read_rows` 补，所属的名字、标签和计数由 `enrich` 补。
fn read(r: &rusqlite::Row<'_>) -> rusqlite::Result<Loaded> {
    #[cfg(test)]
    ROWS_READ.with(|c| c.set(c.get() + 1));
    let day = |s: &Option<String>| s.as_deref().and_then(Day::parse);
    let start: Option<String> = r.get(6)?;
    let start_date = day(&start);
    let evening: bool = r.get(7)?;
    let when = match text(r, 5)? {
        "inbox" => When::Inbox,
        "someday" => When::Someday,
        "dated" => When::On {
            date: start.unwrap_or_default(),
            evening,
        },
        _ => When::Anytime,
    };
    let deadline: Option<String> = r.get(9)?;
    let closed_day: Option<String> = r.get(13)?;
    let trashed_at: Option<i64> = r.get(15)?;
    let kind = ItemKind::parse(&r.get::<_, String>(1)?);
    let id: String = r.get(0)?;
    let repeat = crate::repeat::info(&id, r.get(26)?, r.get(23)?, r.get(24)?, r.get(25)?);
    Ok(Loaded {
        project: kind == ItemKind::Project,
        note: kind == ItemKind::Note,
        heading_archived: r.get(27)?,
        deleted: r.get(16)?,
        template: r.get(17)?,
        start_date,
        evening,
        deadline: day(&deadline),
        closed_day: day(&closed_day),
        parent: None,
        sort_order: r.get(18)?,
        today_order: r.get(19)?,
        closed_at: r.get(20)?,
        trashed_at,
        log_mode: r.get(22)?,
        row: ItemRow {
            id,
            kind,
            title: r.get(2)?,
            notes: r.get(3)?,
            status: ItemStatus::parse(text(r, 4)?),
            when,
            deadline,
            reminder_time: r.get(8)?,
            area_id: r.get(10)?,
            project_id: r.get(11)?,
            heading_id: r.get(12)?,
            container_title: None,
            closed_day,
            logged: r.get(14)?,
            trashed: trashed_at.is_some(),
            in_today: false,
            overdue: false,
            version: r.get(21)?,
            repeat,
            tag_ids: Vec::new(),
            inherited_tag_ids: Vec::new(),
            checklist_total: 0,
            checklist_done: 0,
            project_open: 0,
            project_completed: 0,
        },
    })
}

/// 满足 `filter` 的行（`?1` 是 `arg`）里 `keep` 的，`columns` 是 `SELECT` 或 `SLIM`；带父项目，没有标签和计数。
/// `filter` 只负责先缩小候选，成员由 `keep`（成员规则）判定。一趟读完：几千行不来回搬。
fn read_rows(
    conn: &Connection,
    columns: &str,
    filter: &str,
    arg: &str,
    keep: impl Fn(&Loaded) -> bool,
) -> Result<Vec<Loaded>, CoreError> {
    let mut stmt = conn.prepare_cached(&format!("{columns} WHERE {filter}"))?;
    let mut rows = if stmt.parameter_count() == 0 {
        stmt.query([])?
    } else {
        stmt.query([arg])?
    };
    let mut parent_stmt = conn.prepare_cached(PARENT)?;
    let mut parents: HashMap<String, Option<Rc<Parent>>> = HashMap::new();
    let mut out = Vec::new();
    while let Some(r) = rows.next()? {
        let mut l = read(r)?;
        if let Some(id) = &l.row.project_id {
            if !parents.contains_key(id) {
                let parent = parent_stmt.query_row([id], read_parent).optional()?;
                parents.insert(id.clone(), parent.map(Rc::new));
            }
            l.parent = parents[id].clone();
        }
        if keep(&l) {
            out.push(l);
        }
    }
    Ok(out)
}

const PARENT: &str = "
SELECT status = 'open', trashed_at IS NOT NULL OR deleted_at IS NOT NULL, start_bucket, start_date,
       is_template, title, area_id
FROM items WHERE id = ?1";

fn read_parent(r: &rusqlite::Row<'_>) -> rusqlite::Result<Parent> {
    let start: Option<String> = r.get(3)?;
    Ok(Parent {
        open: r.get(0)?,
        gone: r.get(1)?,
        bucket: r.get(2)?,
        start_date: start.as_deref().and_then(Day::parse),
        template: r.get(4)?,
        title: r.get(5)?,
        area_id: r.get(6)?,
    })
}

/// 界面要的完整行（`read_rows`），补上所属的名字、标签和计数。
fn select(
    conn: &Connection,
    filter: &str,
    arg: &str,
    today: Day,
    keep: impl Fn(&Loaded) -> bool,
) -> Result<Vec<Loaded>, CoreError> {
    let mut rows = read_rows(conn, SELECT, filter, arg, keep)?;
    for l in &mut rows {
        l.finish(today);
    }
    enrich(conn, &mut rows)?;
    Ok(rows)
}

/// 库里所有没有打墓碑的行（N43 的 Find Items）：完整行，带标签、继承的标签和计数。
/// 含垃圾箱里的、已入日志的、重复模板——Find 的范围就是整个库。
pub(crate) fn all_rows(conn: &Connection, today: Day) -> Result<Vec<Loaded>, CoreError> {
    select(conn, "i.deleted_at IS NULL", "", today, |_| true)
}

/// 推导成员用的瘦行（`SLIM`）：没有标签和计数，`?1` 是 `arg`。
fn slim(conn: &Connection, filter: &str, arg: &str) -> Result<Vec<Loaded>, CoreError> {
    read_rows(conn, SLIM, filter, arg, |_| true)
}

/// 活着的标签，按标签窗口的顺序。行上的标签、继承的标签都按它排。
fn tags_in_order(conn: &Connection) -> Result<Vec<String>, CoreError> {
    let mut stmt = conn.prepare_cached(
        "SELECT t.id FROM tags t LEFT JOIN tags tp ON tp.id = t.parent_id
         WHERE t.deleted_at IS NULL
         ORDER BY COALESCE(tp.sort_order, t.sort_order), t.parent_id IS NOT NULL, t.sort_order, t.id",
    )?;
    let ids = stmt.query_map([], |r| r.get(0))?;
    Ok(ids.collect::<Result<_, _>>()?)
}

/// 批量补数据时，键超过这么多就整表扫一遍、在 Rust 里按键挑，不再用 `IN (json_each(…))`：
/// 1 万条的库上整表一遍不到 1 ms，几千个键的 JSON 列表反而要好几 ms（N11 报告）。
/// 测试里取 8：等价测试的小库也走到整表那条路。
const BIG: usize = if cfg!(test) { 8 } else { 500 };

/// `column` 限定在 `keys` 里的条件（`?1`）和参数；键多时恒真（整表），调用方按键过滤结果。
fn keyed(column: &str, keys: &[&str]) -> (String, String) {
    if keys.len() > BIG {
        ("?1 IS NOT NULL".into(), String::new())
    } else {
        (
            format!("{column} IN (SELECT value FROM json_each(?1))"),
            serde_json_array(keys),
        )
    }
}

/// `table` 里这些键的标签，换成标签窗口里的位置（`rank`），从小到大；已删除的标签和关系不算。
/// 整表扫时会多出别的键：调用方只按自己的键取，多的不碍事。
fn tags_of(
    conn: &Connection,
    table: &str,
    column: &str,
    keys: &[&str],
    rank: &HashMap<&str, usize>,
) -> Result<HashMap<String, Vec<usize>>, CoreError> {
    let mut out: HashMap<String, Vec<usize>> = HashMap::new();
    if keys.is_empty() || rank.is_empty() {
        return Ok(out);
    }
    let (within, arg) = keyed(column, keys);
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT {column}, tag_id FROM {table} WHERE deleted_at IS NULL AND {within}"
    ))?;
    let mut rows = stmt.query([arg])?;
    while let Some(r) = rows.next()? {
        if let Some(n) = rank.get(text(r, 1)?) {
            out.entry(r.get(0)?).or_default().push(*n);
        }
    }
    out.values_mut().for_each(|tags| tags.sort_unstable());
    Ok(out)
}

/// 补上所属的名字、行的标签、继承的标签、清单计数和项目进度：每种一次按 ID 批量的查询，在 Rust 里合。
/// 已删除的标签、关系、清单项不算；项目进度不含回收的、模板。
fn enrich(conn: &Connection, rows: &mut [Loaded]) -> Result<(), CoreError> {
    #[cfg(test)]
    FULL_ROWS.with(|c| c.set(c.get() + rows.len()));
    if rows.is_empty() {
        return Ok(());
    }
    add_container_titles(conn, rows)?;
    add_tags(conn, rows)?;
    let ids: Vec<&str> = rows.iter().map(|l| l.row.id.as_str()).collect();
    let checklist = checklist_counts(conn, &ids)?;
    let projects: Vec<&str> = rows
        .iter()
        .filter(|l| l.project)
        .map(|l| l.row.id.as_str())
        .collect();
    let progress = project_progress(conn, &projects)?;
    for l in rows.iter_mut() {
        let r = &mut l.row;
        if let Some((total, done)) = checklist.get(&r.id) {
            r.checklist_total = *total;
            r.checklist_done = *done;
        }
        if l.project {
            let (open, completed) = progress.get(&r.id).copied().unwrap_or_default();
            r.project_open = open;
            r.project_completed = completed;
        }
    }
    Ok(())
}

/// 行尾的所属名字：父项目的，或直接所在的领域的。
fn add_container_titles(conn: &Connection, rows: &mut [Loaded]) -> Result<(), CoreError> {
    let mut areas: HashMap<String, String> = HashMap::new();
    if rows.iter().any(|l| l.row.area_id.is_some()) {
        areas = conn
            .prepare_cached("SELECT id, title FROM areas")?
            .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<Result<_, _>>()?;
    }
    for l in rows.iter_mut() {
        l.row.container_title = match (&l.parent, &l.row.area_id) {
            (Some(p), _) => Some(p.title.clone()),
            (None, Some(a)) => areas.get(a).cloned(),
            (None, None) => None,
        };
    }
    Ok(())
}

/// 清单计数：项 → (全部, 已勾选)。在 Rust 里累加：整表时 SQL 的 GROUP BY 要按 `item_id` 的索引逐行回表，
/// 采样里占「随时」的两成（N32 报告）；顺着表读不用回表。
fn checklist_counts(
    conn: &Connection,
    ids: &[&str],
) -> Result<HashMap<String, (usize, usize)>, CoreError> {
    let (within, arg) = keyed("item_id", ids);
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT item_id, done FROM checklist_items WHERE deleted_at IS NULL AND {within}"
    ))?;
    let mut out: HashMap<String, (usize, usize)> = HashMap::new();
    let mut rows = stmt.query([arg])?;
    while let Some(r) = rows.next()? {
        let id = text(r, 0)?;
        let done: bool = r.get(1)?;
        let count = match out.get_mut(id) {
            Some(count) => count,
            None => out.entry(id.to_owned()).or_default(),
        };
        count.0 += 1;
        count.1 += done as usize;
    }
    Ok(out)
}

/// 行上自己的标签和继承的标签（K4：所在领域——直接的，或项目所在的——的标签 + 所在项目的标签，
/// 去掉自己已有的），都按标签窗口的顺序。
fn add_tags(conn: &Connection, rows: &mut [Loaded]) -> Result<(), CoreError> {
    let tags = tags_in_order(conn)?;
    let rank: HashMap<&str, usize> = tags
        .iter()
        .enumerate()
        .map(|(n, t)| (t.as_str(), n))
        .collect();
    // 自己的标签；所在项目的标签也一起取（继承用），项目不一定在这批行里。
    let tagged: Vec<&str> = rows
        .iter()
        .flat_map(|l| std::iter::once(&l.row.id).chain(&l.row.project_id))
        .map(String::as_str)
        .collect();
    let own = tags_of(conn, "item_tags", "item_id", &tagged, &rank)?;
    let areas: BTreeSet<&str> = rows.iter().filter_map(Loaded::area).collect();
    let areas: Vec<&str> = areas.into_iter().collect();
    let of_areas = tags_of(conn, "area_tags", "area_id", &areas, &rank)?;
    if own.is_empty() && of_areas.is_empty() {
        return Ok(());
    }
    let ids = |ranks: &[usize]| ranks.iter().map(|n| tags[*n].clone()).collect();
    for l in rows.iter_mut() {
        let mine = own.get(&l.row.id).map_or(&[][..], Vec::as_slice);
        let mut inherited: Vec<usize> = l
            .area()
            .and_then(|a| of_areas.get(a))
            .into_iter()
            .chain(l.row.project_id.as_ref().and_then(|p| own.get(p)))
            .flatten()
            .filter(|t| !mine.contains(t))
            .copied()
            .collect();
        inherited.sort_unstable();
        inherited.dedup();
        l.row.tag_ids = ids(mine);
        l.row.inherited_tag_ids = ids(&inherited);
    }
    Ok(())
}

/// 项目的进度：项目 → (未完成, 已完成) 的任务数，不含已取消、回收的、模板和注。
fn project_progress(
    conn: &Connection,
    projects: &[&str],
) -> Result<HashMap<String, (usize, usize)>, CoreError> {
    let mut out = HashMap::new();
    if projects.is_empty() {
        return Ok(out);
    }
    let (within, arg) = keyed("project_id", projects);
    let mut stmt = conn.prepare_cached(&format!(
        "SELECT project_id, SUM(status = 'open'), SUM(status = 'completed') FROM items
         WHERE project_id IS NOT NULL AND kind != 'note' AND {within}
           AND trashed_at IS NULL AND deleted_at IS NULL AND is_template = 0
         GROUP BY project_id"
    ))?;
    for r in stmt.query_map([arg], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, i64>(2)?,
        ))
    })? {
        let (id, open, completed) = r?;
        out.insert(id, (open as usize, completed as usize));
    }
    Ok(out)
}

/// 指定的行（含已永久删除的，它们不属于任何视图）。
pub(crate) fn load_ids(
    conn: &Connection,
    ids: &[String],
    today: Day,
) -> Result<Vec<Loaded>, CoreError> {
    legacy!(load_ids(conn, ids, today));
    select(
        conn,
        "i.id IN (SELECT value FROM json_each(?1))",
        &serde_json_array(ids),
        today,
        |_| true,
    )
}

pub(crate) fn load_one(conn: &Connection, id: &str, today: Day) -> Result<Loaded, CoreError> {
    load_ids(conn, &[id.to_owned()], today)?
        .pop()
        .ok_or_else(|| CoreError::NotFound { id: id.to_owned() })
}

/// 显示简介（N26）：这几个时间只有对话框要，不放进每一行（`ItemRow`）。
pub(crate) fn item_info(conn: &Connection, id: &str) -> Result<ItemInfo, CoreError> {
    conn.query_row(
        "SELECT id, kind, title, status, created_at, updated_at, closed_at, logged_at, trashed_at
         FROM items WHERE id = ?1 AND deleted_at IS NULL",
        [id],
        |r| {
            Ok(ItemInfo {
                id: r.get(0)?,
                kind: ItemKind::parse(&r.get::<_, String>(1)?),
                title: r.get(2)?,
                status: ItemStatus::parse(&r.get::<_, String>(3)?),
                created_at: r.get(4)?,
                updated_at: r.get(5)?,
                closed_at: r.get(6)?,
                logged_at: r.get(7)?,
                trashed_at: r.get(8)?,
            })
        },
    )
    .optional()?
    .ok_or_else(|| CoreError::NotFound { id: id.to_owned() })
}

/// ID 的 JSON 数组，给 SQL 的 `json_each`。
pub(crate) fn serde_json_array<S: AsRef<str>>(ids: &[S]) -> String {
    let ids: Vec<&str> = ids.iter().map(AsRef::as_ref).collect();
    serde_json::to_string(&ids).expect("strings always serialize")
}

/// 一组项及其子项（项目改期、关闭或回收会改变子项的列表）此刻所在的视图。
/// 命令前后各取一次，差异就是受影响的视图。不存在的项没有条目。
pub(crate) fn membership_map(
    conn: &Connection,
    ids: &[String],
    today: Day,
) -> Result<HashMap<String, Vec<ViewKey>>, CoreError> {
    legacy!(membership_map(conn, ids, today));
    let mut all: Vec<String> = ids.to_vec();
    let mut stmt = conn.prepare_cached(
        "SELECT id FROM items WHERE project_id IN (SELECT value FROM json_each(?1))",
    )?;
    let children: Vec<String> = stmt
        .query_map([serde_json_array(ids)], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    all.extend(children);
    all.sort();
    all.dedup();
    let mut map = HashMap::new();
    let rows = slim(
        conn,
        "i.id IN (SELECT value FROM json_each(?1))",
        &serde_json_array(&all),
    )?;
    for loaded in rows {
        let mut keys = loaded.membership(today);
        // 项目自己就是一个列表：新建、改名、回收都要刷新它。
        if loaded.project {
            keys.push(ViewKey::List(ListKey::Project(loaded.row.id.clone())));
        }
        map.insert(loaded.row.id.clone(), keys);
    }
    Ok(map)
}

/// 前后任一时刻包含受影响项的视图，按固定顺序；`extra` 是直接改动的领域、项目、分组标题。
pub(crate) fn affected<'a>(
    maps: impl IntoIterator<Item = &'a HashMap<String, Vec<ViewKey>>>,
    extra: &[ListKey],
) -> (Vec<View>, Vec<ListKey>) {
    let mut views = BTreeSet::new();
    let mut lists: BTreeSet<ListKey> = extra.iter().cloned().collect();
    for map in maps {
        for key in map.values().flatten() {
            match key {
                ViewKey::System(v) => {
                    views.insert(view_rank(*v));
                }
                ViewKey::List(l) => {
                    lists.insert(l.clone());
                }
            }
        }
    }
    (
        views.into_iter().map(|n| View::ALL[n]).collect(),
        lists.into_iter().collect(),
    )
}

/// 通知里还要顺带刷新的派生列表（K3）：「重复」「明天」没有自己的视图键，计划视图变动要带上它们；
/// 「所有项目」也没有视图键，项目或领域列表变动要带上它。**分组标题不触发**：它不是「所有项目」里的一行。
///
/// N59：这两条规则原来只长在 Swift 绑定的 `CoreTaskStore.deliver()` 里（C# 绑定拿不到），
/// 逐字搬进核心，两个绑定共用。按 `views`/`lists` 的内容推导，不区分是哪条路径发出的通知。
pub(crate) fn derived(views: &[View], lists: &[ListKey]) -> Vec<DerivedView> {
    let mut out = Vec::new();
    if views.contains(&View::Upcoming) {
        out.push(DerivedView::Repeating);
        out.push(DerivedView::Tomorrow);
    }
    if lists
        .iter()
        .any(|l| matches!(l, ListKey::Project(_) | ListKey::Area(_)))
    {
        out.push(DerivedView::AllProjects);
    }
    out
}

fn plain(rows: Vec<ItemRow>) -> Vec<Section> {
    vec![Section {
        kind: SectionKind::Plain,
        rows,
    }]
}

fn sort_rows(rows: &mut [Loaded]) {
    rows.sort_by(|a, b| {
        a.sort_order
            .total_cmp(&b.sort_order)
            .then_with(|| a.row.id.cmp(&b.row.id))
    });
}

/// 按 `sort_order` 逐行交出来，每行只搬一次：随时的几千行直接排序会把整行来回搬很多遍（N32）。
fn in_order(rows: Vec<Loaded>) -> impl Iterator<Item = Loaded> {
    let mut order: Vec<usize> = (0..rows.len()).collect();
    order.sort_unstable_by(|a, b| {
        let (a, b) = (&rows[*a], &rows[*b]);
        a.sort_order
            .total_cmp(&b.sort_order)
            .then_with(|| a.row.id.cmp(&b.row.id))
    });
    let mut rows: Vec<Option<Loaded>> = rows.into_iter().map(Some).collect();
    order
        .into_iter()
        .map(move |n| rows[n].take().expect("each row once"))
}

/// 项目、领域里以后的项（某天、开始日在以后）排在现在的项后面（L3，文章 4001304：「inactive to-dos take a
/// back seat beneath their active counterparts」）：先开始日在以后的（按开始日），最后某天的；各自保持原顺序。
fn later_last(rows: &mut [Loaded], today: Day) {
    rows.sort_by_key(|l| later_rank(l, today));
}

/// 0 现在的项（含已关闭的），1 开始日在以后的（带开始日），2 某天的。
fn later_rank(l: &Loaded, today: Day) -> (u8, Option<Day>) {
    match (&l.row.when, l.start_date) {
        _ if l.row.status != ItemStatus::Open => (0, None),
        (When::Someday, _) => (2, None),
        (When::On { .. }, Some(d)) if d > today => (1, Some(d)),
        _ => (0, None),
    }
}

/// 领域页（N8，用户的 Things 截图）：现在的项在前（普通组，总在），开始日在以后的在「Upcoming」组（按开始日，
/// 同一天按领域里的顺序），某天的在最后的「Someday」组；没有行的组不要。项目页不这样分（Things 的以后的项
/// 留在各自的分组标题下面，3.15「moving a scheduled to-do to a different heading」）。
fn area_sections(mut rows: Vec<Loaded>, today: Day) -> Vec<Section> {
    later_last(&mut rows, today);
    let (mut now, mut upcoming, mut someday) = (Vec::new(), Vec::new(), Vec::new());
    for l in rows {
        match later_rank(&l, today).0 {
            0 => now.push(l.row),
            1 => upcoming.push(l.row),
            _ => someday.push(l.row),
        }
    }
    let mut sections = plain(now);
    for (kind, rows) in [
        (SectionKind::Upcoming, upcoming),
        (SectionKind::Someday, someday),
    ] {
        if !rows.is_empty() {
            sections.push(Section { kind, rows });
        }
    }
    sections
}

/// 项目里入了日志的任务（L2、L3），最近关闭的在前；回收的、模板子树不算。只有一处规则，两种显示：
/// - 已关闭的项目（L2，project-completed-mac-dark.png）：`query` 把它们列在项目里，打勾显示；
/// - 未关闭的项目（L3，Things 的「Show logged items」）：列表页最后的 `Logged` 组，界面折在开关后面。
///
/// 都不是项目的成员（侧边栏、通知不变）。
pub(crate) fn logged_in_project(
    conn: &Connection,
    project: &str,
    today: Day,
) -> Result<Vec<Loaded>, CoreError> {
    let ids: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM items WHERE project_id = ?1 AND logged_at IS NOT NULL
               AND trashed_at IS NULL AND deleted_at IS NULL AND is_template = 0",
        )?
        .query_map([project], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let mut rows = load_ids(conn, &ids, today)?;
    rows.sort_by(|a, b| {
        b.closed_at
            .cmp(&a.closed_at)
            .then_with(|| b.row.id.cmp(&a.row.id))
    });
    Ok(rows)
}

/// 项目里的全部任务，含已归档的和已归档分组里的，不含垃圾箱里的，按项目页的顺序（N30，拷贝项目）。
pub(crate) fn project_contents(
    conn: &Connection,
    project: &str,
    today: Day,
) -> Result<Vec<ItemRow>, CoreError> {
    legacy!(project_contents(conn, project, today));
    let mut rows = select(
        conn,
        "i.project_id = ?1 AND i.trashed_at IS NULL AND i.deleted_at IS NULL",
        project,
        today,
        |_| true,
    )?;
    sort_rows(&mut rows);
    later_last(&mut rows, today);
    Ok(rows.into_iter().map(|l| l.row).collect())
}

/// 项目是否已关闭（完成或取消）。
pub(crate) fn project_closed(conn: &Connection, project: &str) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT status != 'open' FROM items WHERE id = ?1",
        [project],
        |r| r.get(0),
    )?)
}

/// 今天视图的顺序：独立的 `today_order`，没有的排在后面按容器顺序（T08）。
pub(crate) fn sort_today(rows: &mut [Loaded]) {
    rows.sort_by(|a, b| {
        let key = |l: &Loaded| (l.today_order.is_none(), l.today_order.unwrap_or(0.0));
        let (ka, kb) = (key(a), key(b));
        ka.0.cmp(&kb.0)
            .then(ka.1.total_cmp(&kb.1))
            .then(a.sort_order.total_cmp(&b.sort_order))
            .then_with(|| a.row.id.cmp(&b.row.id))
    });
}

/// 一个视图要显示的行。随时按领域、项目分组，项目由自己的分组标题代表（`grouped`），
/// 项目行不读：它们的进度要数全部子项。
fn members(conn: &Connection, key: &ViewKey, today: Day) -> Result<Vec<Loaded>, CoreError> {
    legacy!(members(conn, key, today));
    let (filter, arg) = candidates(key, today);
    let headed = *key == ViewKey::System(View::Anytime);
    select(conn, &filter, &arg, today, |l| {
        l.is_in(key, today) && !(headed && l.project)
    })
}

/// 一个视图的候选行（N11）：只缩小范围，不判定成员。每条都是 `membership` 的必要条件，
/// 所以不会漏掉成员规则会收进来的行；多出来的由调用方用 `membership` 筛掉。
/// `d` 是行的推导日：已关闭的冻结在关闭日，其余是今天（`Loaded::day`）。
fn candidates(key: &ViewKey, today: Day) -> (String, String) {
    const LIVE: &str = "i.deleted_at IS NULL AND i.is_template = 0";
    const ACTIVE: &str =
        "i.deleted_at IS NULL AND i.is_template = 0 AND i.trashed_at IS NULL AND i.logged_at IS NULL";
    const D: &str = "COALESCE(i.closed_day, ?1)";
    let today = today.to_string();
    let (filter, arg) = match key {
        ViewKey::System(View::Trash) => (format!("{LIVE} AND i.trashed_at IS NOT NULL"), ""),
        ViewKey::System(View::Logbook) => (
            format!("{LIVE} AND i.logged_at IS NOT NULL AND i.trashed_at IS NULL"),
            "",
        ),
        ViewKey::System(View::Inbox) => (format!("{ACTIVE} AND i.start_bucket = 'inbox'"), ""),
        ViewKey::System(View::Someday) => (format!("{ACTIVE} AND i.start_bucket = 'someday'"), ""),
        // 开始日已到，或截止日已到（到期优先，任何 When 都进今天）。
        ViewKey::System(View::Today) => (
            format!(
                "{ACTIVE} AND ((i.start_bucket = 'dated' AND i.start_date <= {D})
                              OR i.deadline <= {D})"
            ),
            today.as_str(),
        ),
        // 开始日在以后，或收件箱、随时的项带截止日。
        ViewKey::System(View::Upcoming) => (
            format!(
                "{ACTIVE} AND ((i.start_bucket = 'dated' AND i.start_date > {D})
                              OR (i.start_bucket IN ('inbox', 'anytime') AND i.deadline IS NOT NULL))"
            ),
            today.as_str(),
        ),
        ViewKey::System(View::Anytime) => (
            format!(
                "{ACTIVE} AND (i.start_bucket = 'anytime'
                              OR (i.start_bucket = 'dated' AND i.start_date <= {D}))"
            ),
            today.as_str(),
        ),
        // 列表：模板留在所属容器里（`lists` 不看模板）。
        ViewKey::List(ListKey::Area(a)) => {
            return (
                "i.area_id = ?1 AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND i.logged_at IS NULL"
                    .into(),
                a.clone(),
            )
        }
        ViewKey::List(ListKey::Project(p)) => {
            return (
                "i.project_id = ?1 AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND i.logged_at IS NULL"
                    .into(),
                p.clone(),
            )
        }
        ViewKey::List(ListKey::Heading(h)) => {
            return (
                "i.heading_id = ?1 AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND i.logged_at IS NULL"
                    .into(),
                h.clone(),
            )
        }
    };
    (filter, if arg.is_empty() { String::new() } else { today })
}

/// 活动的项：属于某个视图，不在垃圾箱和日志（全应用的标签视图列的就是它们）。
fn active(l: &Loaded, today: Day) -> bool {
    let r = &l.row;
    if r.trashed || r.logged || l.put_away() {
        return false;
    }
    let contained = r.area_id.is_some() || r.project_id.is_some();
    (l.listed() && contained) || !l.system_views(today).is_empty()
}

/// 全应用的标签视图（快速查找的标签结果）：活动的项里自己、所在项目或所在领域（直接的，或项目所在的）
/// 带 `tags` 里的一个的（从标签的索引找候选，`+` 见 `ACTIVE_TAGS`；是否真的带由调用方按行上的标签再筛）；
/// 和全部活动的项出现过的标签（页面顶上的筛选条，`active_tags`）。
pub(crate) fn tag_page(
    conn: &Connection,
    tags: &[String],
    today: Day,
) -> Result<(Vec<Loaded>, BTreeSet<String>), CoreError> {
    legacy!(tag_page(conn, tags, today));
    let rows = select(
        conn,
        "i.id IN (
           WITH tag(id) AS (SELECT value FROM json_each(?1)),
                own(id) AS (SELECT item_id FROM item_tags
                             WHERE tag_id IN tag AND deleted_at IS NULL),
                area(id) AS (SELECT area_id FROM area_tags
                              WHERE tag_id IN tag AND deleted_at IS NULL)
           SELECT id FROM own
           UNION ALL SELECT id FROM items WHERE project_id IN own
           UNION ALL SELECT id FROM items WHERE area_id IN area
           UNION ALL SELECT id FROM items
                      WHERE project_id IN (SELECT id FROM items WHERE area_id IN area))
         AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND +i.logged_at IS NULL",
        &serde_json_array(tags),
        today,
        |l| active(l, today),
    )?;
    Ok((rows, active_tags(conn)?))
}

/// `active_tags` 的 SQL。`CROSS JOIN` 固定连接的顺序（从标签的关系到项），一元 `+` 不让 `logged_at` 的索引参选：
/// 库里没有统计信息，优化器会反过来对每个标签扫一遍全部活动的项，200 个标签要几百 ms。
const ACTIVE_TAGS: &str = "
SELECT t.id FROM tags t WHERE t.deleted_at IS NULL AND (
  EXISTS(SELECT 1 FROM item_tags it CROSS JOIN items i ON i.id = it.item_id
           LEFT JOIN items p ON p.id = i.project_id
          WHERE it.tag_id = t.id AND it.deleted_at IS NULL
            AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND +i.logged_at IS NULL
            AND CASE WHEN i.project_id IS NULL
                     THEN i.area_id IS NOT NULL OR i.is_template = 0
                     ELSE p.deleted_at IS NULL AND p.trashed_at IS NULL
                          AND NOT (i.kind = 'note' AND (p.status != 'open' OR EXISTS(
                            SELECT 1 FROM headings h WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL))) END)
  OR EXISTS(SELECT 1 FROM item_tags it CROSS JOIN items p ON p.id = it.item_id
              CROSS JOIN items i ON i.project_id = p.id
             WHERE it.tag_id = t.id AND it.deleted_at IS NULL
               AND p.deleted_at IS NULL AND p.trashed_at IS NULL
               AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND +i.logged_at IS NULL
               AND NOT (i.kind = 'note' AND (p.status != 'open' OR EXISTS(
                 SELECT 1 FROM headings h WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL))))
  OR EXISTS(SELECT 1 FROM area_tags at CROSS JOIN items i ON i.area_id = at.area_id
             WHERE at.tag_id = t.id AND at.deleted_at IS NULL
               AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND +i.logged_at IS NULL)
  OR EXISTS(SELECT 1 FROM area_tags at CROSS JOIN items p ON p.area_id = at.area_id
              CROSS JOIN items i ON i.project_id = p.id
             WHERE at.tag_id = t.id AND at.deleted_at IS NULL
               AND p.deleted_at IS NULL AND p.trashed_at IS NULL
               AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND +i.logged_at IS NULL
               AND NOT (i.kind = 'note' AND (p.status != 'open' OR EXISTS(
                 SELECT 1 FROM headings h WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL)))))";

/// 活动的项（`active`）出现过的标签：自己的、所在项目的、所在领域（直接的，或项目所在的）的。
/// 一句 SQL，每个标签找到一个活动的项就停，不读行（N32）。
///
/// `active` 写成 SQL 不看日期：没删、没回收、没入日志的项，有项目的只要项目还在（没回收、没删）就在项目列表里，
/// 有领域的在领域列表里（模板也在），都没有的只要不是模板，决策表总给它一个视图。
/// 注（N31）另看一条：随分组归档、随项目关闭收起来的不算（`Loaded::put_away`）。
fn active_tags(conn: &Connection) -> Result<BTreeSet<String>, CoreError> {
    let mut stmt = conn.prepare_cached(ACTIVE_TAGS)?;
    let ids = stmt.query_map([], |r| r.get(0))?;
    Ok(ids.collect::<Result<_, _>>()?)
}

/// 今天视图拆成普通组与今晚组，各自按 `today_order`。
pub(crate) fn today_split(rows: Vec<Loaded>, today: Day) -> (Vec<Loaded>, Vec<Loaded>) {
    let (mut evening, mut day): (Vec<Loaded>, Vec<Loaded>) =
        rows.into_iter().partition(|l| l.is_evening_today(today));
    sort_today(&mut day);
    sort_today(&mut evening);
    (day, evening)
}

pub(crate) fn query(conn: &Connection, key: &ViewKey, today: Day) -> Result<ViewResult, CoreError> {
    if let ViewKey::List(list) = key {
        ensure_list_exists(conn, list)?;
    }
    let mut rows = members(conn, key, today)?;
    let into_rows = |v: Vec<Loaded>| v.into_iter().map(|l| l.row).collect::<Vec<_>>();
    let sections = match key {
        ViewKey::System(View::Today) => {
            let (day, evening) = today_split(rows, today);
            if crate::store::group_today(conn)? {
                today_grouped(conn, into_rows(day), into_rows(evening))?
            } else {
                let mut sections = plain(into_rows(day));
                if !evening.is_empty() {
                    sections.push(Section {
                        kind: SectionKind::Evening,
                        rows: into_rows(evening),
                    });
                }
                sections
            }
        }
        ViewKey::System(View::Upcoming) => {
            let mut sections = upcoming(rows, today);
            crate::repeat::add_forecasts(conn, &mut sections, today)?;
            sections
        }
        ViewKey::System(View::Logbook) => {
            // 按关闭日（不是归档日）分组（§2.3），和 Things 一样：今天、昨天各一组，再往前一个月一组。
            // 关闭日在今天以后（往西飞、日期回拨）的归今天。
            let yesterday = today.add_days(-1);
            by_closing(rows, |day| {
                if day >= yesterday {
                    SectionKind::ClosedOn(day.min(today).to_string())
                } else {
                    SectionKind::Month(day.first_of_month().to_string())
                }
            })
        }
        ViewKey::System(v @ (View::Anytime | View::Someday)) => grouped(conn, rows, *v, today)?,
        ViewKey::System(View::Trash) => {
            rows.sort_by(|a, b| {
                b.trashed_at
                    .cmp(&a.trashed_at)
                    .then_with(|| b.row.id.cmp(&a.row.id))
            });
            plain(into_rows(rows))
        }
        ViewKey::List(ListKey::Project(project)) => {
            if project_closed(conn, project)? {
                rows.extend(logged_in_project(conn, project, today)?);
            }
            sort_rows(&mut rows);
            later_last(&mut rows, today);
            let mut sections = vec![Section {
                kind: SectionKind::Plain,
                rows: Vec::new(),
            }];
            let headings = headings_of(conn, project)?;
            let mut by_heading: BTreeMap<usize, Vec<ItemRow>> = BTreeMap::new();
            for l in rows {
                let slot = l
                    .row
                    .heading_id
                    .as_ref()
                    .and_then(|h| headings.iter().position(|(id, _)| id == h));
                match (slot, &l.row.heading_id) {
                    (Some(n), _) => by_heading.entry(n).or_default().push(l.row),
                    // 已归档分组下的任务不在项目视图里（design.md §4.9），展开「已归档的分组」时按分组查。
                    (None, Some(_)) => {}
                    (None, None) => sections[0].rows.push(l.row),
                }
            }
            for (n, (id, title)) in headings.into_iter().enumerate() {
                sections.push(Section {
                    kind: SectionKind::Heading { id, title },
                    rows: by_heading.remove(&n).unwrap_or_default(),
                });
            }
            sections
        }
        ViewKey::List(ListKey::Area(_)) => {
            sort_rows(&mut rows);
            area_sections(rows, today)
        }
        _ => {
            sort_rows(&mut rows);
            plain(into_rows(rows))
        }
    };
    Ok(ViewResult { sections })
}

/// 计划视图：未来 7 天逐日，之后按月（T06、ui-design §5.14）；只有有任务的日子和月份才有分组（G2）。
fn upcoming(mut rows: Vec<Loaded>, today: Day) -> Vec<Section> {
    rows.sort_by(|a, b| {
        a.upcoming_day()
            .cmp(&b.upcoming_day())
            .then(a.sort_order.total_cmp(&b.sort_order))
            .then_with(|| a.row.id.cmp(&b.row.id))
    });
    let last_daily = today.add_days(UPCOMING_DAYS);
    let mut days: BTreeMap<Day, Vec<ItemRow>> = BTreeMap::new();
    let mut months: BTreeMap<Day, Vec<ItemRow>> = BTreeMap::new();
    for l in rows {
        let day = l.upcoming_day();
        if day <= last_daily {
            days.entry(day).or_default().push(l.row);
        } else {
            months.entry(day.first_of_month()).or_default().push(l.row);
        }
    }
    days.into_iter()
        .map(|(d, rows)| Section {
            kind: SectionKind::Day(d.to_string()),
            rows,
        })
        .chain(months.into_iter().map(|(d, rows)| Section {
            kind: SectionKind::Month(d.to_string()),
            rows,
        }))
        .collect()
}

/// 「有截止日期」列表（N17，Things 的 Deadlines：「all items with a deadline, in chronological order」）：
/// 带截止日的任务和项目，成员同全应用的标签页：入了日志的、垃圾箱里的、重复模板和它的子树都不要；
/// 截止日不看 When，某天的、休眠项目里的都在。按截止日、再按容器顺序。分组：已过期一组，今天起
/// 逐日到计划的最后一天，之后本月起 12 个月按月，再往后按年；只有有行的组。
pub(crate) fn deadlines(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    legacy!(deadlines(conn, today));
    // 候选：带截止日的活动行（N11）；成员仍按规则筛。
    let mut rows = select(
        conn,
        "i.deadline IS NOT NULL AND i.is_template = 0 AND i.deleted_at IS NULL
         AND i.trashed_at IS NULL AND i.logged_at IS NULL",
        "",
        today,
        |l| {
            // 模板留在所属项目、领域的列表里（`lists`），这里要单独去掉。
            !l.parent.as_ref().is_some_and(|p| p.template) && active(l, today)
        },
    )?;
    sort_rows(&mut rows);
    rows.sort_by_key(|l| l.deadline);
    let last_daily = today.add_days(UPCOMING_DAYS);
    let last_month = (0..12).fold(today.first_of_month(), |d, _| d.next_month());
    let mut sections: Vec<Section> = Vec::new();
    for l in rows {
        let due = l.deadline.expect("filtered on deadline");
        let kind = if due < today {
            SectionKind::Overdue
        } else if due <= last_daily {
            SectionKind::Day(due.to_string())
        } else if due < last_month {
            SectionKind::Month(due.first_of_month().to_string())
        } else {
            let (y, _, _) = due.ymd();
            SectionKind::Year(Day::from_ymd(y, 1, 1).expect("1 Jan").to_string())
        };
        match sections.last_mut() {
            Some(s) if s.kind == kind => s.rows.push(l.row),
            _ => sections.push(Section {
                kind,
                rows: vec![l.row],
            }),
        }
    }
    Ok(sections)
}

/// 某一天的页（N34；明天就是 `today + 1`）：计划视图里归到 `day` 的行，同样的成员、同样的顺序，不分组。
/// 预测的重复期次排在最后，不受计划视图的预测窗口限制。今天和过去的日子没有自己的行（到了的都在今天）。
pub(crate) fn day_rows(conn: &Connection, day: Day, today: Day) -> Result<Vec<Section>, CoreError> {
    // 候选：开始日或截止日是这一天的活动行；成员仍按计划视图的规则筛。
    let mut rows = select(
        conn,
        "i.deleted_at IS NULL AND i.is_template = 0 AND i.trashed_at IS NULL AND i.logged_at IS NULL
         AND ((i.start_bucket = 'dated' AND i.start_date = ?1)
              OR (i.start_bucket IN ('inbox', 'anytime') AND i.deadline = ?1))",
        &day.to_string(),
        today,
        |l| l.is_on(day, today),
    )?;
    sort_rows(&mut rows);
    let mut rows: Vec<ItemRow> = rows.into_iter().map(|l| l.row).collect();
    if day > today {
        rows.extend(crate::repeat::forecasts_on(conn, day, today)?);
    }
    Ok(plain(rows))
}

/// 「笔记」（N34）：全部活动的注，按领域、项目分组（顺序同随时），组内按 `sort_order`。不看 When：
/// 某天的、以后的、休眠项目里的都在；随项目、分组收起来的，垃圾箱里的，重复项目模板里的不在。
pub(crate) fn notes(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    let mut rows = select(
        conn,
        "i.kind = 'note' AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND i.logged_at IS NULL",
        "",
        today,
        |l| !l.parent.as_ref().is_some_and(|p| p.template) && active(l, today),
    )?;
    sort_rows(&mut rows);
    group_by_container(conn, rows.into_iter().map(|l| l.row).collect())
}

/// 随时、某天里一行归到哪一组（F1）：项目里的任务归项目，领域里的任务和项目行归领域，
/// 其余（含不在领域里的项目行）在最前面不带标题的组。
pub(crate) fn group_of(row: &ItemRow) -> Option<ListKey> {
    match (&row.project_id, &row.area_id) {
        (Some(p), _) => Some(ListKey::Project(p.clone())),
        (None, Some(a)) => Some(ListKey::Area(a.clone())),
        (None, None) => None,
    }
}

/// 分组的排序键：(领域位置，0 = 不在领域里；领域自己 0、它的项目 1；项目的 sort_order)。
type GroupRank = (usize, u8, f64);

/// 分组的顺序与侧边栏一致：不在领域里的项目，然后每个领域、紧跟着它的项目（各自按 `sort_order`）。
/// 返回 组 → (排序键, 标题)：全部领域，和 `rows` 所在的项目；已删除的不在里面。
fn group_order<'a>(
    conn: &Connection,
    rows: impl Iterator<Item = &'a ItemRow>,
) -> Result<HashMap<ListKey, (GroupRank, String)>, CoreError> {
    legacy!(group_order(conn));
    let mut out = HashMap::new();
    let mut stmt = conn.prepare_cached(
        "SELECT id, title FROM areas WHERE deleted_at IS NULL ORDER BY sort_order, id",
    )?;
    let areas: Vec<(String, String)> = stmt
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    for (n, (id, title)) in areas.iter().enumerate() {
        out.insert(ListKey::Area(id.clone()), ((n + 1, 0, 0.0), title.clone()));
    }
    let projects: HashSet<&str> = rows.filter_map(|r| r.project_id.as_deref()).collect();
    let projects: Vec<&str> = projects.into_iter().collect();
    let mut stmt = conn.prepare_cached(
        "SELECT id, title, area_id, sort_order FROM items
         WHERE id IN (SELECT value FROM json_each(?1)) AND kind = 'project' AND deleted_at IS NULL",
    )?;
    let projects: Vec<(String, String, Option<String>, f64)> = stmt
        .query_map([serde_json_array(&projects)], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
        })?
        .collect::<Result<_, _>>()?;
    for (id, title, area, sort) in projects {
        let rank = area
            .and_then(|a| areas.iter().position(|(x, _)| *x == a))
            .map_or(0, |n| n + 1);
        out.insert(ListKey::Project(id), ((rank, 1, sort), title));
    }
    Ok(out)
}

/// 随时、某天按领域和项目分组（Things 的样子，F1）：先是不属于任何领域或项目的项（没有标题），
/// 再按侧边栏顺序每个领域、每个项目一组；没有行的领域、项目不出现。组内按 `sort_order`。
fn grouped(
    conn: &Connection,
    rows: Vec<Loaded>,
    view: View,
    today: Day,
) -> Result<Vec<Section>, CoreError> {
    legacy!(grouped(conn, rows, view, today));
    let order = group_order(conn, rows.iter().map(|l| &l.row))?;
    // 某天里活动项目（自己不在某天、开始日已到）的组（L3）：排在最后，前面一个 `ActiveProjects` 标记。
    let active: BTreeSet<String> = rows
        .iter()
        .filter(|l| {
            view == View::Someday
                && l.parent
                    .as_ref()
                    .is_some_and(|p| p.open && !Loaded::dormant(&p.bucket, p.start_date, today))
        })
        .filter_map(|l| l.row.project_id.clone())
        .collect();
    let mut loose = Vec::new();
    let mut groups: HashMap<ListKey, Vec<ItemRow>> = HashMap::new();
    for l in in_order(rows) {
        match group_of(&l.row) {
            Some(key) if order.contains_key(&key) => groups.entry(key).or_default().push(l.row),
            _ => loose.push(l.row),
        }
    }
    // 项目不作为一行列在领域组（或最前面的组）里：它由自己的分组标题代表（Things 的 list-anytime.jpg）。
    // 随时里没有可显示任务的项目不出现；某天里休眠的项目（自己是某天、没有自己的组）照旧是一行，
    // 像 list-someday.jpg 的「Create Photo Book」。只影响这个分组视图，成员推导和计数不变。
    let has_group: BTreeSet<String> = groups
        .keys()
        .filter_map(|k| match k {
            ListKey::Project(p) => Some(p.clone()),
            _ => None,
        })
        .collect();
    let shown = |r: &ItemRow| {
        r.kind != ItemKind::Project || (view == View::Someday && !has_group.contains(&r.id))
    };
    loose.retain(shown);
    for rows in groups.values_mut() {
        rows.retain(shown);
    }
    groups.retain(|_, rows| !rows.is_empty());
    let is_active = |k: &ListKey| matches!(k, ListKey::Project(p) if active.contains(p));
    let mut keys: Vec<ListKey> = groups.keys().cloned().collect();
    keys.sort_by(|a, b| {
        let (ra, rb) = (&order[a].0, &order[b].0);
        is_active(a)
            .cmp(&is_active(b))
            .then(ra.0.cmp(&rb.0))
            .then(ra.1.cmp(&rb.1))
            .then(ra.2.total_cmp(&rb.2))
            .then_with(|| a.cmp(b))
    });
    // 和项目视图一样总有一个普通组（可能为空）：界面在它的末尾新建，绑定层也不必判空。
    let mut sections = plain(loose);
    let mut marked = false;
    for key in keys {
        if !marked && is_active(&key) {
            marked = true;
            sections.push(Section {
                kind: SectionKind::ActiveProjects,
                rows: Vec::new(),
            });
        }
        let rows = groups.remove(&key).unwrap_or_default();
        let title = order[&key].1.clone();
        let (kind, id) = match key {
            ListKey::Area(id) => (ContainerKind::Area, id),
            ListKey::Project(id) => (ContainerKind::Project, id),
            ListKey::Heading(id) => (ContainerKind::Project, id),
        };
        sections.push(Section {
            kind: SectionKind::Container {
                kind,
                id,
                title,
                evening: false,
            },
            rows,
        });
    }
    Ok(sections)
}

/// 「在今天列表中分组」（K4，Things → 设置 → 常规）：普通组和今晚各自按领域、项目分组，组内保持今天的顺序。
/// 不属于领域或项目的在最前面；今晚在后面，同样分组。分组标题就是所属，行上不再带所属的名字。
fn today_grouped(
    conn: &Connection,
    day: Vec<ItemRow>,
    evening: Vec<ItemRow>,
) -> Result<Vec<Section>, CoreError> {
    let strip = |rows: Vec<ItemRow>| -> Vec<ItemRow> {
        rows.into_iter()
            .map(|r| ItemRow {
                container_title: None,
                ..r
            })
            .collect()
    };
    let mut sections = group_by_container(conn, strip(day))?;
    if !evening.is_empty() {
        for mut s in group_by_container(conn, strip(evening))? {
            s.kind = match s.kind {
                SectionKind::Plain => SectionKind::Evening,
                SectionKind::Container {
                    kind, id, title, ..
                } => SectionKind::Container {
                    kind,
                    id,
                    title,
                    evening: true,
                },
                other => other,
            };
            sections.push(s);
        }
    }
    Ok(sections)
}

/// 按所属分组、保持输入顺序（「重复」列表，I4）：先是不属于领域和项目的行（普通组，可能为空），
/// 再按侧边栏顺序每个领域、项目一组。
pub(crate) fn group_by_container(
    conn: &Connection,
    rows: Vec<ItemRow>,
) -> Result<Vec<Section>, CoreError> {
    let order = group_order(conn, rows.iter())?;
    let mut loose = Vec::new();
    let mut groups: HashMap<ListKey, Vec<ItemRow>> = HashMap::new();
    for row in rows {
        match group_of(&row) {
            Some(key) if order.contains_key(&key) => groups.entry(key).or_default().push(row),
            _ => loose.push(row),
        }
    }
    let mut keys: Vec<ListKey> = groups.keys().cloned().collect();
    keys.sort_by(|a, b| {
        let (ra, rb) = (&order[a].0, &order[b].0);
        ra.0.cmp(&rb.0)
            .then(ra.1.cmp(&rb.1))
            .then(ra.2.total_cmp(&rb.2))
            .then_with(|| a.cmp(b))
    });
    let mut sections = plain(loose);
    for key in keys {
        let rows = groups.remove(&key).unwrap_or_default();
        let title = order[&key].1.clone();
        let (kind, id) = match key {
            ListKey::Area(id) => (ContainerKind::Area, id),
            ListKey::Project(id) | ListKey::Heading(id) => (ContainerKind::Project, id),
        };
        sections.push(Section {
            kind: SectionKind::Container {
                kind,
                id,
                title,
                evening: false,
            },
            rows,
        });
    }
    Ok(sections)
}

/// 项目里未归档、未删除的分组标题，按 `sort_order`。
fn headings_of(conn: &Connection, project: &str) -> Result<Vec<(String, String)>, CoreError> {
    let mut stmt = conn.prepare_cached(
        "SELECT id, title FROM headings
         WHERE project_id = ?1 AND deleted_at IS NULL AND archived_at IS NULL
         ORDER BY sort_order, id",
    )?;
    let rows = stmt.query_map([project], |r| Ok((r.get(0)?, r.get(1)?)))?;
    Ok(rows.collect::<Result<_, _>>()?)
}

pub(crate) fn ensure_list_exists(conn: &Connection, list: &ListKey) -> Result<(), CoreError> {
    let (sql, id) = match list {
        ListKey::Area(id) => (
            "SELECT EXISTS(SELECT 1 FROM areas WHERE id = ?1 AND deleted_at IS NULL)",
            id,
        ),
        ListKey::Project(id) => (
            "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1 AND kind = 'project' AND deleted_at IS NULL)",
            id,
        ),
        ListKey::Heading(id) => (
            "SELECT EXISTS(SELECT 1 FROM headings WHERE id = ?1 AND deleted_at IS NULL)",
            id,
        ),
    };
    let ok: bool = conn.query_row(sql, params![id], |r| r.get(0))?;
    if ok {
        Ok(())
    } else {
        Err(CoreError::NotFound { id: id.clone() })
    }
}

/// 侧边栏：系统视图里未完成任务的数量（今天也数项目，N36）、领域、可见项目和进度。
pub(crate) fn sidebar(conn: &Connection, today: Day) -> Result<Sidebar, CoreError> {
    legacy!(sidebar(conn, today));
    // 全部行，但只要推导成员的列（N11）。项目进度在这些行上数：口径同 `project_progress`。
    let all = slim(conn, "i.deleted_at IS NULL", "")?;
    let mut progress: HashMap<&str, (usize, usize)> = HashMap::new();
    for c in all
        .iter()
        .filter(|c| !c.row.trashed && !c.template && !c.note)
    {
        if let Some(p) = c.row.project_id.as_deref() {
            let entry = progress.entry(p).or_default();
            match c.row.status {
                ItemStatus::Open => entry.0 += 1,
                ItemStatus::Completed => entry.1 += 1,
                ItemStatus::Canceled => {}
            }
        }
    }
    let mut counts: Vec<(View, usize)> = View::ALL.iter().map(|v| (*v, 0)).collect();
    let (mut today_due, mut inbox_due) = (0, 0);
    // 垃圾箱视图的行数（N16）：任何状态的任务和项目，也有注；随项目进去的子项不单独成行。
    let trash_items = all
        .iter()
        .filter(|l| l.system_views(today).contains(View::Trash))
        .count();
    for l in all
        .iter()
        .filter(|l| !l.note && l.row.status == ItemStatus::Open)
    {
        let due = l.deadline.is_some_and(|d| d <= today);
        for v in l.system_views(today).iter() {
            // 项目只在今天算一项（N36，和 Things 的角标一样）；别的视图只数任务。
            if l.project && v != View::Today {
                continue;
            }
            counts[view_rank(v)].1 += 1;
            match v {
                View::Today if due => today_due += 1,
                View::Inbox if due => inbox_due += 1,
                _ => {}
            }
        }
    }
    let areas = sidebar_areas(conn)?;
    // (以后的, 领域位置, sort_order, 行)：以后的项目（某天、开始日在以后）不在侧边栏，单独给移动菜单（L3）。
    let mut projects: Vec<(bool, usize, f64, ProjectRow)> = Vec::new();
    for p in all.iter().filter(|l| l.project) {
        let r = &p.row;
        // 入了日志、回收的项目不在（§2.1、§2.2）；已关闭还没入日志的留着（L2）。
        // 休眠项目隐藏于侧栏，放进 later_projects（L3）。
        if r.logged || r.trashed || p.template {
            continue;
        }
        let (open, completed) = progress.get(r.id.as_str()).copied().unwrap_or_default();
        let area_rank = match &r.area_id {
            None => 0,
            Some(a) => 1 + areas.iter().position(|x| &x.id == a).unwrap_or(areas.len()),
        };
        projects.push((
            Loaded::dormant(bucket_of(&r.when), p.start_date, today),
            area_rank,
            p.sort_order,
            ProjectRow {
                id: r.id.clone(),
                title: r.title.clone(),
                area_id: r.area_id.clone(),
                open,
                completed,
                deadline: r.deadline.clone(),
                someday: r.when == When::Someday,
                closed: r.status != ItemStatus::Open,
            },
        ));
    }
    projects.sort_by(|a, b| a.1.cmp(&b.1).then(a.2.total_cmp(&b.2)));
    let (later, now): (Vec<_>, Vec<_>) = projects.into_iter().partition(|p| p.0);
    Ok(Sidebar {
        counts,
        areas,
        projects: now.into_iter().map(|p| p.3).collect(),
        today_due,
        inbox_due,
        later_projects: later.into_iter().map(|p| p.3).collect(),
        trash_items,
    })
}

/// 侧边栏的领域，按 `sort_order`，带领域自己的标签（K4）。
pub(crate) fn sidebar_areas(conn: &Connection) -> Result<Vec<AreaRow>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT a.id, a.title,
                    (SELECT group_concat(at.tag_id, ',' ORDER BY COALESCE(tp.sort_order, t.sort_order),
                                         t.parent_id IS NOT NULL, t.sort_order, t.id)
                       FROM area_tags at JOIN tags t ON t.id = at.tag_id
                       LEFT JOIN tags tp ON tp.id = t.parent_id
                      WHERE at.area_id = a.id AND at.deleted_at IS NULL AND t.deleted_at IS NULL)
             FROM areas a WHERE a.deleted_at IS NULL ORDER BY a.sort_order, a.id",
        )?
        .query_map([], |r| {
            Ok(AreaRow {
                id: r.get(0)?,
                title: r.get(1)?,
                tag_ids: r
                    .get::<_, Option<String>>(2)?
                    .map(|s| s.split(',').map(str::to_owned).collect())
                    .unwrap_or_default(),
            })
        })?
        .collect::<Result<_, _>>()?)
}

/// 「所有项目」（K3，all-projects-mac.jpg）：未关闭的项目按侧边栏顺序，不在领域里的在最前面（普通组），
/// 再每个领域一组（`Container`，标题是领域名）；每组后面跟着它以后的项目（`Later`，某天、开始日在以后）。
/// 只有以后的项目的领域也有标题；没有项目的领域不出现。最后是已关闭的项目（`Logged`，按关闭时间倒序）。
/// 回收的、重复模板不在里面。行的 `project_open` / `project_completed` 和侧边栏同一个口径（不含已取消）。
pub(crate) fn all_projects(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    legacy!(all_projects(conn, today));
    let all = select(
        conn,
        "i.kind = 'project' AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND i.is_template = 0",
        "",
        today,
        |_| true,
    )?;
    let order = group_order(conn, std::iter::empty())?;
    let mut projects: Vec<&Loaded> = all.iter().collect();
    projects.sort_by(|a, b| {
        let rank = |l: &Loaded| match &l.row.area_id {
            Some(a) => order
                .get(&ListKey::Area(a.clone()))
                .map_or(usize::MAX, |r| r.0 .0),
            None => 0,
        };
        rank(a)
            .cmp(&rank(b))
            .then(a.sort_order.total_cmp(&b.sort_order))
            .then_with(|| a.row.id.cmp(&b.row.id))
    });
    let mut sections: Vec<Section> = Vec::new();
    let mut logged: Vec<&Loaded> = Vec::new();
    // (领域, 现在的, 以后的)，按上面排好的顺序逐个领域收。
    let mut groups: Vec<(Option<String>, Vec<ItemRow>, Vec<ItemRow>)> = Vec::new();
    for p in projects {
        if p.row.status != ItemStatus::Open {
            logged.push(p);
            continue;
        }
        let area = p
            .row
            .area_id
            .clone()
            .filter(|a| order.contains_key(&ListKey::Area(a.clone())));
        if groups.last().is_none_or(|g| g.0 != area) {
            groups.push((area.clone(), Vec::new(), Vec::new()));
        }
        let group = groups.last_mut().expect("just pushed");
        if Loaded::dormant(bucket_of(&p.row.when), p.start_date, today) {
            group.2.push(p.row.clone());
        } else {
            group.1.push(p.row.clone());
        }
    }
    for (area, now, later) in groups {
        match &area {
            None => {
                if !now.is_empty() {
                    sections.push(Section {
                        kind: SectionKind::Plain,
                        rows: now,
                    })
                }
            }
            Some(id) => sections.push(Section {
                kind: SectionKind::Container {
                    kind: ContainerKind::Area,
                    id: id.clone(),
                    title: order[&ListKey::Area(id.clone())].1.clone(),
                    evening: false,
                },
                rows: now,
            }),
        }
        if !later.is_empty() {
            sections.push(Section {
                kind: SectionKind::Later { area },
                rows: later,
            });
        }
    }
    if !logged.is_empty() {
        logged.sort_by(|a, b| {
            b.closed_at
                .cmp(&a.closed_at)
                .then_with(|| b.row.id.cmp(&a.row.id))
        });
        sections.push(Section {
            kind: SectionKind::Logged,
            rows: logged.into_iter().map(|l| l.row.clone()).collect(),
        });
    }
    Ok(sections)
}

/// 「已归档项目」（N34，Things 的 Logged Projects）：已完成、已取消的项目，成员同「所有项目」最后那一组，
/// 按关闭的月份分组；只有有项目的月份。
pub(crate) fn logged_projects(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    let rows = select(
        conn,
        "i.kind = 'project' AND i.status != 'open' AND i.deleted_at IS NULL
         AND i.trashed_at IS NULL AND i.is_template = 0",
        "",
        today,
        |_| true,
    )?;
    Ok(by_closing(rows, |day| {
        SectionKind::Month(day.first_of_month().to_string())
    }))
}

/// 已关闭的行按关闭日分组，新的在前；组内按关闭时间倒序。分在哪一组由 `kind_of` 定：
/// 日志是今天、昨天、各月，「已归档项目」全部按月。
fn by_closing(mut rows: Vec<Loaded>, kind_of: impl Fn(Day) -> SectionKind) -> Vec<Section> {
    rows.sort_by(|a, b| {
        b.closed_day
            .cmp(&a.closed_day)
            .then(b.closed_at.cmp(&a.closed_at))
            .then_with(|| b.row.id.cmp(&a.row.id))
    });
    let mut groups: Vec<Section> = Vec::new();
    for l in rows {
        let kind = kind_of(l.closed_day.expect("closed items have a closing day"));
        match groups.last_mut() {
            Some(s) if s.kind == kind => s.rows.push(l.row),
            _ => groups.push(Section {
                kind,
                rows: vec![l.row],
            }),
        }
    }
    groups
}

fn bucket_of(when: &When) -> &'static str {
    match when {
        When::Inbox => "inbox",
        When::Anytime => "anytime",
        When::Someday => "someday",
        When::On { .. } => "dated",
    }
}

/// 可手动排序的列表当前的显示顺序：(ID, 排序值)。今天两组用 `today_order`，其余用 `sort_order`。
/// 项目列表只含不在分组标题下的任务，与项目视图的普通组一致。
pub(crate) fn ordered(
    conn: &Connection,
    list: &OrderList,
    today: Day,
) -> Result<Vec<(String, Option<f64>)>, CoreError> {
    let key = match list {
        OrderList::Today | OrderList::Evening => ViewKey::System(View::Today),
        OrderList::Inbox => ViewKey::System(View::Inbox),
        OrderList::Anytime => ViewKey::System(View::Anytime),
        OrderList::Someday => ViewKey::System(View::Someday),
        OrderList::Area(a) => ViewKey::List(ListKey::Area(a.clone())),
        OrderList::Project(p) => ViewKey::List(ListKey::Project(p.clone())),
        OrderList::Heading(h) => ViewKey::List(ListKey::Heading(h.clone())),
        OrderList::AnytimeGroup(_) => ViewKey::System(View::Anytime),
        OrderList::SomedayGroup(_) => ViewKey::System(View::Someday),
        OrderList::On(_) => ViewKey::System(View::Upcoming),
    };
    if let ViewKey::List(l) = &key {
        ensure_list_exists(conn, l)?;
    }
    legacy!(ordered(conn, list, &key, today));
    let (filter, arg) = candidates(&key, today);
    let rows = read_rows(conn, SLIM, &filter, &arg, |l| l.is_in(&key, today))?;
    Ok(in_list_order(rows, list, today))
}

/// 一个可排序列表的成员按显示顺序：(ID, 排序值)。
fn in_list_order(rows: Vec<Loaded>, list: &OrderList, today: Day) -> Vec<(String, Option<f64>)> {
    match list {
        OrderList::Today | OrderList::Evening => {
            let (day, evening) = today_split(rows, today);
            let group = if *list == OrderList::Today {
                day
            } else {
                evening
            };
            group
                .into_iter()
                .map(|l| (l.row.id, l.today_order))
                .collect()
        }
        _ => {
            let mut rows: Vec<Loaded> = rows
                .into_iter()
                .filter(|l| !matches!(list, OrderList::Project(_)) || l.row.heading_id.is_none())
                .filter(|l| match list {
                    OrderList::AnytimeGroup(g) | OrderList::SomedayGroup(g) => {
                        group_of(&l.row) == *g
                    }
                    OrderList::On(day) => l.upcoming_day().to_string() == *day,
                    _ => true,
                })
                .collect();
            sort_rows(&mut rows);
            rows.into_iter()
                .map(|l| (l.row.id, Some(l.sort_order)))
                .collect()
        }
    }
}

/// 领域里的全部项（直接的、它的项目和项目里的）此刻所在的视图和列表（K4）：领域的标签变了，
/// 这些项继承的标签跟着变，筛选结果也变，虽然它们自己的成员没变。
pub(crate) fn area_reach(
    conn: &Connection,
    areas: &[String],
    today: Day,
) -> Result<(Vec<View>, Vec<ListKey>), CoreError> {
    let json = serde_json_array(areas);
    let ids: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM items WHERE area_id IN (SELECT value FROM json_each(?1))
             UNION SELECT c.id FROM items c JOIN items p ON p.id = c.project_id
              WHERE p.area_id IN (SELECT value FROM json_each(?1))",
        )?
        .query_map([json], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let map = membership_map(conn, &ids, today)?;
    let extra: Vec<ListKey> = areas.iter().map(|a| ListKey::Area(a.clone())).collect();
    Ok(affected([&map], &extra))
}

/// 从 `from` 走到 `to`（或回拨）成员可能变的项，连同跨到 `to` 时要补归档的（`ops::archive_due`），
/// 此刻按 `from` 所在的视图（DayClock，N32：不再给全部行做快照）。
///
/// 成员规则里看日期的只有未关闭的项（关闭的冻结在关闭日）：自己的开始日、截止日，和父项目的开始日，
/// 是否「不晚于今天」。所以只有这三个日期落在两天之间的项会变；回收的、父项目不在或已关闭的怎么都不变。
pub(crate) fn before_day_change(
    conn: &Connection,
    from: Day,
    to: Day,
) -> Result<HashMap<String, Vec<ViewKey>>, CoreError> {
    let (lo, hi) = (from.min(to).to_string(), from.max(to).to_string());
    let ids: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM items WHERE status = 'open' AND deadline > ?1 AND deadline <= ?2
             UNION SELECT id FROM items
              WHERE status = 'open' AND trashed_at IS NULL AND start_bucket = 'dated'
                AND start_date > ?1 AND start_date <= ?2
             UNION SELECT c.id FROM items p CROSS JOIN items c ON c.project_id = p.id
              WHERE p.status = 'open' AND p.trashed_at IS NULL AND p.start_bucket = 'dated'
                AND p.start_date > ?1 AND p.start_date <= ?2 AND c.status = 'open'",
        )?
        .query_map([lo, hi], |r| r.get(0))?
        .chain(crate::ops::archivable(conn, to)?.into_iter().map(Ok))
        .collect::<Result<_, _>>()?;
    memberships(conn, &ids, from)
}

/// 这些项此刻所在的视图；已永久删除的不属于任何视图。
pub(crate) fn memberships(
    conn: &Connection,
    ids: &[String],
    day: Day,
) -> Result<HashMap<String, Vec<ViewKey>>, CoreError> {
    if ids.is_empty() {
        return Ok(HashMap::new());
    }
    let rows = slim(
        conn,
        "i.id IN (SELECT value FROM json_each(?1))",
        &serde_json_array(ids),
    )?;
    Ok(rows
        .into_iter()
        .map(|l| {
            let keys = l.membership(day);
            (l.row.id, keys)
        })
        .collect())
}

/// 两次快照之间成员变了的项所涉及的视图。
pub(crate) fn changed_between(
    before: &HashMap<String, Vec<ViewKey>>,
    after: &HashMap<String, Vec<ViewKey>>,
) -> (Vec<String>, Vec<View>, Vec<ListKey>) {
    let mut ids = Vec::new();
    let mut diff: HashMap<String, Vec<ViewKey>> = HashMap::new();
    let empty = Vec::new();
    for id in before.keys().chain(after.keys()) {
        if diff.contains_key(id) {
            continue;
        }
        let (a, b) = (
            before.get(id).unwrap_or(&empty),
            after.get(id).unwrap_or(&empty),
        );
        if a != b {
            let mut keys = a.clone();
            keys.extend(b.iter().cloned());
            diff.insert(id.clone(), keys);
            ids.push(id.clone());
        }
    }
    ids.sort();
    let (views, lists) = affected([&diff], &[]);
    (ids, views, lists)
}

#[cfg(test)]
mod derived_keys {
    use super::*;

    /// 派生视图的键必须还是 `is_special_list` 认的那几个特殊列表键，否则界面拿到键也打不开。
    #[test]
    fn derived_keys_are_special_list_keys() {
        for d in [
            DerivedView::Repeating,
            DerivedView::Tomorrow,
            DerivedView::AllProjects,
        ] {
            assert!(is_special_list(d.as_str()), "{}", d.as_str());
        }
    }
}
