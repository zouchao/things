//! 领域命令（T03–T11、T21、§2.3）。每个命令一个写事务：校验期望版本 → 写入 → 记撤销组 →
//! 重算搜索投影 → 递增 revision；受影响的视图由命令前后的成员差异得出（design.md §2.1）。

use std::collections::HashMap;

use rusqlite::types::Value;
use rusqlite::{Connection, OptionalExtension};

use crate::date::Day;
use crate::domain::{
    CreateTarget, ItemStatus, ListKey, ListTarget, LogMode, NewTodo, Nudge, OrderList, ViewKey,
    WhenInput,
};
use crate::quick_entry;
use crate::store::{bump_revision, index_item, now_ms};
use crate::undo;
use crate::views::{self, parse_day};
use crate::{Command, CoreError, Expected, View};

/// 一次命令的结果：新建的 ID、改动的项与受影响的列表。`revision` 为 `None` 表示没有任何改动，
/// 事务不提交、不进撤销栈、不发通知。
pub(crate) struct Applied {
    pub(crate) created: Option<String>,
    pub(crate) ids: Vec<String>,
    pub(crate) views: Vec<View>,
    pub(crate) lists: Vec<ListKey>,
    pub(crate) revision: Option<u64>,
}

/// 排序值的最小间隔：插值比这更密时重排当前列表（design.md §3）。
const MIN_GAP: f64 = 1e-6;

pub(crate) struct Ctx<'a> {
    pub(crate) conn: &'a Connection,
    pub(crate) group: undo::Group,
    pub(crate) today: Day,
    pub(crate) now: i64,
    log_mode: LogMode,
    /// 本命令改动过的项，按首次改动的顺序。
    pub(crate) touched: Vec<String>,
    /// 直接新建或改动的领域、分组标题。
    pub(crate) lists: Vec<ListKey>,
    /// 成员推导看不出来、但内容变了的系统视图（重复规则改变了计划视图的预测行）。
    pub(crate) views: Vec<View>,
    /// 标签变了的领域（K4）：里面的项继承的标签跟着变，提交前把它们所在的视图加进通知。
    pub(crate) tagged_areas: Vec<String>,
}

impl<'a> Ctx<'a> {
    /// 系统维护（DayClock 补生成）也用这套写入工具；调用方不记录撤销组。
    pub(crate) fn new(conn: &'a Connection, label: &'static str, today: Day) -> Self {
        Ctx {
            conn,
            group: undo::Group::new(label),
            today,
            now: now_ms(),
            log_mode: LogMode::default(),
            touched: Vec::new(),
            lists: Vec::new(),
            views: Vec::new(),
            tagged_areas: Vec::new(),
        }
    }

    fn today(&self) -> String {
        self.today.to_string()
    }

    pub(crate) fn touch(&mut self, id: &str) -> Result<(), CoreError> {
        self.group.touch(self.conn, "items", id)?;
        if !self.touched.iter().any(|t| t == id) {
            self.touched.push(id.to_owned());
        }
        Ok(())
    }

    /// 改一行的若干列：值都没变时不写，版本号也不动；否则 `version + 1`、`updated_at = now`。
    pub(crate) fn set(&mut self, id: &str, cols: &[(&str, Value)]) -> Result<(), CoreError> {
        self.touch(id)?;
        crate::store::update_row(self.conn, "items", id, cols, self.now)?;
        Ok(())
    }

    pub(crate) fn item(&self, id: &str) -> Result<views::Loaded, CoreError> {
        let item = views::load_one(self.conn, id, self.today)?;
        if item.deleted() {
            return Err(CoreError::NotFound { id: id.to_owned() });
        }
        Ok(item)
    }

    pub(crate) fn next_sort(&self) -> Result<f64, CoreError> {
        Ok(self.conn.query_row(
            "SELECT COALESCE(MAX(sort_order), 0) + 1 FROM items",
            [],
            |r| r.get(0),
        )?)
    }
}

pub(crate) fn text(s: &str) -> Value {
    Value::Text(s.to_owned())
}

fn opt(s: Option<String>) -> Value {
    s.map(Value::Text).unwrap_or(Value::Null)
}

/// 已关闭未归档的项，按关闭时间：⇧⌘Y 要归档的就是这些。
fn pending_log(conn: &Connection) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE status != 'open' AND logged_at IS NULL
               AND deleted_at IS NULL ORDER BY closed_at, id",
        )?
        .query_map([], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// ⇧⌘Y 会不会让什么离开它的列表。垃圾箱里的项（和随项目进去的子项）不等在任何列表里，不算。
/// `closed_at IS NOT NULL` 就是已关闭（表约束），写成这样才能用 `items_by_log`。
pub(crate) fn has_unlogged(conn: &Connection) -> Result<bool, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT EXISTS (
               SELECT 1 FROM items i LEFT JOIN items p ON p.id = i.project_id
               WHERE i.logged_at IS NULL AND i.closed_at IS NOT NULL
                 AND i.deleted_at IS NULL AND i.trashed_at IS NULL AND p.trashed_at IS NULL)",
        )?
        .query_row([], |r| r.get(0))?)
}

/// 命令直接作用的已有项：命令前取它们（及项目的子项）的视图成员。
/// 预测行（`模板@期次`）不是库里的项，不算；命令新建的副本在 `touched` 里。
fn targets(command: &Command) -> Vec<String> {
    let mut ids = command_ids(command);
    ids.retain(|id| crate::repeat::forecast_key(id).is_none());
    ids
}

fn command_ids(command: &Command) -> Vec<String> {
    match command {
        Command::Edit { id, .. } => vec![id.clone()],
        Command::Complete { ids }
        | Command::Cancel { ids }
        | Command::Reopen { ids }
        | Command::SetWhen { ids, .. }
        | Command::ShiftWhen { ids, .. }
        | Command::SetDeadline { ids, .. }
        | Command::ClearDeadline { ids }
        | Command::ShiftDeadline { ids, .. }
        | Command::Move { ids, .. }
        | Command::Reorder { ids, .. }
        | Command::Nudge { ids, .. }
        | Command::Delete { ids }
        | Command::DeleteForever { ids }
        | Command::SetCompletionDate { ids, .. }
        | Command::SetCreationDate { ids, .. }
        | Command::Restore { ids, .. }
        | Command::JumpStart { ids, .. }
        | Command::SetReminder { ids, .. }
        | Command::ClearReminder { ids } => ids.clone(),
        Command::SetRepeat { id, .. }
        | Command::EditRepeat { id, .. }
        | Command::CreateNextOccurrence { id }
        | Command::SkipOccurrence { id, .. }
        | Command::CompleteOccurrence { id, .. }
        | Command::MaterialiseOccurrence { id, .. } => vec![id.clone()],
        Command::PauseRepeat { ids }
        | Command::ResumeRepeat { ids, .. }
        | Command::StopRepeat { ids }
        | Command::RescheduleRule { ids, .. } => ids.clone(),
        Command::Close { ids, .. }
        | Command::SetTags { ids, .. }
        | Command::ToggleTag { ids, .. }
        | Command::CreateTagOn { ids, .. }
        | Command::CreateProjectWith { ids, .. }
        | Command::CreateHeadingAt { ids, .. }
        | Command::ConvertTodo { ids }
        | Command::ConvertToNote { ids }
        | Command::ConvertToTodo { ids }
        | Command::Duplicate { ids } => ids.clone(),
        Command::DuplicateProject { id } | Command::ReorderProject { id, .. } => vec![id.clone()],
        Command::AddChecklist { item, .. } => vec![item.clone()],
        _ => Vec::new(),
    }
}

pub(crate) fn run(
    conn: &Connection,
    command: &Command,
    expected: &[Expected],
    today: Day,
    log_mode: LogMode,
) -> Result<Applied, CoreError> {
    for e in expected {
        let actual: Option<i64> = conn
            .query_row(
                "SELECT version FROM items WHERE id = ?1 AND deleted_at IS NULL",
                [&e.id],
                |r| r.get(0),
            )
            .optional()?;
        let actual = match actual {
            Some(v) => Some(v),
            None => crate::organize::heading_version(conn, &e.id)?,
        };
        match actual {
            None => return Err(CoreError::NotFound { id: e.id.clone() }),
            Some(v) if v != e.version => {
                return Err(CoreError::VersionConflict {
                    id: e.id.clone(),
                    expected: e.version,
                    actual: v,
                })
            }
            Some(_) => {}
        }
    }
    let ids = targets(command);
    crate::repeat::check(conn, command, &ids, today)?;
    // ⇧⌘Y 不带 ID：变更前成员要取将被归档的项，否则通知漏掉它们离开的今天、随时和项目。
    let watched = match command {
        Command::LogCompleted => pending_log(conn)?,
        Command::EmptyTrash => crate::organize::trash_contents(conn)?,
        Command::DeleteForever { ids } => crate::organize::delete_forever_items(conn, ids)?,
        Command::DeleteArea { id } => crate::containers::area_members(conn, id)?,
        Command::ArchiveHeading { id, .. } | Command::RestoreHeading { id } => {
            crate::organize::heading_notes(conn, id)?
        }
        _ => ids.clone(),
    };
    let before = views::membership_map(conn, &watched, today)?;
    let mut ctx = Ctx {
        conn,
        group: undo::Group::new(command.id()),
        today,
        now: now_ms(),
        log_mode,
        touched: Vec::new(),
        lists: Vec::new(),
        views: Vec::new(),
        tagged_areas: Vec::new(),
    };
    let created = apply(&mut ctx, command)?;
    let Ctx {
        group,
        touched,
        mut lists,
        views: mut extra_views,
        tagged_areas,
        ..
    } = ctx;
    if !tagged_areas.is_empty() {
        let (v, l) = views::area_reach(conn, &tagged_areas, today)?;
        extra_views.extend(v);
        lists.extend(l);
    }
    let mut all = ids.clone();
    all.extend(touched.iter().cloned());
    let after = views::membership_map(conn, &all, today)?;
    if !group.record(conn)? {
        return Ok(Applied {
            created: None,
            ids: Vec::new(),
            views: Vec::new(),
            lists: Vec::new(),
            revision: None,
        });
    }
    for id in &touched {
        index_item(conn, id)?;
    }
    for list in &lists {
        crate::store::index_list(conn, list)?;
    }
    let (mut views, lists) = views::affected([&before, &after], &lists);
    for v in extra_views {
        if !views.contains(&v) {
            views.push(v);
        }
    }
    views.sort_by_key(|v| views::view_rank(*v));
    // 通知里的 ID：命令参数在前（按参数顺序），其余随之改动的项（重排、新建）在后。
    let mut out = ids;
    for id in touched {
        if !out.contains(&id) {
            out.push(id);
        }
    }
    Ok(Applied {
        created,
        ids: out,
        views,
        lists,
        revision: Some(bump_revision(conn)?),
    })
}

pub(crate) fn apply(ctx: &mut Ctx<'_>, command: &Command) -> Result<Option<String>, CoreError> {
    match command {
        Command::CreateTodo { title } => create(
            ctx,
            "todo",
            &NewTodo {
                title: title.clone(),
                ..NewTodo::default()
            },
        ),
        Command::Create(new) => create(ctx, "todo", new),
        Command::CreateNote(new) => create(ctx, "note", new),
        Command::CreateProject { title, notes, area } => {
            if let Some(a) = area {
                views::ensure_list_exists(ctx.conn, &ListKey::Area(a.clone()))?;
            }
            let id = uuid::Uuid::now_v7().to_string();
            ctx.touch(&id)?;
            ctx.conn.execute(
                "INSERT INTO items (id, kind, title, notes, area_id, start_bucket, sort_order,
                                    created_at, updated_at)
                 VALUES (?1, 'project', ?2, ?3, ?4, 'anytime', ?5, ?6, ?6)",
                rusqlite::params![id, title, notes, area, ctx.next_sort()?, ctx.now],
            )?;
            Ok(Some(id))
        }
        Command::CreateArea { title } => {
            let id = uuid::Uuid::now_v7().to_string();
            ctx.group.touch(ctx.conn, "areas", &id)?;
            ctx.conn.execute(
                "INSERT INTO areas (id, title, sort_order, created_at, updated_at)
                 VALUES (?1, ?2, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM areas), ?3, ?3)",
                rusqlite::params![id, title, ctx.now],
            )?;
            ctx.lists.push(ListKey::Area(id.clone()));
            Ok(Some(id))
        }
        Command::CreateHeading { project, title } => {
            let p = ctx.item(project)?;
            if !p.project() {
                return Err(invalid(format!("`{project}` is not a project")));
            }
            let id = uuid::Uuid::now_v7().to_string();
            ctx.group.touch(ctx.conn, "headings", &id)?;
            ctx.conn.execute(
                "INSERT INTO headings (id, project_id, title, sort_order, created_at, updated_at)
                 VALUES (?1, ?2, ?3,
                         (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM headings WHERE project_id = ?2), ?4, ?4)",
                rusqlite::params![id, project, title, ctx.now],
            )?;
            ctx.lists.push(ListKey::Heading(id.clone()));
            ctx.lists.push(ListKey::Project(project.clone()));
            Ok(Some(id))
        }
        Command::CreateHeadingAt {
            project,
            title,
            before,
            ids,
        } => {
            let title = title.trim();
            if title.is_empty() {
                return Err(invalid("a heading needs a title".into()));
            }
            for id in ids {
                ctx.item(id)?;
            }
            let created = apply(
                ctx,
                &Command::CreateHeading {
                    project: project.clone(),
                    title: title.to_owned(),
                },
            )?;
            let Some(heading) = created.clone() else {
                return Ok(None);
            };
            // 新分组建在最后；有 `before` 时挪到它前面（只改分组顺序）。
            if let Some(before) = before {
                apply(
                    ctx,
                    &Command::ReorderHeading {
                        id: heading.clone(),
                        after: None,
                        before: Some(before.clone()),
                    },
                )?;
            }
            if !ids.is_empty() {
                apply(
                    ctx,
                    &Command::Move {
                        ids: ids.clone(),
                        to: ListTarget::Heading(heading),
                    },
                )?;
            }
            Ok(created)
        }
        Command::Edit { id, title, notes } => {
            ctx.item(id)?;
            let mut cols = Vec::new();
            if let Some(t) = title {
                cols.push(("title", text(t)));
            }
            if let Some(n) = notes {
                cols.push(("notes", text(n)));
            }
            if !cols.is_empty() {
                ctx.set(id, &cols)?;
            }
            Ok(None)
        }
        Command::SetWhen { ids, when } => {
            let today = ctx.today();
            let (bucket, date, evening) = match when {
                WhenInput::Today => ("dated", Some(today), 0),
                WhenInput::Evening => ("dated", Some(today), 1),
                WhenInput::Anytime => ("anytime", None, 0),
                WhenInput::Someday => ("someday", None, 0),
                WhenInput::On(d) => ("dated", Some(parse_day(d)?.to_string()), 0),
            };
            let same_day = match when {
                WhenInput::On(d) => Some(parse_day(d)?),
                _ => None,
            };
            let (ids, made) = crate::repeat::rows_to_date(ctx, ids, same_day)?;
            for id in &ids {
                ctx.item(id)?;
                let mut cols = vec![
                    ("start_bucket", text(bucket)),
                    ("start_date", opt(date.clone())),
                    ("evening", Value::Integer(evening)),
                ];
                // 提醒挂在 When 日期上：清除排期或改成某天时一并取消（§2.2、UX06）；改日期保留时刻（UX05）。
                if date.is_none() {
                    cols.push(("reminder_time", Value::Null));
                }
                ctx.set(id, &cols)?;
            }
            Ok(made)
        }
        Command::ShiftWhen { ids, step } => {
            let (ids, made) = crate::repeat::rows_to_date(ctx, ids, None)?;
            for id in &ids {
                let item = ctx.item(id)?;
                let base = item.start_day().unwrap_or(ctx.today);
                let date = base.add_days(step.days()).to_string();
                ctx.set(
                    id,
                    &[("start_bucket", text("dated")), ("start_date", text(&date))],
                )?;
            }
            Ok(made)
        }
        Command::SetDeadline { ids, deadline } => {
            let d = parse_day(deadline)?.to_string();
            let ids = without_notes(ctx, ids, "deadline")?;
            set_deadline(ctx, &ids, Some(d))?;
            Ok(None)
        }
        Command::ClearDeadline { ids } => {
            set_deadline(ctx, ids, None)?;
            Ok(None)
        }
        Command::ShiftDeadline { ids, step } => {
            for id in &without_notes(ctx, ids, "deadline")? {
                let item = ctx.item(id)?;
                let base = item.deadline_day().unwrap_or(ctx.today);
                set_deadline(
                    ctx,
                    std::slice::from_ref(id),
                    Some(base.add_days(step.days()).to_string()),
                )?;
            }
            Ok(None)
        }
        Command::Complete { ids } => close(ctx, ids, ItemStatus::Completed),
        Command::Cancel { ids } => close(ctx, ids, ItemStatus::Canceled),
        Command::Reopen { ids } => {
            for id in ids {
                ctx.item(id)?;
                ctx.set(
                    id,
                    &[
                        ("status", text("open")),
                        ("closed_at", Value::Null),
                        ("closed_day", Value::Null),
                        ("log_mode", Value::Null),
                        ("logged_at", Value::Null),
                    ],
                )?;
            }
            Ok(None)
        }
        Command::LogCompleted => {
            for id in pending_log(ctx.conn)? {
                ctx.set(&id, &[("logged_at", Value::Integer(ctx.now))])?;
            }
            Ok(None)
        }
        Command::CreateProjectWith { title, ids } => {
            let title = title.trim();
            if title.is_empty() {
                return Err(invalid("a new project needs a title".into()));
            }
            for id in ids {
                ctx.item(id)?;
            }
            let created = apply(
                ctx,
                &Command::CreateProject {
                    title: title.to_owned(),
                    notes: String::new(),
                    area: None,
                },
            )?;
            if let Some(project) = &created {
                apply(
                    ctx,
                    &Command::Move {
                        ids: ids.clone(),
                        to: ListTarget::Project(project.clone()),
                    },
                )?;
            }
            Ok(created)
        }
        Command::Move { ids, to } => {
            check_destination(ctx, to)?;
            for id in ids {
                let item = ctx.item(id)?;
                move_to(ctx, &item, to)?;
            }
            Ok(None)
        }
        Command::Reorder {
            ids,
            list,
            after,
            before,
        } => {
            for id in ids {
                ctx.item(id)?;
            }
            place(ctx, list, ids, after.as_deref(), before.as_deref())?;
            Ok(None)
        }
        Command::Nudge {
            ids,
            list,
            direction,
        } => {
            nudge(ctx, list, ids, *direction)?;
            Ok(None)
        }
        Command::Delete { ids } => {
            for id in ids {
                let trashed = ctx.item(id)?.row.trashed;
                ctx.touch(id)?;
                // 已在垃圾箱的不改回收时间。项目只标记自己：子项随项目不可见，恢复时原样回来。
                if !trashed {
                    ctx.set(id, &[("trashed_at", Value::Integer(ctx.now))])?;
                }
            }
            Ok(None)
        }
        Command::SetCompletionDate { ids, at, day } => {
            let d = parse_day(day)?.to_string();
            reject_areas(ctx.conn, ids)?;
            for id in ids {
                let item = ctx.item(id)?;
                if item.row.status == ItemStatus::Open {
                    return Err(invalid(format!(
                        "`{id}` is not completed; complete it before setting its completion date"
                    )));
                }
                // 关闭日跟着时间戳走：日志按它分组（§2.3）。是否已入日志不变。
                ctx.set(
                    id,
                    &[("closed_at", Value::Integer(*at)), ("closed_day", text(&d))],
                )?;
            }
            Ok(None)
        }
        Command::SetCreationDate { ids, at } => {
            reject_areas(ctx.conn, ids)?;
            for id in ids {
                ctx.item(id)?;
                ctx.set(id, &[("created_at", Value::Integer(*at))])?;
            }
            Ok(None)
        }
        Command::Restore { ids, to } => {
            if let Some(to) = to {
                check_destination(ctx, to)?;
            }
            let mut missing = Vec::new();
            for id in ids {
                let item = ctx.item(id)?;
                if !item.row.trashed {
                    return Err(invalid(format!("`{id}` is not in the trash")));
                }
                if to.is_none() && !home_exists(ctx.conn, &item)? {
                    missing.push(id.clone());
                }
            }
            if !missing.is_empty() {
                return Err(CoreError::RestoreTargetMissing { ids: missing });
            }
            for id in ids {
                if let Some(to) = to {
                    let item = ctx.item(id)?;
                    move_to(ctx, &item, to)?;
                }
                ctx.set(id, &[("trashed_at", Value::Null)])?;
                // 垃圾箱优先；恢复时重新判断是否已到归档日（§2.3）。
                let item = ctx.item(id)?;
                if item.row.status != ItemStatus::Open
                    && !item.row.logged
                    && item.log_mode() == Some(LogMode::NextDay)
                    && item.closed().is_some_and(|d| d < ctx.today)
                {
                    ctx.set(id, &[("logged_at", Value::Integer(ctx.now))])?;
                }
            }
            Ok(None)
        }
        Command::SetRepeat { .. }
        | Command::EditRepeat { .. }
        | Command::PauseRepeat { .. }
        | Command::ResumeRepeat { .. }
        | Command::StopRepeat { .. }
        | Command::CreateNextOccurrence { .. }
        | Command::SkipOccurrence { .. }
        | Command::CompleteOccurrence { .. }
        | Command::MaterialiseOccurrence { .. }
        | Command::RescheduleRule { .. } => crate::repeat::apply(ctx, command),
        Command::SetReminder { ids, time } => {
            if !crate::reminder::is_clock_time(time) {
                return Err(invalid(format!("`{time}` is not HH:MM")));
            }
            for id in &without_notes(ctx, ids, "reminder")? {
                let item = ctx.item(id)?;
                if item.template() {
                    return Err(invalid(format!(
                        "`{id}` is a repeating template; set the reminder on its rule"
                    )));
                }
                let mut cols = vec![("reminder_time", text(time))];
                // 提醒挂在 When 日期上：没有日期时同时安排到今天（ui-design §5.8）。
                // 开始日已经过去的项显示在今天视图里，提醒也按今天算；否则成了过去的时刻，永远不会触发。
                if item.start_day().is_none_or(|day| day < ctx.today) {
                    cols.push(("start_bucket", text("dated")));
                    cols.push(("start_date", text(&ctx.today())));
                    cols.push(("evening", Value::Integer(0)));
                }
                ctx.set(id, &cols)?;
            }
            Ok(None)
        }
        Command::ClearReminder { ids } => {
            for id in ids {
                ctx.item(id)?;
                ctx.set(id, &[("reminder_time", Value::Null)])?;
            }
            Ok(None)
        }
        Command::QuickEntry(input) => quick_entry::create(ctx, input),
        Command::JumpStart { ids, text } => {
            // 带时间时还要设提醒，所以本来就在那天的期次也落实。
            let (when, time) = crate::nlp_date::parse_when(text, &ctx.today())?;
            let same_day = match (&when, &time) {
                (crate::nlp_date::ParsedWhen::On(d), None) => Some(parse_day(d)?),
                _ => None,
            };
            let (ids, made) = crate::repeat::rows_to_date(ctx, ids, same_day)?;
            quick_entry::schedule(ctx, &ids, when, time.as_deref())?;
            Ok(made)
        }
        Command::CreateTodos {
            text,
            target,
            after,
        } => quick_entry::paste(ctx, text, target, after.as_deref()),
        Command::AddChecklist { .. }
        | Command::EditChecklist { .. }
        | Command::ToggleChecklist { .. }
        | Command::DeleteChecklist { .. }
        | Command::ReorderChecklist { .. }
        | Command::CreateTag { .. }
        | Command::RenameTag { .. }
        | Command::SetTagParent { .. }
        | Command::SetTagShortcut { .. }
        | Command::DeleteTag { .. }
        | Command::SetTags { .. }
        | Command::ToggleTag { .. }
        | Command::CreateTagOn { .. }
        | Command::MoveHeading { .. }
        | Command::ReorderHeading { .. }
        | Command::RenameHeading { .. }
        | Command::ArchiveHeading { .. }
        | Command::RestoreHeading { .. }
        | Command::ConvertHeading { .. }
        | Command::ConvertTodo { .. }
        | Command::ConvertToNote { .. }
        | Command::ConvertToTodo { .. }
        | Command::Close { .. }
        | Command::EmptyTrash
        | Command::DeleteForever { .. } => crate::organize::apply(ctx, command),
        Command::RenameArea { id, title } => {
            crate::containers::rename_area(ctx, id, title)?;
            Ok(None)
        }
        Command::DeleteArea { id } => {
            crate::containers::delete_area(ctx, id)?;
            Ok(None)
        }
        Command::ReorderArea { id, after, before } => {
            crate::containers::reorder_area(ctx, id, after.as_deref(), before.as_deref())?;
            Ok(None)
        }
        Command::ReorderProject {
            id,
            area,
            after,
            before,
        } => {
            crate::containers::reorder_project(
                ctx,
                id,
                area.as_deref(),
                after.as_deref(),
                before.as_deref(),
            )?;
            Ok(None)
        }
        Command::DuplicateProject { id } => crate::containers::duplicate_project(ctx, id).map(Some),
        Command::Duplicate { ids } => crate::containers::duplicate(ctx, ids),
        Command::Undo | Command::Redo => unreachable!("undo runs through Store::undo_step"),
    }
}

/// 录入命令（quick_entry.rs）在同一个事务、同一个撤销组里执行普通命令。
impl quick_entry::Sink for Ctx<'_> {
    fn conn(&self) -> &Connection {
        self.conn
    }

    fn today(&self) -> Day {
        self.today
    }

    fn run(&mut self, command: &Command) -> Result<Option<String>, CoreError> {
        apply(self, command)
    }

    fn set_reminder(&mut self, id: &str, time: Option<&str>) -> Result<(), CoreError> {
        // Jump Start 带时间：注只排日期，没有提醒（N31）。
        if self.item(id)?.note() {
            return Ok(());
        }
        self.set(id, &[("reminder_time", opt(time.map(str::to_owned)))])
    }
}

pub(crate) fn invalid(reason: String) -> CoreError {
    CoreError::Invalid { reason }
}

/// UX01：标题只有空白时存成空标题；标题和备注都空的新建不入库、不占撤销。
/// `kind`：`todo` 或 `note`（N31），除此之外两者的新建完全一样。
fn create(ctx: &mut Ctx<'_>, kind: &str, new: &NewTodo) -> Result<Option<String>, CoreError> {
    let title = if new.title.trim().is_empty() {
        ""
    } else {
        new.title.as_str()
    };
    if title.is_empty() && new.notes.trim().is_empty() {
        return Ok(None);
    }
    // 项目里选中分组标题再新建（G2）：界面传的是项目和分组 ID，等于在这个分组的最前面新建。
    let as_heading;
    let new = match (&new.target, &new.after) {
        (CreateTarget::Project(p), Some(h)) if heading_of_project(ctx.conn, h, p)? => {
            as_heading = NewTodo {
                target: CreateTarget::Heading(h.clone()),
                ..new.clone()
            };
            &as_heading
        }
        _ => new,
    };
    let today = ctx.today();
    let (mut bucket, mut date, mut evening) = ("anytime", None, 0);
    let (mut area, mut project, mut heading) = (None, None, None);
    match &new.target {
        CreateTarget::Inbox => bucket = "inbox",
        CreateTarget::Today => (bucket, date) = ("dated", Some(today)),
        CreateTarget::Evening => (bucket, date, evening) = ("dated", Some(today), 1),
        CreateTarget::Upcoming => {
            (bucket, date) = ("dated", Some(ctx.today.add_days(1).to_string()));
        }
        CreateTarget::On(day) => {
            (bucket, date) = ("dated", Some(views::parse_day(day)?.to_string()))
        }
        CreateTarget::Anytime => {}
        CreateTarget::Someday => bucket = "someday",
        CreateTarget::Area(a) => {
            views::ensure_list_exists(ctx.conn, &ListKey::Area(a.clone()))?;
            area = Some(a.clone());
        }
        CreateTarget::Project(p) => {
            if !ctx.item(p)?.project() {
                return Err(invalid(format!("`{p}` is not a project")));
            }
            project = Some(p.clone());
        }
        CreateTarget::Heading(h) => {
            project = Some(heading_project(ctx.conn, h)?);
            heading = Some(h.clone());
        }
    }
    // 在选中行下方新建：放进那一行所在的分组标题。
    if let (Some(after), CreateTarget::Project(_)) = (&new.after, &new.target) {
        heading = ctx.item(after)?.row.heading_id;
    }
    // 随时、某天按领域和项目分组（F1）：在某一组的行下面新建就进那个领域或项目。
    let mut group = None;
    if let (Some(after), CreateTarget::Anytime | CreateTarget::Someday) = (&new.after, &new.target)
    {
        let row = ctx.item(after)?.row;
        group = views::group_of(&row);
        if row.kind == "project" {
            area = row.area_id;
        } else {
            (area, project, heading) = (row.area_id, row.project_id, row.heading_id);
        }
    }
    let id = uuid::Uuid::now_v7().to_string();
    ctx.touch(&id)?;
    ctx.conn.execute(
        "INSERT INTO items (id, kind, title, notes, area_id, project_id, heading_id, start_bucket,
                            start_date, evening, sort_order, created_at, updated_at)
         VALUES (?1, ?12, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?11)",
        rusqlite::params![
            id,
            title,
            new.notes,
            area,
            project,
            heading,
            bucket,
            date,
            evening,
            ctx.next_sort()?,
            ctx.now,
            kind
        ],
    )?;
    if let Some(after) = &new.after {
        let list = match (&new.target, &heading) {
            (CreateTarget::Inbox, _) => Some(OrderList::Inbox),
            (CreateTarget::Today, _) => Some(OrderList::Today),
            (CreateTarget::Evening, _) => Some(OrderList::Evening),
            (CreateTarget::Anytime, _) => Some(OrderList::AnytimeGroup(group)),
            (CreateTarget::Someday, _) => Some(OrderList::SomedayGroup(group)),
            (CreateTarget::Area(a), _) => Some(OrderList::Area(a.clone())),
            (_, Some(h)) => Some(OrderList::Heading(h.clone())),
            (CreateTarget::Project(p), None) => Some(OrderList::Project(p.clone())),
            (CreateTarget::On(day), _) => Some(OrderList::On(day.clone())),
            // 计划按日期排，没有手动顺序。
            _ => None,
        };
        // 选中的是分组标题本身（G2，Things 的 ⌘N）：`after` 是分组 ID，新任务放在这个分组的最前面。
        let at_heading_top = matches!(&new.target, CreateTarget::Heading(h) if h == after);
        if let Some(list) = list {
            if at_heading_top {
                let first = views::ordered(ctx.conn, &list, ctx.today)?
                    .into_iter()
                    .map(|(x, _)| x)
                    .find(|x| *x != id);
                place(
                    ctx,
                    &list,
                    std::slice::from_ref(&id),
                    None,
                    first.as_deref(),
                )?;
            } else {
                place(ctx, &list, std::slice::from_ref(&id), Some(after), None)?;
            }
        }
    }
    Ok(Some(id))
}

/// 注没有完成状态、截止日、提醒（N31）：混选时跳过注、只作用在任务和项目上；选中的全是注时拒绝。
fn without_notes(ctx: &Ctx<'_>, ids: &[String], what: &str) -> Result<Vec<String>, CoreError> {
    let mut rest = Vec::with_capacity(ids.len());
    for id in ids {
        if !ctx.item(id)?.note() {
            rest.push(id.clone());
        }
    }
    match ids.first() {
        Some(id) if rest.is_empty() => Err(invalid(format!("`{id}` is a note; it has no {what}"))),
        _ => Ok(rest),
    }
}

fn set_deadline(
    ctx: &mut Ctx<'_>,
    ids: &[String],
    deadline: Option<String>,
) -> Result<(), CoreError> {
    for id in ids {
        ctx.item(id)?;
        // 收件箱项设截止日仍留在收件箱（Things，§2.2）：只有移进列表或排了日期才离开。
        ctx.set(id, &[("deadline", opt(deadline.clone()))])?;
    }
    Ok(())
}

/// 完成或取消：记录关闭时刻、关闭日和当时的入日志模式；立即模式同一事务入日志（§2.3）。
/// 已关闭的项不改：完成与取消互不覆盖，重开走 `Reopen`。
/// 领域是长期的，不能完成或取消（K4，Things：「areas are ongoing and can't be completed」）。
pub(crate) fn reject_areas(conn: &Connection, ids: &[String]) -> Result<(), CoreError> {
    let area: Option<String> = conn
        .query_row(
            "SELECT id FROM areas WHERE id IN (SELECT value FROM json_each(?1)) LIMIT 1",
            [views::serde_json_array(ids)],
            |r| r.get(0),
        )
        .optional()?;
    match area {
        Some(a) => Err(invalid(format!(
            "`{a}` is an area; areas are ongoing and cannot be completed or canceled"
        ))),
        None => Ok(()),
    }
}

pub(crate) fn close(
    ctx: &mut Ctx<'_>,
    ids: &[String],
    status: ItemStatus,
) -> Result<Option<String>, CoreError> {
    reject_areas(ctx.conn, ids)?;
    for id in &without_notes(ctx, ids, "completion state")? {
        let item = ctx.item(id)?;
        // 勾选模板等于完成最近一期，模板本身不关闭（design.md §4.3）。
        if item.template() {
            if status == ItemStatus::Completed {
                crate::repeat::complete_template(ctx, id)?;
            }
            continue;
        }
        if item.row.status != ItemStatus::Open {
            continue;
        }
        let logged = if ctx.log_mode == LogMode::Immediate {
            Value::Integer(ctx.now)
        } else {
            Value::Null
        };
        ctx.set(
            id,
            &[
                ("status", text(status.as_str())),
                ("closed_at", Value::Integer(ctx.now)),
                ("closed_day", text(&ctx.today())),
                ("log_mode", text(ctx.log_mode.as_str())),
                ("logged_at", logged),
            ],
        )?;
        crate::repeat::after_close(ctx, &item, status)?;
    }
    Ok(None)
}

/// `id` 是项目 `project` 里一个未删除的分组标题。
fn heading_of_project(conn: &Connection, id: &str, project: &str) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM headings WHERE id = ?1 AND project_id = ?2 AND deleted_at IS NULL)",
        [id, project],
        |r| r.get(0),
    )?)
}

pub(crate) fn heading_project(conn: &Connection, heading: &str) -> Result<String, CoreError> {
    conn.query_row(
        "SELECT project_id FROM headings WHERE id = ?1 AND deleted_at IS NULL",
        [heading],
        |r| r.get(0),
    )
    .optional()?
    .ok_or_else(|| CoreError::NotFound {
        id: heading.to_owned(),
    })
}

/// 目标列表存在且可用：回收或删除的项目不能再放东西进去。
fn check_destination(ctx: &Ctx<'_>, to: &ListTarget) -> Result<(), CoreError> {
    match to {
        ListTarget::Inbox | ListTarget::NoList => Ok(()),
        ListTarget::Area(a) => views::ensure_list_exists(ctx.conn, &ListKey::Area(a.clone())),
        ListTarget::Project(p) => {
            let item = ctx.item(p)?;
            if !item.project() || item.row.trashed {
                return Err(CoreError::NotFound { id: p.clone() });
            }
            Ok(())
        }
        ListTarget::Heading(h) => {
            let p = heading_project(ctx.conn, h)?;
            check_destination(ctx, &ListTarget::Project(p))
        }
    }
}

/// 移动到另一个列表，放在末尾。移入领域或项目且没有排期时改为随时（§2.2）。
pub(crate) fn move_to(
    ctx: &mut Ctx<'_>,
    item: &views::Loaded,
    to: &ListTarget,
) -> Result<(), CoreError> {
    let id = item.row.id.clone();
    let is_project = item.project();
    let inbox = item.row.when == crate::When::Inbox;
    let unfiled = |cols: &mut Vec<(&str, Value)>| {
        if inbox {
            cols.push(("start_bucket", text("anytime")));
        }
    };
    let mut cols: Vec<(&str, Value)> = match to {
        ListTarget::Inbox => {
            if is_project {
                return Err(invalid("a project cannot go to the inbox".into()));
            }
            vec![
                ("area_id", Value::Null),
                ("project_id", Value::Null),
                ("heading_id", Value::Null),
                ("start_bucket", text("inbox")),
                ("start_date", Value::Null),
                ("evening", Value::Integer(0)),
                ("reminder_time", Value::Null),
            ]
        }
        ListTarget::NoList => vec![
            ("area_id", Value::Null),
            ("project_id", Value::Null),
            ("heading_id", Value::Null),
        ],
        ListTarget::Area(a) => {
            let mut c = vec![
                ("project_id", Value::Null),
                ("heading_id", Value::Null),
                ("area_id", text(a)),
            ];
            unfiled(&mut c);
            c
        }
        ListTarget::Project(p) | ListTarget::Heading(p) if is_project => {
            return Err(invalid(format!("project `{id}` cannot move into `{p}`")));
        }
        ListTarget::Project(p) => {
            let mut c = vec![
                ("area_id", Value::Null),
                ("heading_id", Value::Null),
                ("project_id", text(p)),
            ];
            unfiled(&mut c);
            c
        }
        ListTarget::Heading(h) => {
            let p = heading_project(ctx.conn, h)?;
            let mut c = vec![
                ("area_id", Value::Null),
                ("project_id", text(&p)),
                ("heading_id", text(h)),
            ];
            unfiled(&mut c);
            c
        }
    };
    let same_place = match to {
        ListTarget::Area(a) => item.row.area_id.as_deref() == Some(a),
        ListTarget::Project(p) => {
            item.row.project_id.as_deref() == Some(p) && item.row.heading_id.is_none()
        }
        ListTarget::Heading(h) => item.row.heading_id.as_deref() == Some(h),
        _ => false,
    };
    if !same_place
        && matches!(
            to,
            ListTarget::Area(_) | ListTarget::Project(_) | ListTarget::Heading(_)
        )
    {
        cols.push(("sort_order", Value::Real(ctx.next_sort()?)));
    }
    ctx.set(&id, &cols)
}

/// 回收前的归属还在（UX08）：项目未回收、未删除；分组标题、领域未删除。
fn home_exists(conn: &Connection, item: &views::Loaded) -> Result<bool, CoreError> {
    let r = &item.row;
    if let Some(p) = &r.project_id {
        let ok: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1 AND kind = 'project'
               AND trashed_at IS NULL AND deleted_at IS NULL)",
            [p],
            |row| row.get(0),
        )?;
        if !ok {
            return Ok(false);
        }
    }
    if let Some(h) = &r.heading_id {
        let ok: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM headings WHERE id = ?1 AND deleted_at IS NULL)",
            [h],
            |row| row.get(0),
        )?;
        if !ok {
            return Ok(false);
        }
    }
    if let Some(a) = &r.area_id {
        let ok: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM areas WHERE id = ?1 AND deleted_at IS NULL)",
            [a],
            |row| row.get(0),
        )?;
        if !ok {
            return Ok(false);
        }
    }
    Ok(true)
}

fn order_column(list: &OrderList) -> &'static str {
    match list {
        OrderList::Today | OrderList::Evening => "today_order",
        _ => "sort_order",
    }
}

/// 把 `ids` 按给定顺序放在相邻两行 `after` 与 `before` 之间（design.md §3：界面只传相邻 ID）。
/// 两个都不传表示放到末尾。邻居不在列表里或不相邻说明界面的视图已过期，返回冲突。
/// 今天的两组用独立的 `today_order`，不影响项目内顺序（T08）；拖进今晚即设为今晚。
pub(crate) fn place(
    ctx: &mut Ctx<'_>,
    list: &OrderList,
    ids: &[String],
    after: Option<&str>,
    before: Option<&str>,
) -> Result<(), CoreError> {
    if ids.is_empty() {
        return Ok(());
    }
    for id in ids {
        if after == Some(id.as_str()) || before == Some(id.as_str()) {
            return Err(invalid(format!("`{id}` cannot be its own neighbour")));
        }
    }
    match list {
        OrderList::Evening => {
            for id in ids {
                ctx.set(
                    id,
                    &[
                        ("start_bucket", text("dated")),
                        ("start_date", text(&ctx.today())),
                        ("evening", Value::Integer(1)),
                    ],
                )?;
            }
        }
        OrderList::Today => {
            for id in ids {
                let item = ctx.item(id)?;
                let in_today = item
                    .membership(ctx.today)
                    .contains(&ViewKey::System(View::Today));
                if !in_today || item.start_day() == Some(ctx.today) {
                    ctx.set(
                        id,
                        &[
                            ("start_bucket", text("dated")),
                            ("start_date", text(&ctx.today())),
                            ("evening", Value::Integer(0)),
                        ],
                    )?;
                }
            }
        }
        OrderList::On(day) => {
            // 别的列表拖来的（N34）：改成这一天。已经在这一天的（含只按截止日在这里的）只排序。
            let day = views::parse_day(day)?;
            for id in ids {
                if !ctx.item(id)?.is_on(day, ctx.today) {
                    ctx.set(
                        id,
                        &[
                            ("start_bucket", text("dated")),
                            ("start_date", text(&day.to_string())),
                            ("evening", Value::Integer(0)),
                        ],
                    )?;
                }
            }
        }
        OrderList::AnytimeGroup(group) | OrderList::SomedayGroup(group) => {
            // 从别的组拖进来（F1）：先移到这个领域或项目，再在组内排序。同一个命令、同一个撤销组。
            for id in ids {
                let item = ctx.item(id)?;
                if views::group_of(&item.row) != *group {
                    let to = match group {
                        None => ListTarget::NoList,
                        Some(ListKey::Area(a)) => ListTarget::Area(a.clone()),
                        Some(ListKey::Project(p)) => ListTarget::Project(p.clone()),
                        Some(ListKey::Heading(h)) => ListTarget::Heading(h.clone()),
                    };
                    move_to(ctx, &item, &to)?;
                }
            }
        }
        OrderList::Heading(h) => {
            // 项目里拖进另一个分组（G2，分组还没有任务时也一样），或从别的窗口拖进来（N3）：
            // 先移进这个分组，再在组内排序。
            for id in ids {
                let item = ctx.item(id)?;
                if item.row.heading_id.as_deref() != Some(h) {
                    move_to(ctx, &item, &ListTarget::Heading(h.clone()))?;
                }
            }
        }
        OrderList::Project(p) => {
            // 从分组拖到项目顶部不带分组的那一组：离开分组。别的列表拖来的（N3）：移进这个项目。
            for id in ids {
                let item = ctx.item(id)?;
                if item.row.project_id.as_deref() != Some(p) || item.row.heading_id.is_some() {
                    move_to(ctx, &item, &ListTarget::Project(p.clone()))?;
                }
            }
        }
        OrderList::Inbox | OrderList::Area(_) => {
            // 别的窗口拖来的（N3）：和移动菜单一样移到收件箱或领域（领域里不在项目中）。
            let (key, to) = match list {
                OrderList::Inbox => (ViewKey::System(View::Inbox), ListTarget::Inbox),
                OrderList::Area(a) => (
                    ViewKey::List(ListKey::Area(a.clone())),
                    ListTarget::Area(a.clone()),
                ),
                _ => unreachable!(),
            };
            for id in ids {
                let item = ctx.item(id)?;
                if !item.membership(ctx.today).contains(&key) {
                    move_to(ctx, &item, &to)?;
                }
            }
        }
        _ => {}
    }
    if let OrderList::Anytime
    | OrderList::AnytimeGroup(_)
    | OrderList::Someday
    | OrderList::SomedayGroup(_) = list
    {
        // 别的窗口拖来的（N3）：不在随时（或某天）里的先改成随时（或某天），和日期命令一样清掉提醒。
        let (view, bucket) = match list {
            OrderList::Anytime | OrderList::AnytimeGroup(_) => (View::Anytime, "anytime"),
            _ => (View::Someday, "someday"),
        };
        for id in ids {
            let item = ctx.item(id)?;
            if !item.membership(ctx.today).contains(&ViewKey::System(view)) {
                ctx.set(
                    id,
                    &[
                        ("start_bucket", text(bucket)),
                        ("start_date", Value::Null),
                        ("evening", Value::Integer(0)),
                        ("reminder_time", Value::Null),
                    ],
                )?;
            }
        }
    }
    let order = views::ordered(ctx.conn, list, ctx.today)?;
    for id in ids {
        if !order.iter().any(|(x, _)| x == id) {
            return Err(invalid(format!("`{id}` is not in this list")));
        }
    }
    let mut rest: Vec<(String, Option<f64>)> = order
        .into_iter()
        .filter(|(x, _)| !ids.contains(x))
        .collect();
    let pos = |rest: &[(String, Option<f64>)], id: &str| rest.iter().position(|(x, _)| x == id);
    let (lo, hi) = match (after, before) {
        (None, None) => (rest.len().checked_sub(1), None),
        (Some(a), None) => {
            let i = pos(&rest, a).ok_or_else(|| conflict(a))?;
            (Some(i), (i + 1 < rest.len()).then_some(i + 1))
        }
        (None, Some(b)) => {
            let j = pos(&rest, b).ok_or_else(|| conflict(b))?;
            (j.checked_sub(1), Some(j))
        }
        (Some(a), Some(b)) => {
            let i = pos(&rest, a).ok_or_else(|| conflict(a))?;
            let j = pos(&rest, b).ok_or_else(|| conflict(b))?;
            if j != i + 1 {
                return Err(conflict(b));
            }
            (Some(i), Some(j))
        }
    };
    let column = order_column(list);
    let n = ids.len() as f64;
    let gap_ok = |rest: &[(String, Option<f64>)]| {
        let lo_v = lo.and_then(|i| rest[i].1);
        let hi_v = hi.and_then(|j| rest[j].1);
        let needs =
            lo.is_some_and(|i| rest[i].1.is_none()) || hi.is_some_and(|j| rest[j].1.is_none());
        !needs
            && match (lo_v, hi_v) {
                (Some(l), Some(h)) => (h - l) / (n + 1.0) > MIN_GAP,
                _ => true,
            }
    };
    if !gap_ok(&rest) {
        // 精度不足或今天组里还有没排过的行：只重排当前列表，保持显示顺序。
        for (k, (id, value)) in rest.iter_mut().enumerate() {
            let v = (k + 1) as f64;
            ctx.set(id, &[(column, Value::Real(v))])?;
            *value = Some(v);
        }
    }
    let lo_v = lo.and_then(|i| rest[i].1);
    let hi_v = hi.and_then(|j| rest[j].1);
    let (start, step) = match (lo_v, hi_v) {
        (Some(l), Some(h)) => (l, (h - l) / (n + 1.0)),
        (Some(l), None) => (l, 1.0),
        (None, Some(h)) => (h - n - 1.0, 1.0),
        (None, None) => (0.0, 1.0),
    };
    for (k, id) in ids.iter().enumerate() {
        let v = start + step * (k + 1) as f64;
        ctx.set(id, &[(column, Value::Real(v))])?;
    }
    Ok(())
}

pub(crate) fn conflict(id: &str) -> CoreError {
    CoreError::Conflict { id: id.to_owned() }
}

/// ⌘↑ ⌘↓ ⌥⌘↑ ⌥⌘↓：选中项作为一块挪一格或挪到两端，保持彼此的显示顺序。
fn nudge(ctx: &mut Ctx<'_>, list: &OrderList, ids: &[String], dir: Nudge) -> Result<(), CoreError> {
    for id in ids {
        ctx.item(id)?;
    }
    let order: Vec<String> = views::ordered(ctx.conn, list, ctx.today)?
        .into_iter()
        .map(|(id, _)| id)
        .collect();
    let picked: Vec<String> = order.iter().filter(|x| ids.contains(x)).cloned().collect();
    if picked.len() != ids.len() {
        let stray = ids
            .iter()
            .find(|id| !order.contains(id))
            .expect("one is missing");
        return Err(invalid(format!("`{stray}` is not in this list")));
    }
    let rest: Vec<&String> = order.iter().filter(|x| !ids.contains(x)).collect();
    let first = order.iter().position(|x| ids.contains(x)).unwrap_or(0);
    let last = order.iter().rposition(|x| ids.contains(x)).unwrap_or(0);
    let (after, before) = match dir {
        Nudge::Up => {
            if first == 0 {
                return Ok(());
            }
            let prev = &order[first - 1];
            let j = rest
                .iter()
                .position(|x| *x == prev)
                .expect("prev is not picked");
            (
                j.checked_sub(1).map(|i| rest[i].clone()),
                Some(prev.clone()),
            )
        }
        Nudge::Down => {
            if last + 1 >= order.len() {
                return Ok(());
            }
            let next = &order[last + 1];
            let i = rest
                .iter()
                .position(|x| *x == next)
                .expect("next is not picked");
            (Some(next.clone()), rest.get(i + 1).map(|x| (*x).clone()))
        }
        Nudge::Top => (None, rest.first().map(|x| (*x).clone())),
        Nudge::Bottom => (rest.last().map(|x| (*x).clone()), None),
    };
    if after.is_none() && before.is_none() {
        return Ok(());
    }
    place(ctx, list, &picked, after.as_deref(), before.as_deref())
}

/// DayClock 的补归档：`next_day` 模式、关闭日早于今天的未归档项。系统维护，不进撤销栈。
pub(crate) fn archive_due(conn: &Connection, today: Day) -> Result<Vec<String>, CoreError> {
    let now = now_ms();
    let mut ids = archivable(conn, today)?;
    for id in &ids {
        crate::store::update_row(
            conn,
            "items",
            id,
            &[("logged_at", Value::Integer(now))],
            now,
        )?;
    }
    ids.sort();
    Ok(ids)
}

/// 到 `today` 该补归档的项。`closed_at IS NOT NULL` 是关闭日非空的另一半（表约束），
/// 写上才能用 `items_by_log` 跳过全部未关闭的行。
pub(crate) fn archivable(conn: &Connection, today: Day) -> Result<Vec<String>, CoreError> {
    let mut stmt = conn.prepare_cached(
        "SELECT id FROM items
         WHERE log_mode = 'next_day' AND logged_at IS NULL AND closed_at IS NOT NULL
           AND closed_day < ?1 AND deleted_at IS NULL",
    )?;
    let ids = stmt.query_map([today.to_string()], |r| r.get(0))?;
    Ok(ids.collect::<Result<_, _>>()?)
}

/// 删除前的影响：选中项、随项目回收的子任务与分组标题（UX07）。只读。
pub(crate) fn delete_preview(
    conn: &Connection,
    ids: &[String],
    today: Day,
) -> Result<crate::DeletePreview, CoreError> {
    let mut preview = crate::DeletePreview::default();
    let mut seen: HashMap<String, ()> = HashMap::new();
    // 领域（L2）：数它里面的项目（连同子项）和直接的任务。
    let mut expanded = Vec::new();
    for id in ids {
        if views::ensure_list_exists(conn, &ListKey::Area(id.clone())).is_ok() {
            expanded.extend(crate::containers::area_members(conn, id)?);
        } else {
            expanded.push(id.clone());
        }
    }
    for id in &expanded {
        let item = views::load_one(conn, id, today)?;
        if item.deleted() {
            return Err(CoreError::NotFound { id: id.clone() });
        }
        if seen.insert(id.clone(), ()).is_none() {
            preview.items += 1;
        }
        if item.project() {
            let children: Vec<String> = conn
                .prepare_cached(
                    "SELECT id FROM items WHERE project_id = ?1 AND deleted_at IS NULL AND trashed_at IS NULL",
                )?
                .query_map([id], |r| r.get(0))?
                .collect::<Result<_, _>>()?;
            for c in children {
                if seen.insert(c, ()).is_none() {
                    preview.items += 1;
                }
            }
            preview.headings += conn.query_row(
                "SELECT COUNT(*) FROM headings WHERE project_id = ?1 AND deleted_at IS NULL",
                [id],
                |r| r.get::<_, i64>(0),
            )? as usize;
        }
    }
    Ok(preview)
}
