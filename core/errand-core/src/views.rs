//! 视图推导（requirements.md §2.2、design.md §4.1）：列表是查询，不保存成员关系。
//!
//! 每个任务的列表成员由 `membership` 一个纯函数决定；视图查询、侧边栏计数和变更通知里的
//! 受影响视图都用它，三处不会各算各的。

use std::collections::{BTreeMap, BTreeSet, HashMap};

use rusqlite::{params, Connection, OptionalExtension};

use crate::date::Day;
use crate::domain::{
    AreaRow, ContainerKind, ItemInfo, ItemRow, ItemStatus, ListKey, OrderList, ProjectRow, Section,
    SectionKind, Sidebar, ViewKey, ViewResult, When,
};
use crate::{CoreError, View};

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

/// 计划视图逐日分组的天数（T06）：之后按月。
pub(crate) const UPCOMING_DAYS: i64 = 7;
/// 预测重复期次的窗口：到当前月份之后这么多个月的月末（repeat.rs `window_end`）。
/// 计划视图本身只显示有任务的日子和月份（G2，Things 一样），没有空分组。
pub(crate) const FORECAST_MONTHS_AHEAD: usize = 2;

/// 推导成员所需的父项目事实。
#[derive(Debug, Clone)]
struct Parent {
    open: bool,
    gone: bool,
    bucket: String,
    start_date: Option<Day>,
    /// 父项目是重复模板：子项属于模板子树，不进活动列表。
    template: bool,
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
    parent: Option<Parent>,
    pub(crate) sort_order: f64,
    pub(crate) today_order: Option<f64>,
    closed_at: Option<i64>,
    trashed_at: Option<i64>,
    log_mode: Option<String>,
    /// 父项目所在的领域：继承的标签（K4）用。
    parent_area: Option<String>,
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
    fn system_views(&self, today: Day) -> Vec<View> {
        let r = &self.row;
        if self.deleted || self.template {
            return Vec::new();
        }
        if self.parent.as_ref().is_some_and(|p| p.template) {
            return Vec::new();
        }
        if r.trashed {
            return vec![View::Trash];
        }
        // 项目在垃圾箱或已永久删除：子项随项目出现在垃圾箱，不单独成行。
        if self.parent.as_ref().is_some_and(|p| p.gone) {
            return Vec::new();
        }
        if r.logged {
            return vec![View::Logbook];
        }
        // 已关闭的项目不再贡献活动子项。
        if self.heading_archived || self.parent.as_ref().is_some_and(|p| !p.open) {
            return Vec::new();
        }
        let d = self.day(today);
        let due = self.deadline.is_some_and(|x| x <= d);
        let mut views = Vec::new();
        let mut push = |v: View| {
            if !views.contains(&v) {
                views.push(v)
            }
        };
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
            views.retain(|v| !matches!(v, View::Anytime | View::Upcoming));
        }
        views.sort_by_key(|v| view_rank(*v));
        views
    }

    /// 所在的领域、项目、分组标题列表：已归档和回收的项不在容器的活动列表里。
    fn lists(&self) -> Vec<ListKey> {
        let r = &self.row;
        // 模板留在所属容器里（显示为模板行，可在那里编辑），不进系统视图。
        if self.deleted || r.trashed || r.logged {
            return Vec::new();
        }
        if self.parent.as_ref().is_some_and(|p| p.gone) {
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
            .into_iter()
            .map(ViewKey::System)
            .collect();
        keys.extend(self.lists().into_iter().map(ViewKey::List));
        keys
    }

    fn finish(mut self, today: Day) -> Self {
        let d = self.day(today);
        self.row.in_today = self.system_views(today).contains(&View::Today);
        self.row.overdue = self.deadline.is_some_and(|x| x < d);
        self
    }

    fn is_evening_today(&self, today: Day) -> bool {
        self.evening && self.start_date == Some(today)
    }

    /// 计划视图里归到哪天：开始日优先；只有截止日的随时项按截止日（§4.1）。
    fn upcoming_day(&self) -> Day {
        match self.row.when {
            When::On { .. } => self.start_date.expect("dated"),
            _ => self.deadline.expect("upcoming anytime item has a deadline"),
        }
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

/// 一行的列。标签、清单计数、项目进度、继承的标签不在这里（以前是每行 4 个相关子查询）：
/// 先按视图缩小候选、按成员规则筛完，再由 `enrich` 每种一次批量查询合到行上（N11）。
const SELECT: &str = "
SELECT i.id, i.kind, i.title, i.notes, i.status, i.start_bucket, i.start_date, i.evening,
       i.reminder_time, i.deadline, i.area_id, i.project_id, i.heading_id, i.closed_day,
       i.logged_at IS NOT NULL, i.trashed_at, i.deleted_at IS NOT NULL, i.is_template,
       i.sort_order, i.today_order, i.closed_at, i.version,
       p.id IS NOT NULL, p.status = 'open',
       (p.trashed_at IS NOT NULL OR p.deleted_at IS NOT NULL), p.start_bucket, p.start_date,
       i.log_mode, COALESCE(p.title, a.title),
       i.repeat_rule_id, i.occurrence_date,
       (SELECT r.template_item_id FROM repeat_rules AS r WHERE r.id = i.repeat_rule_id),
       COALESCE(p.is_template, 0),
       CASE WHEN i.is_template = 1 THEN (SELECT r.id FROM repeat_rules AS r
         WHERE r.template_item_id = i.id AND r.state != 'stopped' AND r.deleted_at IS NULL) END,
       p.area_id,
       i.kind = 'note' AND EXISTS(SELECT 1 FROM headings AS h
         WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL)
FROM items AS i LEFT JOIN items AS p ON p.id = i.project_id
LEFT JOIN areas AS a ON a.id = i.area_id";

/// 只为推导成员（侧边栏、DayClock 的快照）：同样的列位置，备注、提醒、所属名字、重复这些换成空值，
/// 不连领域表。读出来的行只用来算成员和侧边栏，不交给界面。
const SLIM: &str = "
SELECT i.id, i.kind, i.title, '', i.status, i.start_bucket, i.start_date, i.evening,
       NULL, i.deadline, i.area_id, i.project_id, i.heading_id, i.closed_day,
       i.logged_at IS NOT NULL, i.trashed_at, i.deleted_at IS NOT NULL, i.is_template,
       i.sort_order, NULL, i.closed_at, 0,
       p.id IS NOT NULL, p.status = 'open',
       (p.trashed_at IS NOT NULL OR p.deleted_at IS NOT NULL), p.start_bucket, p.start_date,
       NULL, NULL, NULL, NULL, NULL, COALESCE(p.is_template, 0), NULL, p.area_id,
       i.kind = 'note' AND EXISTS(SELECT 1 FROM headings AS h
         WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL)
FROM items AS i LEFT JOIN items AS p ON p.id = i.project_id";

fn read(r: &rusqlite::Row<'_>) -> rusqlite::Result<Loaded> {
    let day = |s: Option<String>| s.as_deref().and_then(Day::parse);
    let bucket: String = r.get(5)?;
    let start: Option<String> = r.get(6)?;
    let evening: bool = r.get(7)?;
    let when = match bucket.as_str() {
        "inbox" => When::Inbox,
        "someday" => When::Someday,
        "dated" => When::On {
            date: start.clone().unwrap_or_default(),
            evening,
        },
        _ => When::Anytime,
    };
    let deadline: Option<String> = r.get(9)?;
    let closed_day: Option<String> = r.get(13)?;
    let trashed_at: Option<i64> = r.get(15)?;
    let has_parent: bool = r.get(22)?;
    let parent = if has_parent {
        Some(Parent {
            open: r.get(23)?,
            gone: r.get(24)?,
            bucket: r.get(25)?,
            start_date: day(r.get(26)?),
            template: r.get(32)?,
        })
    } else {
        None
    };
    let kind: String = r.get(1)?;
    let id: String = r.get(0)?;
    let template: bool = r.get(17)?;
    let repeat = crate::repeat::info(&id, r.get(33)?, r.get(29)?, r.get(30)?, r.get(31)?);
    Ok(Loaded {
        project: kind == "project",
        note: kind == "note",
        heading_archived: r.get(35)?,
        row: ItemRow {
            id,
            kind,
            title: r.get(2)?,
            notes: r.get(3)?,
            status: ItemStatus::parse(&r.get::<_, String>(4)?),
            when,
            deadline: deadline.clone(),
            reminder_time: r.get(8)?,
            area_id: r.get(10)?,
            project_id: r.get(11)?,
            heading_id: r.get(12)?,
            container_title: r.get(28)?,
            closed_day: closed_day.clone(),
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
        deleted: r.get(16)?,
        template,
        start_date: day(start),
        evening,
        deadline: day(deadline),
        closed_day: day(closed_day),
        parent,
        sort_order: r.get(18)?,
        today_order: r.get(19)?,
        closed_at: r.get(20)?,
        trashed_at,
        log_mode: r.get(27)?,
        parent_area: r.get(34)?,
    })
}

/// 满足 `filter` 的行（`?1` 是 `arg`）；只留 `keep` 的，再补上标签和计数。
/// `filter` 只负责先缩小候选，成员仍由 `keep`（`membership`）判定。
fn select(
    conn: &Connection,
    filter: &str,
    arg: &str,
    today: Day,
    keep: impl Fn(&Loaded) -> bool,
) -> Result<Vec<Loaded>, CoreError> {
    let mut stmt = conn.prepare_cached(&format!("{SELECT} WHERE {filter}"))?;
    let rows = if stmt.parameter_count() == 0 {
        stmt.query_map([], read)?
    } else {
        stmt.query_map([arg], read)?
    };
    let mut out = Vec::new();
    for r in rows {
        let l = r?.finish(today);
        if keep(&l) {
            out.push(l);
        }
    }
    enrich(conn, &mut out)?;
    Ok(out)
}

/// 推导成员用的瘦行（`SLIM`）：没有标签和计数，`?1` 是 `arg`。
fn slim(conn: &Connection, filter: &str, arg: &str) -> Result<Vec<Loaded>, CoreError> {
    let mut stmt = conn.prepare_cached(&format!("{SLIM} WHERE {filter}"))?;
    let rows = if stmt.parameter_count() == 0 {
        stmt.query_map([], read)?
    } else {
        stmt.query_map([arg], read)?
    };
    Ok(rows.collect::<Result<_, _>>()?)
}

/// 标签窗口的顺序：标签 → 位置。行上的标签、继承的标签都按它排。
fn tag_rank(conn: &Connection) -> Result<HashMap<String, usize>, CoreError> {
    let mut stmt = conn.prepare_cached(
        "SELECT t.id FROM tags t LEFT JOIN tags tp ON tp.id = t.parent_id
         WHERE t.deleted_at IS NULL
         ORDER BY COALESCE(tp.sort_order, t.sort_order), t.parent_id IS NOT NULL, t.sort_order, t.id",
    )?;
    let ids = stmt.query_map([], |r| r.get::<_, String>(0))?;
    let mut rank = HashMap::new();
    for (n, id) in ids.enumerate() {
        rank.insert(id?, n);
    }
    Ok(rank)
}

/// 批量补数据时，键超过这么多就整表扫一遍、在 Rust 里按键挑，不再用 `IN (json_each(…))`：
/// 1 万条的库上整表 GROUP BY 不到 1 ms，几千个键的 JSON 列表反而要好几 ms（N11 报告）。
/// 测试里取 8：等价测试的小库也走到整表那条路。
const BIG: usize = if cfg!(test) { 8 } else { 500 };

/// 把 `sql` 里的 `{keys}` 换成「键在 `?1` 这个 JSON 数组里」，键多时换成恒真（整表）。
/// 返回语句和参数；调用方按键过滤结果。
fn keyed(sql: &str, column: &str, keys: &[String]) -> (String, String) {
    if keys.len() > BIG {
        (sql.replace("{keys}", "?1 IS NOT NULL"), String::new())
    } else {
        (
            sql.replace(
                "{keys}",
                &format!("{column} IN (SELECT value FROM json_each(?1))"),
            ),
            serde_json_array(keys),
        )
    }
}

/// `(键, 值)` 两列的查询结果按键收成列表。整表扫时会多出别的键：调用方只按自己的键取，多的不碍事。
fn pairs(
    conn: &Connection,
    sql: &str,
    column: &str,
    keys: &[String],
) -> Result<HashMap<String, Vec<String>>, CoreError> {
    let mut out: HashMap<String, Vec<String>> = HashMap::new();
    if keys.is_empty() {
        return Ok(out);
    }
    let (sql, arg) = keyed(sql, column, keys);
    let mut stmt = conn.prepare_cached(&sql)?;
    let rows = stmt.query_map([arg], |r| {
        Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?))
    })?;
    for r in rows {
        let (k, v) = r?;
        out.entry(k).or_default().push(v);
    }
    Ok(out)
}

/// 补上行的标签、继承的标签、清单计数和项目进度：每种一次按 ID 批量的查询（GROUP BY），在 Rust 里合。
/// 和旧的每行相关子查询同一个口径：已删除的标签、关系、清单项不算；项目进度不含回收的、模板。
fn enrich(conn: &Connection, rows: &mut [Loaded]) -> Result<(), CoreError> {
    #[cfg(test)]
    FULL_ROWS.with(|c| c.set(c.get() + rows.len()));
    if rows.is_empty() {
        return Ok(());
    }
    add_tags(conn, rows)?;
    let ids: Vec<String> = rows.iter().map(|l| l.row.id.clone()).collect();
    let mut checklist: HashMap<String, (usize, usize)> = HashMap::new();
    let (sql, arg) = keyed(
        "SELECT item_id, COUNT(*), SUM(done) FROM checklist_items
         WHERE deleted_at IS NULL AND {keys} GROUP BY item_id",
        "item_id",
        &ids,
    );
    let mut stmt = conn.prepare_cached(&sql)?;
    for r in stmt.query_map([arg], |r| {
        Ok((
            r.get::<_, String>(0)?,
            r.get::<_, i64>(1)?,
            r.get::<_, i64>(2)?,
        ))
    })? {
        let (id, total, done) = r?;
        checklist.insert(id, (total as usize, done as usize));
    }
    let projects: Vec<String> = rows
        .iter()
        .filter(|l| l.project)
        .map(|l| l.row.id.clone())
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

/// 行上自己的标签和继承的标签（K4：所在领域——直接的，或项目所在的——的标签 + 所在项目的标签，
/// 去掉自己已有的），都按标签窗口的顺序。
fn add_tags(conn: &Connection, rows: &mut [Loaded]) -> Result<(), CoreError> {
    let rank = tag_rank(conn)?;
    let by_rank = |tags: &mut Vec<String>| {
        tags.sort_by_key(|t| rank.get(t).copied().unwrap_or(usize::MAX));
    };
    // 自己的标签；所在项目的标签也一起取（继承用），项目不一定在这批行里。
    let mut tagged: Vec<String> = rows.iter().map(|l| l.row.id.clone()).collect();
    tagged.extend(rows.iter().filter_map(|l| l.row.project_id.clone()));
    tagged.sort();
    tagged.dedup();
    let mut own = pairs(
        conn,
        "SELECT it.item_id, it.tag_id FROM item_tags it JOIN tags t ON t.id = it.tag_id
         WHERE it.deleted_at IS NULL AND t.deleted_at IS NULL AND {keys}",
        "it.item_id",
        &tagged,
    )?;
    own.values_mut().for_each(by_rank);
    let area_of = |l: &Loaded| l.row.area_id.clone().or_else(|| l.parent_area.clone());
    let mut areas: Vec<String> = rows.iter().filter_map(area_of).collect();
    areas.sort();
    areas.dedup();
    let area_tags = pairs(
        conn,
        "SELECT at.area_id, at.tag_id FROM area_tags at JOIN tags t ON t.id = at.tag_id
         WHERE at.deleted_at IS NULL AND t.deleted_at IS NULL AND {keys}",
        "at.area_id",
        &areas,
    )?;
    for l in rows.iter_mut() {
        let area = area_of(l);
        let r = &mut l.row;
        r.tag_ids = own.get(&r.id).cloned().unwrap_or_default();
        let mut inherited: Vec<String> = area
            .and_then(|a| area_tags.get(&a))
            .into_iter()
            .flatten()
            .chain(
                r.project_id
                    .as_ref()
                    .and_then(|p| own.get(p))
                    .into_iter()
                    .flatten(),
            )
            .filter(|t| !r.tag_ids.contains(t))
            .cloned()
            .collect();
        inherited.sort();
        inherited.dedup();
        by_rank(&mut inherited);
        r.inherited_tag_ids = inherited;
    }
    Ok(())
}

/// 项目的进度：项目 → (未完成, 已完成) 的任务数，不含已取消、回收的、模板和注。
fn project_progress(
    conn: &Connection,
    projects: &[String],
) -> Result<HashMap<String, (usize, usize)>, CoreError> {
    let mut out = HashMap::new();
    let sql = "SELECT project_id, SUM(status = 'open'), SUM(status = 'completed') FROM items
         WHERE project_id IS NOT NULL AND kind != 'note' AND {keys}
           AND trashed_at IS NULL AND deleted_at IS NULL AND is_template = 0
         GROUP BY project_id";
    if projects.is_empty() {
        return Ok(out);
    }
    let (sql, arg) = keyed(sql, "project_id", projects);
    let mut stmt = conn.prepare_cached(&sql)?;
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
                kind: r.get(1)?,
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
pub(crate) fn serde_json_array(ids: &[String]) -> String {
    serde_json::to_string(ids).expect("strings always serialize")
}

/// 一组项及其子项（项目改期、关闭或回收会改变子项的列表）此刻所在的视图。
/// 命令前后各取一次，差异就是受影响的视图。不存在的项没有条目。
pub(crate) fn membership_map(
    conn: &Connection,
    ids: &[String],
    today: Day,
) -> Result<HashMap<String, Vec<ViewKey>>, CoreError> {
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

pub(crate) fn members(
    conn: &Connection,
    key: &ViewKey,
    today: Day,
) -> Result<Vec<Loaded>, CoreError> {
    legacy!(members(conn, key, today));
    let (filter, arg) = candidates(key, today);
    select(conn, &filter, &arg, today, |l| {
        l.membership(today).contains(key)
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
    let m = l.membership(today);
    !m.is_empty()
        && !l.put_away()
        && !m.contains(&ViewKey::System(View::Trash))
        && !m.contains(&ViewKey::System(View::Logbook))
}

/// 全应用的标签视图（快速查找的标签结果）：活动的项里自己、所在项目或所在领域（直接的，或项目所在的）
/// 带 `tags` 里的一个的（SQL 只缩小候选，是否真的带由调用方按行上的标签再筛）；
/// 和全部活动的项出现过的标签（页面顶上的筛选条，N11 之前就是这个口径）。
pub(crate) fn tag_page(
    conn: &Connection,
    tags: &[String],
    today: Day,
) -> Result<(Vec<Loaded>, BTreeSet<String>), CoreError> {
    legacy!(tag_page(conn, tags, today));
    let rows = select(
        conn,
        "i.deleted_at IS NULL AND i.trashed_at IS NULL AND i.logged_at IS NULL
         AND (EXISTS(SELECT 1 FROM item_tags it WHERE it.item_id IN (i.id, i.project_id)
                       AND it.deleted_at IS NULL AND it.tag_id IN (SELECT value FROM json_each(?1)))
              OR EXISTS(SELECT 1 FROM area_tags at WHERE at.area_id = COALESCE(i.area_id, p.area_id)
                       AND at.deleted_at IS NULL AND at.tag_id IN (SELECT value FROM json_each(?1))))",
        &serde_json_array(tags),
        today,
        |l| active(l, today),
    )?;
    // 筛选条只要标签的集合，不要每行的顺序：活动的项自己的、所在项目的和所在领域的标签。
    let mut owners: BTreeSet<String> = BTreeSet::new();
    let mut areas: BTreeSet<String> = BTreeSet::new();
    for l in slim(
        conn,
        "i.deleted_at IS NULL AND i.trashed_at IS NULL AND i.logged_at IS NULL",
        "",
    )? {
        if !active(&l, today) {
            continue;
        }
        if let Some(a) = l.row.area_id.as_ref().or(l.parent_area.as_ref()) {
            areas.insert(a.clone());
        }
        owners.extend(l.row.project_id);
        owners.insert(l.row.id);
    }
    let mut shown = BTreeSet::new();
    for (sql, keep) in [
        (
            "SELECT it.item_id, it.tag_id FROM item_tags it JOIN tags t ON t.id = it.tag_id
             WHERE it.deleted_at IS NULL AND t.deleted_at IS NULL",
            &owners,
        ),
        (
            "SELECT at.area_id, at.tag_id FROM area_tags at JOIN tags t ON t.id = at.tag_id
             WHERE at.deleted_at IS NULL AND t.deleted_at IS NULL",
            &areas,
        ),
    ] {
        let mut stmt = conn.prepare_cached(sql)?;
        let pairs = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, String>(1)?)))?;
        for pair in pairs {
            let (owner, tag) = pair?;
            if keep.contains(&owner) {
                shown.insert(tag);
            }
        }
    }
    Ok((rows, shown))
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
            // 按关闭日（不是归档日）分组，组内按关闭时间倒序（§2.3）。
            rows.sort_by(|a, b| {
                b.closed_day
                    .cmp(&a.closed_day)
                    .then(b.closed_at.cmp(&a.closed_at))
                    .then_with(|| b.row.id.cmp(&a.row.id))
            });
            let mut groups: Vec<Section> = Vec::new();
            for l in rows {
                let day = l.row.closed_day.clone().unwrap_or_default();
                match groups.last_mut() {
                    Some(s) if s.kind == SectionKind::ClosedOn(day.clone()) => s.rows.push(l.row),
                    _ => groups.push(Section {
                        kind: SectionKind::ClosedOn(day),
                        rows: vec![l.row],
                    }),
                }
            }
            groups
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
/// 返回 组 → (排序键, 标题)；已删除的领域、项目不在里面。
fn group_order(conn: &Connection) -> Result<HashMap<ListKey, (GroupRank, String)>, CoreError> {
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
    let mut stmt = conn.prepare_cached(
        "SELECT id, title, area_id, sort_order FROM items WHERE kind = 'project' AND deleted_at IS NULL",
    )?;
    let projects: Vec<(String, String, Option<String>, f64)> = stmt
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)))?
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
    mut rows: Vec<Loaded>,
    view: View,
    today: Day,
) -> Result<Vec<Section>, CoreError> {
    sort_rows(&mut rows);
    let order = group_order(conn)?;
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
    for l in rows {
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
    let shown =
        |r: &ItemRow| r.kind != "project" || (view == View::Someday && !has_group.contains(&r.id));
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
    let order = group_order(conn)?;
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

/// 侧边栏：系统视图里未完成任务的数量、领域、可见项目和进度。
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
    let mut today_due = 0;
    // 垃圾箱视图的行数（N16）：任何状态的任务和项目，也有注；随项目进去的子项不单独成行。
    let trash_items = all
        .iter()
        .filter(|l| l.system_views(today).contains(&View::Trash))
        .count();
    for l in all
        .iter()
        .filter(|l| !l.project && !l.note && l.row.status == ItemStatus::Open)
    {
        for v in l.system_views(today) {
            counts[view_rank(v)].1 += 1;
            if v == View::Today && l.deadline.is_some_and(|d| d <= today) {
                today_due += 1;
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
    let order = group_order(conn)?;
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
    };
    if let ViewKey::List(l) = &key {
        ensure_list_exists(conn, l)?;
    }
    let rows = members(conn, &key, today)?;
    Ok(match list {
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
                    _ => true,
                })
                .collect();
            sort_rows(&mut rows);
            rows.into_iter()
                .map(|l| (l.row.id, Some(l.sort_order)))
                .collect()
        }
    })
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

/// 全部行此刻所在的视图：跨日前后各取一次（DayClock）。
pub(crate) fn all_memberships(
    conn: &Connection,
    day: Day,
) -> Result<HashMap<String, Vec<ViewKey>>, CoreError> {
    legacy!(all_memberships(conn, day));
    let mut map = HashMap::new();
    for l in slim(conn, "i.deleted_at IS NULL", "")? {
        map.insert(l.row.id.clone(), l.membership(day));
    }
    Ok(map)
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
