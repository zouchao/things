//! 组织（C3）：清单（T15）、标签（T16）、分组标题（T07、design.md §4.9）、
//! 关闭项目时的剩余子项（requirements.md §2.3 末尾）、清空垃圾箱（T21）、列表页的标签筛选与
//! 隐藏以后的项（T26d）、粘贴列表变成清单（ui-design.md §5.19）。
//!
//! 写命令都在 `ops::run` 的同一个事务和撤销组里执行。清单和标签的改动会给所属任务的
//! `version` 加一：任务行的「2/5」和标签跟着刷新，撤销时任务也在撤销组里，搜索投影随之重算。

use rusqlite::types::Value;
use rusqlite::{params, Connection, OptionalExtension};

use crate::date::Day;
use crate::domain::{
    ChecklistRow, DeletePreview, HeadingRow, ItemStatus, ListKey, ListPage, ListQuery, PageKey,
    PasteTarget, Remaining, SearchPage, Section, SectionKind, TagRow, TagState, ViewKey, When,
};
use crate::ops::{close, conflict, heading_project, invalid, text, Ctx};
use crate::store::index_tag;
use crate::views;
use crate::View;
use crate::{Command, CoreError};

/// 排序值的最小间隔：插值比这更密时重排整个清单或项目的分组标题（与 ops 的 MIN_GAP 一致）。
const MIN_GAP: f64 = 1e-6;

pub(crate) fn apply(ctx: &mut Ctx<'_>, command: &Command) -> Result<Option<String>, CoreError> {
    match command {
        Command::AddChecklist {
            item,
            after,
            titles,
        } => add_checklist(ctx, item, after.as_deref(), titles),
        Command::EditChecklist { id, title } => {
            let title = title.trim();
            if title.is_empty() {
                return Err(invalid("a checklist item needs a title".into()));
            }
            let item = checklist_owner(ctx.conn, id)?;
            set_row(ctx, "checklist_items", id, &[("title", text(title))])?;
            bump_item(ctx, &item)?;
            Ok(None)
        }
        Command::ToggleChecklist { id } => {
            let item = checklist_owner(ctx.conn, id)?;
            // 模板内清单不可勾选（requirements §2.4）：模板决定未来副本，副本从未勾选开始。
            if in_template(ctx.conn, &item)? {
                return Err(invalid(format!(
                    "`{item}` is a repeat template; check items on its copies"
                )));
            }
            let done: bool = ctx.conn.query_row(
                "SELECT done FROM checklist_items WHERE id = ?1",
                [id],
                |r| r.get(0),
            )?;
            set_row(
                ctx,
                "checklist_items",
                id,
                &[("done", Value::Integer(i64::from(!done)))],
            )?;
            bump_item(ctx, &item)?;
            Ok(None)
        }
        Command::DeleteChecklist { id } => {
            let item = checklist_owner(ctx.conn, id)?;
            set_row(
                ctx,
                "checklist_items",
                id,
                &[("deleted_at", Value::Integer(ctx.now))],
            )?;
            bump_item(ctx, &item)?;
            Ok(None)
        }
        Command::ReorderChecklist { id, after, before } => {
            let item = checklist_owner(ctx.conn, id)?;
            let order = checklist_order(ctx.conn, &item)?;
            reorder(
                ctx,
                "checklist_items",
                order,
                id,
                after.as_deref(),
                before.as_deref(),
            )?;
            bump_item(ctx, &item)?;
            Ok(None)
        }
        Command::CreateTag { title, parent } => {
            let title = tag_title(ctx.conn, title, None)?;
            if let Some(p) = parent {
                check_parent(ctx.conn, None, p)?;
            }
            let id = uuid::Uuid::now_v7().to_string();
            ctx.group.touch(ctx.conn, "tags", &id)?;
            ctx.conn.execute(
                "INSERT INTO tags (id, title, parent_id, sort_order, created_at, updated_at)
                 VALUES (?1, ?2, ?3, (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM tags), ?4, ?4)",
                params![id, title, parent, ctx.now],
            )?;
            index_tag(ctx.conn, &id)?;
            Ok(Some(id))
        }
        Command::RenameTag { id, title } => {
            live_tag(ctx.conn, id)?;
            let title = tag_title(ctx.conn, title, Some(id))?;
            set_row(ctx, "tags", id, &[("title", text(&title))])?;
            index_tag(ctx.conn, id)?;
            for item in tagged_items(ctx.conn, std::slice::from_ref(id))? {
                bump_item(ctx, &item)?;
            }
            Ok(None)
        }
        Command::SetTagParent { id, parent } => {
            live_tag(ctx.conn, id)?;
            if let Some(p) = parent {
                check_parent(ctx.conn, Some(id), p)?;
            }
            set_row(
                ctx,
                "tags",
                id,
                &[(
                    "parent_id",
                    parent.clone().map(Value::Text).unwrap_or(Value::Null),
                )],
            )?;
            Ok(None)
        }
        Command::SetTagShortcut { id, shortcut } => {
            live_tag(ctx.conn, id)?;
            let value = match shortcut {
                None => Value::Null,
                Some(s) => {
                    let s = s.to_lowercase();
                    if s.chars().count() != 1 || s.trim().is_empty() {
                        return Err(invalid(format!(
                            "a tag shortcut is one character, got `{s}`"
                        )));
                    }
                    let taken: bool = ctx.conn.query_row(
                        "SELECT EXISTS(SELECT 1 FROM tags WHERE shortcut = ?1 AND id != ?2
                           AND deleted_at IS NULL)",
                        params![s, id],
                        |r| r.get(0),
                    )?;
                    if taken {
                        return Err(invalid(format!("shortcut `{s}` is used by another tag")));
                    }
                    Value::Text(s)
                }
            };
            set_row(ctx, "tags", id, &[("shortcut", value)])?;
            Ok(None)
        }
        Command::DeleteTag { id } => {
            live_tag(ctx.conn, id)?;
            // 父标签连同子标签一起删除；打过这些标签的项去掉标签。软删除，撤销原样回来。
            let mut doomed = vec![id.clone()];
            doomed.extend(
                ctx.conn
                    .prepare("SELECT id FROM tags WHERE parent_id = ?1 AND deleted_at IS NULL")?
                    .query_map([id], |r| r.get::<_, String>(0))?
                    .collect::<Result<Vec<_>, _>>()?,
            );
            let items = tagged_items(ctx.conn, &doomed)?;
            for tag in &doomed {
                let links: Vec<String> = ctx
                    .conn
                    .prepare("SELECT id FROM item_tags WHERE tag_id = ?1 AND deleted_at IS NULL")?
                    .query_map([tag], |r| r.get(0))?
                    .collect::<Result<_, _>>()?;
                for link in links {
                    set_row(
                        ctx,
                        "item_tags",
                        &link,
                        &[("deleted_at", Value::Integer(ctx.now))],
                    )?;
                }
                let area_links: Vec<(String, String)> = ctx
                    .conn
                    .prepare(
                        "SELECT id, area_id FROM area_tags WHERE tag_id = ?1 AND deleted_at IS NULL",
                    )?
                    .query_map([tag], |r| Ok((r.get(0)?, r.get(1)?)))?
                    .collect::<Result<_, _>>()?;
                for (link, area) in area_links {
                    set_row(
                        ctx,
                        "area_tags",
                        &link,
                        &[("deleted_at", Value::Integer(ctx.now))],
                    )?;
                    ctx.tagged_areas.push(area);
                }
                set_row(ctx, "tags", tag, &[("deleted_at", Value::Integer(ctx.now))])?;
                index_tag(ctx.conn, tag)?;
            }
            for item in items {
                bump_item(ctx, &item)?;
            }
            Ok(None)
        }
        Command::CreateTagOn { title, ids } => {
            for id in ids {
                taggable(ctx, id)?;
            }
            let created = apply(
                ctx,
                &Command::CreateTag {
                    title: title.clone(),
                    parent: None,
                },
            )?;
            if let Some(tag) = &created {
                set_tags(ctx, ids, std::slice::from_ref(tag), &[])?;
            }
            Ok(created)
        }
        Command::SetTags { ids, add, remove } => {
            set_tags(ctx, ids, add, remove)?;
            Ok(None)
        }
        Command::ToggleTag { ids, tag } => {
            live_tag(ctx.conn, tag)?;
            let mut all_have = !ids.is_empty();
            for id in ids {
                let table = taggable(ctx, id)?;
                all_have &= has_tag(ctx.conn, table, id, tag)?;
            }
            let one = std::slice::from_ref(tag);
            if all_have {
                set_tags(ctx, ids, &[], one)?;
            } else {
                set_tags(ctx, ids, one, &[])?;
            }
            Ok(None)
        }
        Command::ReorderHeading { id, after, before } => {
            let h = live_heading(ctx.conn, id)?;
            let order = heading_order(ctx.conn, &h.project_id)?;
            if !order.iter().any(|(x, _)| x == id) {
                return Err(invalid(format!("heading `{id}` is archived")));
            }
            reorder(
                ctx,
                "headings",
                order,
                id,
                after.as_deref(),
                before.as_deref(),
            )?;
            heading_lists(ctx, id, &h.project_id);
            Ok(None)
        }
        Command::RenameHeading { id, title } => {
            let h = live_heading(ctx.conn, id)?;
            let title = title.trim();
            if title.is_empty() {
                return Err(invalid("a heading needs a title".into()));
            }
            set_row(ctx, "headings", id, &[("title", text(title))])?;
            heading_lists(ctx, id, &h.project_id);
            Ok(None)
        }
        Command::ArchiveHeading { id, remaining } => {
            let h = live_heading(ctx.conn, id)?;
            let open = open_in_heading(ctx.conn, id)?;
            if !open.is_empty() {
                let Some(remaining) = remaining else {
                    return Err(invalid(format!(
                        "heading `{id}` still has {} open to-dos; choose how to close them",
                        open.len()
                    )));
                };
                close(ctx, &open, remaining_status(*remaining))?;
            }
            set_row(
                ctx,
                "headings",
                id,
                &[("archived_at", Value::Integer(ctx.now))],
            )?;
            bump_heading_notes(ctx, id)?;
            heading_lists(ctx, id, &h.project_id);
            Ok(None)
        }
        Command::RestoreHeading { id } => {
            let h = live_heading(ctx.conn, id)?;
            set_row(ctx, "headings", id, &[("archived_at", Value::Null)])?;
            bump_heading_notes(ctx, id)?;
            heading_lists(ctx, id, &h.project_id);
            Ok(None)
        }
        Command::ConvertHeading { id } => convert_heading(ctx, id).map(Some),
        Command::ConvertTodo { ids } => {
            // 按选中的顺序（N33）：侧边栏里新项目也是这个顺序。有一个不能转就整个事务退回。
            for id in ids {
                convert_todo(ctx, id)?;
            }
            Ok(ids.first().cloned())
        }
        Command::ConvertToNote { ids } => convert_to_note(ctx, ids).map(|()| None),
        Command::ConvertToTodo { ids } => convert_to_todo(ctx, ids).map(|()| None),
        Command::MoveHeading { id, project } => move_heading(ctx, id, project),
        Command::Close {
            ids,
            status,
            remaining,
        } => {
            if *status == ItemStatus::Open {
                return Err(invalid("closing needs completed or canceled".into()));
            }
            let status = *status;
            crate::ops::reject_areas(ctx.conn, ids)?;
            for id in ids {
                ctx.item(id)?;
            }
            let rest = remaining_children(ctx.conn, ids)?;
            if !rest.is_empty() {
                let Some(remaining) = remaining else {
                    return Err(invalid(format!(
                        "{} open to-dos remain in the projects; choose how to close them",
                        rest.len()
                    )));
                };
                close(ctx, &rest, remaining_status(*remaining))?;
            }
            close(ctx, ids, status)
        }
        Command::EmptyTrash => {
            let trashed = trash_contents(ctx.conn)?;
            let mut doomed = trashed.clone();
            doomed.extend(children_of(ctx.conn, &trashed)?);
            for id in &doomed {
                ctx.set(id, &[("deleted_at", Value::Integer(ctx.now))])?;
            }
            for project in &trashed {
                let headings: Vec<String> = ctx
                    .conn
                    .prepare(
                        "SELECT id FROM headings WHERE project_id = ?1 AND deleted_at IS NULL",
                    )?
                    .query_map([project], |r| r.get(0))?
                    .collect::<Result<_, _>>()?;
                for h in headings {
                    set_row(
                        ctx,
                        "headings",
                        &h,
                        &[("deleted_at", Value::Integer(ctx.now))],
                    )?;
                }
            }
            Ok(None)
        }
        Command::DeleteForever { ids } => {
            let doomed = delete_forever_items(ctx.conn, ids)?;
            // 分组标题：点名的那些，加上被删项目里的（和清空垃圾箱一样）。先认出来，再打墓碑。
            let mut headings: Vec<String> = Vec::new();
            let mut projects: Vec<String> = Vec::new();
            for id in ids {
                if heading_version(ctx.conn, id)?.is_some() {
                    headings.push(id.clone());
                } else if project_kind(ctx.conn, id)? {
                    projects.push(id.clone());
                    headings.extend(project_headings(ctx.conn, id)?);
                }
            }
            for id in &doomed {
                ctx.set(id, &[("deleted_at", Value::Integer(ctx.now))])?;
            }
            for h in headings {
                set_row(
                    ctx,
                    "headings",
                    &h,
                    &[("deleted_at", Value::Integer(ctx.now))],
                )?;
                ctx.lists.push(ListKey::Heading(h));
            }
            for p in projects {
                ctx.lists.push(ListKey::Project(p));
            }
            Ok(None)
        }
        _ => unreachable!("not an organize command: {}", command.id()),
    }
}

fn remaining_status(r: Remaining) -> ItemStatus {
    match r {
        Remaining::CompleteAll => ItemStatus::Completed,
        Remaining::CancelAll => ItemStatus::Canceled,
    }
}

/// 改清单、标签、分组标题、标签关系表里的一行：规则见 `store::update_row`。
fn set_row(
    ctx: &mut Ctx<'_>,
    table: &'static str,
    id: &str,
    cols: &[(&str, Value)],
) -> Result<(), CoreError> {
    ctx.group.touch(ctx.conn, table, id)?;
    crate::store::update_row(ctx.conn, table, id, cols, ctx.now)?;
    Ok(())
}

/// 清单或标签变了：任务行跟着刷新（版本号 + 1），也进撤销组，撤销时搜索投影随之重算。
fn bump_item(ctx: &mut Ctx<'_>, id: &str) -> Result<(), CoreError> {
    ctx.touch(id)?;
    crate::store::bump_row(ctx.conn, "items", id, ctx.now)
}

// MARK: 清单

/// 清单项所属的任务；清单项或任务已删除时返回 `not_found`。
fn checklist_owner(conn: &Connection, id: &str) -> Result<String, CoreError> {
    conn.query_row(
        "SELECT c.item_id FROM checklist_items c JOIN items i ON i.id = c.item_id
         WHERE c.id = ?1 AND c.deleted_at IS NULL AND i.deleted_at IS NULL",
        [id],
        |r| r.get(0),
    )
    .optional()?
    .ok_or_else(|| CoreError::NotFound { id: id.to_owned() })
}

fn checklist_order(conn: &Connection, item: &str) -> Result<Vec<(String, f64)>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id, sort_order FROM checklist_items
             WHERE item_id = ?1 AND deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([item], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?)
}

pub(crate) fn checklist(conn: &Connection, item: &str) -> Result<Vec<ChecklistRow>, CoreError> {
    let exists: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1 AND deleted_at IS NULL)",
        [item],
        |r| r.get(0),
    )?;
    if !exists {
        return Err(CoreError::NotFound {
            id: item.to_owned(),
        });
    }
    Ok(conn
        .prepare_cached(
            "SELECT id, title, done FROM checklist_items
             WHERE item_id = ?1 AND deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([item], |r| {
            Ok(ChecklistRow {
                id: r.get(0)?,
                title: r.get(1)?,
                done: r.get(2)?,
            })
        })?
        .collect::<Result<_, _>>()?)
}

/// 新增一项或多项（粘贴多行）：一个命令、一个撤销组。空白行跳过，全空白不改动。
fn add_checklist(
    ctx: &mut Ctx<'_>,
    item: &str,
    after: Option<&str>,
    titles: &[String],
) -> Result<Option<String>, CoreError> {
    if ctx.item(item)?.note() {
        return Err(invalid(format!("`{item}` is a note; it has no checklist")));
    }
    let titles: Vec<&str> = titles
        .iter()
        .map(|t| t.trim())
        .filter(|t| !t.is_empty())
        .collect();
    if titles.is_empty() {
        return Ok(None);
    }
    let mut rest = checklist_order(ctx.conn, item)?;
    let values = slot_values(ctx, "checklist_items", &mut rest, after, None, titles.len())?;
    let mut first = None;
    for (title, value) in titles.iter().zip(values) {
        let id = uuid::Uuid::now_v7().to_string();
        ctx.group.touch(ctx.conn, "checklist_items", &id)?;
        ctx.conn.execute(
            "INSERT INTO checklist_items (id, item_id, title, sort_order, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?5)",
            params![id, item, title, value, ctx.now],
        )?;
        first.get_or_insert(id);
    }
    bump_item(ctx, item)?;
    Ok(first)
}

/// 拖拽或键盘挪动一行：放在相邻的 `after` 与 `before` 之间；两个都不传表示放到末尾。
pub(crate) fn reorder(
    ctx: &mut Ctx<'_>,
    table: &'static str,
    order: Vec<(String, f64)>,
    id: &str,
    after: Option<&str>,
    before: Option<&str>,
) -> Result<(), CoreError> {
    if after == Some(id) || before == Some(id) {
        return Err(invalid(format!("`{id}` cannot be its own neighbour")));
    }
    let mut rest: Vec<(String, f64)> = order.into_iter().filter(|(x, _)| x != id).collect();
    let value = slot_values(ctx, table, &mut rest, after, before, 1)?[0];
    set_row(ctx, table, id, &[("sort_order", Value::Real(value))])
}

/// 在 `rest`（不含被移动的行）里 `after` 与 `before` 之间给 `n` 行取排序值。
/// 邻居不在列表里或不相邻说明界面的视图已过期，返回冲突；间隔太密时先重排 `rest`。
fn slot_values(
    ctx: &mut Ctx<'_>,
    table: &'static str,
    rest: &mut [(String, f64)],
    after: Option<&str>,
    before: Option<&str>,
    n: usize,
) -> Result<Vec<f64>, CoreError> {
    let pos = |rest: &[(String, f64)], id: &str| rest.iter().position(|(x, _)| x == id);
    let (lo, hi) = match (after, before) {
        (None, None) => (rest.len().checked_sub(1), None),
        (Some(a), None) => {
            let i = pos(rest, a).ok_or_else(|| conflict(a))?;
            (Some(i), (i + 1 < rest.len()).then_some(i + 1))
        }
        (None, Some(b)) => {
            let j = pos(rest, b).ok_or_else(|| conflict(b))?;
            (j.checked_sub(1), Some(j))
        }
        (Some(a), Some(b)) => {
            let i = pos(rest, a).ok_or_else(|| conflict(a))?;
            let j = pos(rest, b).ok_or_else(|| conflict(b))?;
            if j != i + 1 {
                return Err(conflict(b));
            }
            (Some(i), Some(j))
        }
    };
    let n_f = n as f64;
    if let (Some(i), Some(j)) = (lo, hi) {
        if (rest[j].1 - rest[i].1) / (n_f + 1.0) <= MIN_GAP {
            for (k, (id, value)) in rest.iter_mut().enumerate() {
                *value = (k + 1) as f64;
                set_row(ctx, table, id, &[("sort_order", Value::Real(*value))])?;
            }
        }
    }
    let (start, step) = match (lo.map(|i| rest[i].1), hi.map(|j| rest[j].1)) {
        (Some(l), Some(h)) => (l, (h - l) / (n_f + 1.0)),
        (Some(l), None) => (l, 1.0),
        (None, Some(h)) => (h - n_f - 1.0, 1.0),
        (None, None) => (0.0, 1.0),
    };
    Ok((1..=n).map(|k| start + step * k as f64).collect())
}

/// 粘贴列表变成清单（ui-design.md §5.19、T26 后半句）。返回 `None` 表示照常粘贴文本。
/// - 清单里：多行时每个非空行一项，去掉列表符号。
/// - 备注里：每个非空行都带列表符号（`-`、`*`、`•`、`1.`、`1)`、`[ ]`、`[x]`）且至少两行时才转换。
pub fn checklist_lines_from_paste(text: &str, target: PasteTarget) -> Option<Vec<String>> {
    let lines: Vec<&str> = text
        .lines()
        .map(str::trim)
        .filter(|l| !l.is_empty())
        .collect();
    if lines.len() < 2 {
        return None;
    }
    match target {
        PasteTarget::Checklist => Some(
            lines
                .iter()
                .map(|l| strip_marker(l).unwrap_or(l).to_owned())
                .filter(|l| !l.is_empty())
                .collect(),
        ),
        PasteTarget::Notes => lines
            .iter()
            .map(|l| strip_marker(l).map(str::to_owned))
            .collect::<Option<Vec<_>>>()
            .map(|v| v.into_iter().filter(|l| !l.is_empty()).collect()),
    }
}

/// 去掉行首的一个列表符号（以及紧跟的任务框）。符号后必须有空白：`-5 度` 不是列表。
fn strip_marker(line: &str) -> Option<&str> {
    fn after_space(rest: &str) -> Option<&str> {
        let trimmed = rest.trim_start();
        (trimmed.len() < rest.len()).then_some(trimmed)
    }
    fn checkbox(rest: &str) -> Option<&str> {
        for b in ["[ ]", "[x]", "[X]"] {
            if let Some(r) = rest.strip_prefix(b) {
                return after_space(r).or(r.is_empty().then_some(r));
            }
        }
        None
    }
    for bullet in ["-", "*", "•", "+"] {
        if let Some(rest) = line.strip_prefix(bullet) {
            let rest = after_space(rest)?;
            return Some(checkbox(rest).unwrap_or(rest));
        }
    }
    if let Some(rest) = checkbox(line) {
        return Some(rest);
    }
    let digits = line.chars().take_while(char::is_ascii_digit).count();
    if digits > 0 {
        let rest = &line[digits..];
        for sep in [".", ")", "、"] {
            if let Some(r) = rest.strip_prefix(sep) {
                return after_space(r);
            }
        }
    }
    None
}

/// 模板或模板项目子树里的一项。
fn in_template(conn: &Connection, item: &str) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT i.is_template = 1 OR COALESCE(p.is_template, 0) = 1
         FROM items i LEFT JOIN items p ON p.id = i.project_id WHERE i.id = ?1",
        [item],
        |r| r.get(0),
    )?)
}

// MARK: 标签

/// 重复副本带上模板的标签（C1 的 `repeat::copy_tags` 接入点）：新关系行先进撤销组再插入，
/// 撤销设置重复或生成时随副本一起撤回。
pub(crate) fn copy_tags(ctx: &mut Ctx<'_>, from: &str, to: &str) -> Result<(), CoreError> {
    let tags: Vec<String> = ctx
        .conn
        .prepare_cached(
            "SELECT it.tag_id FROM item_tags it JOIN tags t ON t.id = it.tag_id
             WHERE it.item_id = ?1 AND it.deleted_at IS NULL AND t.deleted_at IS NULL
             ORDER BY it.rowid",
        )?
        .query_map([from], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for tag in tags {
        let link = uuid::Uuid::now_v7().to_string();
        ctx.group.touch(ctx.conn, "item_tags", &link)?;
        ctx.conn.execute(
            "INSERT INTO item_tags (id, item_id, tag_id, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?4)",
            params![link, to, tag, ctx.now],
        )?;
    }
    Ok(())
}

/// 外部入口给的标签：ID 或不分大小写的完整名称（与 `list` 同一规则）。不存在返回 `not_found`，
/// 同名多个返回 `invalid_argument`；外部输入不新建标签。
pub(crate) fn resolve_tags(conn: &Connection, names: &[String]) -> Result<Vec<String>, CoreError> {
    let mut out = Vec::new();
    for name in names.iter().map(|n| n.trim()).filter(|n| !n.is_empty()) {
        let found: Vec<String> = conn
            .prepare_cached(
                "SELECT id FROM tags WHERE deleted_at IS NULL AND id = ?1
                 UNION ALL
                 SELECT id FROM tags WHERE deleted_at IS NULL AND id != ?1
                   AND lower(trim(title)) = lower(?1)",
            )?
            .query_map([name], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        let id = match found.as_slice() {
            [] => return Err(CoreError::NotFound { id: name.into() }),
            [id] => id.clone(),
            [id, ..] if id == name => id.clone(),
            _ => {
                return Err(invalid(format!(
                    "`{name}` names more than one tag; pass its id"
                )))
            }
        };
        if !out.contains(&id) {
            out.push(id);
        }
    }
    Ok(out)
}

fn live_tag(conn: &Connection, id: &str) -> Result<Option<String>, CoreError> {
    conn.query_row(
        "SELECT parent_id FROM tags WHERE id = ?1 AND deleted_at IS NULL",
        [id],
        |r| r.get(0),
    )
    .optional()?
    .ok_or_else(|| CoreError::NotFound { id: id.to_owned() })
}

/// 去掉首尾空白后不能为空；未删除的标签名唯一（`live_tag_name`），这里先查，返回参数错误而不是存储错误。
fn tag_title(conn: &Connection, title: &str, except: Option<&str>) -> Result<String, CoreError> {
    let title = title.trim();
    if title.is_empty() {
        return Err(invalid("a tag needs a name".into()));
    }
    let taken: bool = conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM tags WHERE title = ?1 AND deleted_at IS NULL
           AND id IS NOT ?2)",
        params![title, except],
        |r| r.get(0),
    )?;
    if taken {
        return Err(invalid(format!("a tag named `{title}` already exists")));
    }
    Ok(title.to_owned())
}

/// 标签只嵌套一层：父标签本身不能有父标签；有子标签的标签不能再挂到别人下面。
fn check_parent(conn: &Connection, child: Option<&str>, parent: &str) -> Result<(), CoreError> {
    if child == Some(parent) {
        return Err(invalid("a tag cannot be its own parent".into()));
    }
    if live_tag(conn, parent)?.is_some() {
        return Err(invalid(format!(
            "`{parent}` is already nested; tags nest one level"
        )));
    }
    if let Some(child) = child {
        let has_children: bool = conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM tags WHERE parent_id = ?1 AND deleted_at IS NULL)",
            [child],
            |r| r.get(0),
        )?;
        if has_children {
            return Err(invalid(format!(
                "`{child}` has nested tags and cannot be nested itself"
            )));
        }
    }
    Ok(())
}

/// 能打标签的对象：任务、项目（`item_tags`），或领域（`area_tags`，K4）。不存在返回 `not_found`。
fn taggable(ctx: &Ctx<'_>, id: &str) -> Result<TagTable, CoreError> {
    let area: bool = ctx.conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM areas WHERE id = ?1 AND deleted_at IS NULL)",
        [id],
        |r| r.get(0),
    )?;
    if area {
        return Ok(TagTable::Area);
    }
    ctx.item(id)?;
    Ok(TagTable::Item)
}

/// 标签关系在哪张表、哪一列指向所有者。
#[derive(Clone, Copy, PartialEq, Eq)]
enum TagTable {
    Item,
    Area,
}

impl TagTable {
    fn table(self) -> &'static str {
        match self {
            TagTable::Item => "item_tags",
            TagTable::Area => "area_tags",
        }
    }

    fn owner(self) -> &'static str {
        match self {
            TagTable::Item => "item_id",
            TagTable::Area => "area_id",
        }
    }
}

fn has_tag(conn: &Connection, t: TagTable, owner: &str, tag: &str) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        &format!(
            "SELECT EXISTS(SELECT 1 FROM {} WHERE {} = ?1 AND tag_id = ?2 AND deleted_at IS NULL)",
            t.table(),
            t.owner()
        ),
        params![owner, tag],
        |r| r.get(0),
    )?)
}

fn tagged_items(conn: &Connection, tags: &[String]) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare(
            "SELECT DISTINCT item_id FROM item_tags
             WHERE tag_id IN (SELECT value FROM json_each(?1)) AND deleted_at IS NULL
             ORDER BY item_id",
        )?
        .query_map([views::serde_json_array(tags)], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 多选加减标签（UX09）：只改列出的标签，其余标签和别的字段保持原值；任一 ID 或标签不存在整组失败。
/// 去掉的关系软删除，再加回时复用同一行。
fn set_tags(
    ctx: &mut Ctx<'_>,
    ids: &[String],
    add: &[String],
    remove: &[String],
) -> Result<(), CoreError> {
    let mut owners = Vec::with_capacity(ids.len());
    for id in ids {
        owners.push(taggable(ctx, id)?);
    }
    for tag in add.iter().chain(remove) {
        live_tag(ctx.conn, tag)?;
    }
    for (id, t) in ids.iter().zip(owners) {
        let (table, owner) = (t.table(), t.owner());
        let mut changed = false;
        for tag in add {
            let link: Option<(String, bool)> = ctx
                .conn
                .query_row(
                    &format!(
                        "SELECT id, deleted_at IS NOT NULL FROM {table}
                         WHERE {owner} = ?1 AND tag_id = ?2"
                    ),
                    params![id, tag],
                    |r| Ok((r.get(0)?, r.get(1)?)),
                )
                .optional()?;
            match link {
                Some((_, false)) => {}
                Some((link, true)) => {
                    set_row(ctx, table, &link, &[("deleted_at", Value::Null)])?;
                    changed = true;
                }
                None => {
                    let link = uuid::Uuid::now_v7().to_string();
                    ctx.group.touch(ctx.conn, table, &link)?;
                    ctx.conn.execute(
                        &format!(
                            "INSERT INTO {table} (id, {owner}, tag_id, created_at, updated_at)
                             VALUES (?1, ?2, ?3, ?4, ?4)"
                        ),
                        params![link, id, tag, ctx.now],
                    )?;
                    changed = true;
                }
            }
        }
        for tag in remove {
            let link: Option<String> = ctx
                .conn
                .query_row(
                    &format!(
                        "SELECT id FROM {table} WHERE {owner} = ?1 AND tag_id = ?2
                           AND deleted_at IS NULL"
                    ),
                    params![id, tag],
                    |r| r.get(0),
                )
                .optional()?;
            if let Some(link) = link {
                set_row(
                    ctx,
                    table,
                    &link,
                    &[("deleted_at", Value::Integer(ctx.now))],
                )?;
                changed = true;
            }
        }
        match (changed, t) {
            // 项目里的任务继承它的标签：通知按改动项的成员算，项目的子项已经算在里面。
            (true, TagTable::Item) => bump_item(ctx, id)?,
            (true, TagTable::Area) => ctx.tagged_areas.push(id.clone()),
            (false, _) => {}
        }
    }
    Ok(())
}

/// 全部未删除的标签，按标签窗口的顺序：父标签在前，子标签紧跟其后。
pub(crate) fn tags(conn: &Connection) -> Result<Vec<TagRow>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT t.id, t.title, t.parent_id, t.shortcut FROM tags t
             LEFT JOIN tags p ON p.id = t.parent_id
             WHERE t.deleted_at IS NULL
             ORDER BY COALESCE(p.sort_order, t.sort_order), t.parent_id IS NOT NULL,
                      t.sort_order, t.id",
        )?
        .query_map([], |r| {
            Ok(TagRow {
                id: r.get(0)?,
                title: r.get(1)?,
                parent_id: r.get(2)?,
                shortcut: r.get(3)?,
            })
        })?
        .collect::<Result<_, _>>()?)
}

/// 多选编辑标签时的状态（UX09）：选中项里出现过的标签，部分有的是混合态。
pub(crate) fn tag_states(
    conn: &Connection,
    ids: &[String],
    today: Day,
) -> Result<Vec<TagState>, CoreError> {
    let rows = views::load_ids(conn, ids, today)?;
    // 领域也能打标签（K4）：它的标签按同一个顺序放进来。
    let areas = views::sidebar_areas(conn)?;
    let mut owned: Vec<&[String]> = Vec::with_capacity(ids.len());
    for id in ids {
        if let Some(r) = rows.iter().find(|r| &r.row.id == id && !r.deleted()) {
            owned.push(&r.row.tag_ids);
        } else if let Some(a) = areas.iter().find(|a| &a.id == id) {
            owned.push(&a.tag_ids);
        } else {
            return Err(CoreError::NotFound { id: id.clone() });
        }
    }
    Ok(tags(conn)?
        .into_iter()
        .filter_map(|t| {
            let n = owned.iter().filter(|tags| tags.contains(&t.id)).count();
            (n > 0).then_some(TagState {
                tag_id: t.id,
                mixed: n < owned.len(),
            })
        })
        .collect())
}

// MARK: 分组标题

struct Heading {
    project_id: String,
}

fn live_heading(conn: &Connection, id: &str) -> Result<Heading, CoreError> {
    Ok(Heading {
        project_id: heading_project(conn, id)?,
    })
}

/// 期望版本（design.md §2.1）：分组标题从第 4 号迁移起有版本号。
pub(crate) fn heading_version(conn: &Connection, id: &str) -> Result<Option<i64>, CoreError> {
    Ok(conn
        .query_row(
            "SELECT version FROM headings WHERE id = ?1 AND deleted_at IS NULL",
            [id],
            |r| r.get(0),
        )
        .optional()?)
}

fn heading_lists(ctx: &mut Ctx<'_>, id: &str, project: &str) {
    ctx.lists.push(ListKey::Heading(id.to_owned()));
    ctx.lists.push(ListKey::Project(project.to_owned()));
}

/// 项目里未归档的分组标题的显示顺序：整组拖动只改 `headings.sort_order`（design.md §4.9）。
fn heading_order(conn: &Connection, project: &str) -> Result<Vec<(String, f64)>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id, sort_order FROM headings
             WHERE project_id = ?1 AND deleted_at IS NULL AND archived_at IS NULL
             ORDER BY sort_order, id",
        )?
        .query_map([project], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?)
}

fn open_in_heading(conn: &Connection, heading: &str) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE heading_id = ?1 AND status = 'open' AND kind != 'note'
               AND trashed_at IS NULL AND deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([heading], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 分组里的注（没回收的）：分组归档、恢复时跟着收起来、回来（N31，`Loaded::put_away`）。
pub(crate) fn heading_notes(conn: &Connection, heading: &str) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE heading_id = ?1 AND kind = 'note'
               AND trashed_at IS NULL AND deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([heading], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 注自己的列没变，所在的视图变了：进撤销组，执行和撤销的通知才带上那些视图。
fn bump_heading_notes(ctx: &mut Ctx<'_>, heading: &str) -> Result<(), CoreError> {
    for id in heading_notes(ctx.conn, heading)? {
        bump_item(ctx, &id)?;
    }
    Ok(())
}

/// 项目的分组标题，含已归档的，按 `sort_order`；带未关闭与全部任务数（不含垃圾箱和注）。
pub(crate) fn headings(conn: &Connection, project: &str) -> Result<Vec<HeadingRow>, CoreError> {
    views::ensure_list_exists(conn, &ListKey::Project(project.to_owned()))?;
    Ok(conn
        .prepare_cached(
            "SELECT h.id, h.project_id, h.title, h.archived_at IS NOT NULL, h.version,
                    (SELECT COUNT(*) FROM items i WHERE i.heading_id = h.id AND i.status = 'open' AND i.kind != 'note'
                       AND i.trashed_at IS NULL AND i.deleted_at IS NULL),
                    (SELECT COUNT(*) FROM items i WHERE i.heading_id = h.id AND i.kind != 'note'
                       AND i.trashed_at IS NULL AND i.deleted_at IS NULL)
             FROM headings h WHERE h.project_id = ?1 AND h.deleted_at IS NULL
             ORDER BY h.sort_order, h.id",
        )?
        .query_map([project], |r| {
            Ok(HeadingRow {
                id: r.get(0)?,
                project_id: r.get(1)?,
                title: r.get(2)?,
                archived: r.get(3)?,
                version: r.get(4)?,
                open: r.get::<_, i64>(5)? as usize,
                total: r.get::<_, i64>(6)? as usize,
            })
        })?
        .collect::<Result<_, _>>()?)
}

/// 分组标题转换为项目（design.md §4.9）：同一事务里新建项目（保留所属领域）、
/// 把任务移过去并清空 `heading_id`（任务的 `sort_order` 不变，顺序保持），再删除原分组。
/// 分组移到另一个项目（放在末尾）：新项目里建一个同名分组，任务移过去，原分组删掉。
/// 撤销倒序执行：任务先回到原分组，新分组再删掉。
fn move_heading(ctx: &mut Ctx<'_>, id: &str, project: &str) -> Result<Option<String>, CoreError> {
    let h = live_heading(ctx.conn, id)?;
    let target = ctx.item(project)?;
    if !target.project() || target.row.trashed {
        return Err(CoreError::NotFound {
            id: project.to_owned(),
        });
    }
    if h.project_id == project {
        return Ok(Some(id.to_owned()));
    }
    let (title, archived): (String, Option<i64>) = ctx.conn.query_row(
        "SELECT title, archived_at FROM headings WHERE id = ?1",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let moved = uuid::Uuid::now_v7().to_string();
    ctx.group.touch(ctx.conn, "headings", &moved)?;
    ctx.conn.execute(
        "INSERT INTO headings (id, project_id, title, sort_order, archived_at, created_at, updated_at)
         VALUES (?1, ?2, ?3,
                 (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM headings WHERE project_id = ?2), ?4, ?5, ?5)",
        params![moved, project, title, archived, ctx.now],
    )?;
    let tasks: Vec<String> = ctx
        .conn
        .prepare("SELECT id FROM items WHERE heading_id = ?1 AND deleted_at IS NULL ORDER BY sort_order, id")?
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for task in &tasks {
        ctx.set(
            task,
            &[("project_id", text(project)), ("heading_id", text(&moved))],
        )?;
    }
    set_row(
        ctx,
        "headings",
        id,
        &[("deleted_at", Value::Integer(ctx.now))],
    )?;
    heading_lists(ctx, id, &h.project_id);
    heading_lists(ctx, &moved, project);
    Ok(Some(moved))
}

fn convert_heading(ctx: &mut Ctx<'_>, id: &str) -> Result<String, CoreError> {
    let h = live_heading(ctx.conn, id)?;
    let (title, area): (String, Option<String>) = ctx.conn.query_row(
        "SELECT h.title, p.area_id FROM headings h JOIN items p ON p.id = h.project_id
         WHERE h.id = ?1",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )?;
    let project = uuid::Uuid::now_v7().to_string();
    // 新项目先进撤销组：撤销倒序执行，任务先回到原分组，项目再删掉。
    ctx.touch(&project)?;
    ctx.conn.execute(
        "INSERT INTO items (id, kind, title, area_id, start_bucket, sort_order, created_at, updated_at)
         VALUES (?1, 'project', ?2, ?3, 'anytime', ?4, ?5, ?5)",
        params![project, title, area, ctx.next_sort()?, ctx.now],
    )?;
    let tasks: Vec<String> = ctx
        .conn
        .prepare("SELECT id FROM items WHERE heading_id = ?1 AND deleted_at IS NULL ORDER BY sort_order, id")?
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for task in &tasks {
        ctx.set(
            task,
            &[("project_id", text(&project)), ("heading_id", Value::Null)],
        )?;
    }
    set_row(
        ctx,
        "headings",
        id,
        &[("deleted_at", Value::Integer(ctx.now))],
    )?;
    heading_lists(ctx, id, &h.project_id);
    ctx.lists.push(ListKey::Project(project.clone()));
    Ok(project)
}

/// 任务原地变成项目（N12）：先改任务这一行，再新建子任务、删清单项。撤销倒序执行：清单项先回来，
/// 子任务删掉，最后这一行变回任务（有子任务的项目不能改回任务，触发器守着）。
fn convert_todo(ctx: &mut Ctx<'_>, id: &str) -> Result<(), CoreError> {
    let item = ctx.item(id)?;
    if item.project() {
        return Err(invalid(format!("`{id}` is already a project")));
    }
    if item.note() {
        return Err(invalid(format!(
            "`{id}` is a note; convert it to a to-do first"
        )));
    }
    // Things 3.17：「Disabled the Convert to Project command in a repeating to-do's ••• menu」。
    if item.template() || item.row.repeat.is_some() || in_template(ctx.conn, id)? {
        return Err(invalid(format!(
            "`{id}` repeats; stop the repeat before converting it"
        )));
    }
    if item.row.trashed {
        return Err(invalid(format!("`{id}` is in the Trash")));
    }
    if item.row.status != ItemStatus::Open {
        return Err(invalid(format!("`{id}` is closed; reopen it first")));
    }
    let (project, area, bucket): (Option<String>, Option<String>, String) = ctx.conn.query_row(
        "SELECT i.project_id, COALESCE(p.area_id, i.area_id), i.start_bucket
         FROM items i LEFT JOIN items p ON p.id = i.project_id WHERE i.id = ?1",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    // 项目不在收件箱里（schema 的约束）：收件箱里的任务变成随时的项目。
    let bucket = if bucket == "inbox" {
        "anytime"
    } else {
        &bucket
    };
    ctx.set(
        id,
        &[
            ("kind", text("project")),
            ("project_id", Value::Null),
            ("heading_id", Value::Null),
            (
                "area_id",
                area.clone().map(Value::Text).unwrap_or(Value::Null),
            ),
            ("start_bucket", text(bucket)),
            ("sort_order", Value::Real(ctx.next_sort()?)),
        ],
    )?;
    let lines: Vec<(String, String, bool)> = ctx
        .conn
        .prepare(
            "SELECT id, title, done FROM checklist_items WHERE item_id = ?1 AND deleted_at IS NULL
             ORDER BY sort_order, id",
        )?
        .query_map([id], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<Result<_, _>>()?;
    let mut done = Vec::new();
    for (n, (_, title, checked)) in lines.iter().enumerate() {
        let child = uuid::Uuid::now_v7().to_string();
        ctx.touch(&child)?;
        ctx.conn.execute(
            "INSERT INTO items (id, kind, title, project_id, start_bucket, sort_order, created_at, updated_at)
             VALUES (?1, 'todo', ?2, ?3, 'anytime', ?4, ?5, ?5)",
            params![child, title, id, n as f64 + 1.0, ctx.now],
        )?;
        if *checked {
            done.push(child);
        }
    }
    // 勾过的清单项是做完的步骤：按入日志模式关闭，和平常完成一个任务一样。
    close(ctx, &done, ItemStatus::Completed)?;
    for (line, _, _) in &lines {
        set_row(
            ctx,
            "checklist_items",
            line,
            &[("deleted_at", Value::Integer(ctx.now))],
        )?;
    }
    ctx.lists.push(ListKey::Project(id.to_owned()));
    if let Some(p) = project {
        ctx.lists.push(ListKey::Project(p));
    }
    if let Some(a) = area {
        ctx.lists.push(ListKey::Area(a));
    }
    Ok(())
}

/// 任务原地变成注（N31）。清单不能悄悄丢：接在正文后面，写成备注里认得的任务行。
fn convert_to_note(ctx: &mut Ctx<'_>, ids: &[String]) -> Result<(), CoreError> {
    for id in ids {
        let item = ctx.item(id)?;
        if item.project() || item.note() {
            return Err(invalid(format!("`{id}` is not a to-do")));
        }
        if item.row.repeat.is_some() {
            return Err(invalid(format!(
                "`{id}` repeats; stop the repeat before converting it"
            )));
        }
        if item.row.trashed {
            return Err(invalid(format!("`{id}` is in the Trash")));
        }
        if item.row.status != ItemStatus::Open {
            return Err(invalid(format!("`{id}` is closed; reopen it first")));
        }
        let lines = checklist(ctx.conn, id)?;
        let mut parts = Vec::with_capacity(lines.len() + 1);
        let notes = item.row.notes.trim_end();
        if !notes.is_empty() {
            parts.push(notes.to_owned());
        }
        parts.extend(
            lines
                .iter()
                .map(|l| format!("- [{}] {}", if l.done { "x" } else { " " }, l.title)),
        );
        let mut cols = vec![
            ("kind", text("note")),
            ("deadline", Value::Null),
            ("reminder_time", Value::Null),
        ];
        if !lines.is_empty() {
            cols.push(("notes", text(&parts.join("\n"))));
        }
        ctx.set(id, &cols)?;
        for line in &lines {
            set_row(
                ctx,
                "checklist_items",
                &line.id,
                &[("deleted_at", Value::Integer(ctx.now))],
            )?;
        }
    }
    Ok(())
}

/// 注原地变回未完成的任务（N31）。
fn convert_to_todo(ctx: &mut Ctx<'_>, ids: &[String]) -> Result<(), CoreError> {
    for id in ids {
        let item = ctx.item(id)?;
        if !item.note() {
            return Err(invalid(format!("`{id}` is not a note")));
        }
        if item.row.trashed {
            return Err(invalid(format!("`{id}` is in the Trash")));
        }
        ctx.set(id, &[("kind", text("todo"))])?;
    }
    Ok(())
}

// MARK: 关闭项目、垃圾箱

/// 选中项里未关闭项目的未关闭子项（不含选中项自己、垃圾箱里的、模板和注），去重，按项目顺序。
pub(crate) fn remaining_children(
    conn: &Connection,
    ids: &[String],
) -> Result<Vec<String>, CoreError> {
    let json = views::serde_json_array(ids);
    Ok(conn
        .prepare_cached(
            "SELECT c.id FROM items c JOIN items p ON p.id = c.project_id
             WHERE p.id IN (SELECT value FROM json_each(?1))
               AND p.kind = 'project' AND p.status = 'open' AND p.deleted_at IS NULL
               AND c.status = 'open' AND c.trashed_at IS NULL AND c.deleted_at IS NULL
               AND c.is_template = 0 AND c.kind != 'note'
               AND c.id NOT IN (SELECT value FROM json_each(?1))
             ORDER BY p.sort_order, c.sort_order, c.id",
        )?
        .query_map([json], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 垃圾箱里的行（未永久删除）。清空垃圾箱前取它们的视图成员，通知里才有垃圾箱。
pub(crate) fn trash_contents(conn: &Connection) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE trashed_at IS NOT NULL AND deleted_at IS NULL
             ORDER BY trashed_at, id",
        )?
        .query_map([], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 回收项目里随项目一起不可见的子项（自己没有单独回收的）。
fn children_of(conn: &Connection, projects: &[String]) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE project_id IN (SELECT value FROM json_each(?1))
               AND trashed_at IS NULL AND deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([views::serde_json_array(projects)], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 彻底删除这几项时会打墓碑的任务（N43）：列出的项，加上项目里的子项、分组标题下的项。
/// 领域忽略（Things 的 Delete Items：「Areas are ignored」）。任一 ID 不存在返回 `not_found`。
pub(crate) fn delete_forever_items(
    conn: &Connection,
    ids: &[String],
) -> Result<Vec<String>, CoreError> {
    let mut items: Vec<String> = Vec::new();
    let mut projects: Vec<String> = Vec::new();
    let mut headings: Vec<String> = Vec::new();
    for id in ids {
        if is_area(conn, id)? {
            continue;
        }
        if heading_version(conn, id)?.is_some() {
            headings.push(id.clone());
            continue;
        }
        let kind: Option<String> = conn
            .query_row(
                "SELECT kind FROM items WHERE id = ?1 AND deleted_at IS NULL",
                [id],
                |r| r.get(0),
            )
            .optional()?;
        match kind {
            None => return Err(CoreError::NotFound { id: id.clone() }),
            Some(kind) => {
                items.push(id.clone());
                if kind == "project" {
                    projects.push(id.clone());
                }
            }
        }
    }
    // 项目里的子项（自己也单独回收过的也算）、分组标题下的项。
    let mut extra: Vec<String> = conn
        .prepare_cached(
            "SELECT id FROM items WHERE deleted_at IS NULL
               AND (project_id IN (SELECT value FROM json_each(?1))
                    OR heading_id IN (SELECT value FROM json_each(?2)))
             ORDER BY sort_order, id",
        )?
        .query_map(
            params![
                views::serde_json_array(&projects),
                views::serde_json_array(&headings)
            ],
            |r| r.get(0),
        )?
        .collect::<Result<_, _>>()?;
    extra.retain(|id| !items.contains(id));
    items.extend(extra);
    Ok(items)
}

/// `id` 是未删除的领域。
fn is_area(conn: &Connection, id: &str) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM areas WHERE id = ?1 AND deleted_at IS NULL)",
        [id],
        |r| r.get(0),
    )?)
}

/// `id` 是未删除的项目。
fn project_kind(conn: &Connection, id: &str) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1 AND kind = 'project' AND deleted_at IS NULL)",
        [id],
        |r| r.get(0),
    )?)
}

/// 项目里未删除的分组标题。
fn project_headings(conn: &Connection, project: &str) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM headings WHERE project_id = ?1 AND deleted_at IS NULL
             ORDER BY sort_order, id",
        )?
        .query_map([project], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 「清空垃圾箱」确认框里的数量：回收的项、随项目一起删除的子项和分组标题。只读。
pub(crate) fn empty_trash_preview(conn: &Connection) -> Result<DeletePreview, CoreError> {
    let trashed = trash_contents(conn)?;
    let children = children_of(conn, &trashed)?;
    let headings: i64 = conn.query_row(
        "SELECT COUNT(*) FROM headings WHERE deleted_at IS NULL
           AND project_id IN (SELECT value FROM json_each(?1))",
        [views::serde_json_array(&trashed)],
        |r| r.get(0),
    )?;
    Ok(DeletePreview {
        items: trashed.len() + children.len(),
        headings: headings as usize,
    })
}

// MARK: 列表页：标签筛选与隐藏以后的项

/// 以后的项（ui-design.md §5.18）：未关闭、开始日期在未来或标记为某天。
fn is_later(row: &crate::ItemRow, today: &str) -> bool {
    row.status == ItemStatus::Open
        && match &row.when {
            When::Someday => true,
            When::On { date, .. } => date.as_str() > today,
            _ => false,
        }
}

pub(crate) fn list_page(
    conn: &Connection,
    query: &ListQuery,
    today: Day,
) -> Result<ListPage, CoreError> {
    // 标签页的筛选条是全部活动的项出现过的标签，候选行只是带这个标签（含继承）的那些（N11）。
    let mut tag_page_shown = None;
    let mut sections = match &query.key {
        PageKey::View(key) => views::query(conn, key, today)?.sections,
        PageKey::Deadlines => views::deadlines(conn, today)?,
        PageKey::Tomorrow => views::day_rows(conn, today.add_days(1), today)?,
        PageKey::On(day) => views::day_rows(conn, views::parse_day(day)?, today)?,
        PageKey::Notes => views::notes(conn, today)?,
        PageKey::LoggedProjects => views::logged_projects(conn, today)?,
        // 特殊列表（N44）：成员是显式给的，按给定顺序；重复的 ID 只留第一次，不存在的跳过。
        // 不是成员查询，所以垃圾箱、日志里的项照样在（调用方点名要它们）。
        PageKey::Items(ids) => {
            let mut seen = std::collections::BTreeSet::new();
            let wanted: Vec<String> = ids
                .iter()
                .filter(|id| seen.insert((*id).clone()))
                .cloned()
                .collect();
            let loaded = views::load_ids(conn, &wanted, today)?;
            let rows = wanted
                .iter()
                .filter_map(|id| loaded.iter().find(|l| &l.row.id == id))
                .map(|l| l.row.clone())
                .collect();
            vec![Section {
                kind: SectionKind::Plain,
                rows,
            }]
        }
        PageKey::Tag(tag) => {
            live_tag(conn, tag)?;
            let (mut rows, shown) = views::tag_page(conn, &family(&tags(conn)?, tag), today)?;
            tag_page_shown = Some(shown);
            rows.sort_by(|a, b| {
                a.sort_order
                    .total_cmp(&b.sort_order)
                    .then_with(|| a.row.id.cmp(&b.row.id))
            });
            vec![Section {
                kind: SectionKind::Plain,
                rows: rows.into_iter().map(|l| l.row).collect(),
            }]
        }
    };
    let all_tags = tags(conn)?;
    let mut filter_tags: Vec<String> = Vec::new();
    if let PageKey::Tag(tag) = &query.key {
        filter_tags.extend(family(&all_tags, tag));
    }
    let shown: std::collections::BTreeSet<String> = match tag_page_shown {
        Some(shown) => shown,
        None => sections
            .iter()
            .flat_map(|s| s.rows.iter())
            .flat_map(all_tags_of)
            .map(str::to_owned)
            .collect(),
    };
    let page_tags: Vec<String> = all_tags
        .iter()
        .filter(|t| shown.contains(&t.id))
        .map(|t| t.id.clone())
        .collect();
    // 交集（N44，Things：「items that contain all the tags you've selected」）：每个标签展开成
    // 「它和它的子标签」一组，行要每一组里都命中一个。不认识的标签那一组是空的，谁也命中不了。
    let selected: Vec<Vec<String>> = query.tags.iter().map(|t| family(&all_tags, t)).collect();
    let matches_filter = |row: &crate::ItemRow| {
        let mine: Vec<&str> = all_tags_of(row).collect();
        (filter_tags.is_empty() || filter_tags.iter().any(|t| mine.contains(&t.as_str())))
            && selected
                .iter()
                .all(|group| group.iter().any(|t| mine.contains(&t.as_str())))
    };
    let today_s = today.to_string();
    let container = matches!(
        query.key,
        PageKey::View(ViewKey::List(ListKey::Project(_) | ListKey::Area(_)))
    );
    let mut hidden_later = 0;
    for section in &mut sections {
        section.rows.retain(&matches_filter);
        if container {
            hidden_later += section
                .rows
                .iter()
                .filter(|r| is_later(r, &today_s))
                .count();
            if query.hide_later {
                section.rows.retain(|r| !is_later(r, &today_s));
            }
        }
    }
    // 未关闭的项目页最后的已归档任务（L3）：照样按标签筛选，不算「以后的项」。已关闭的项目里它们已经在行里（L2）。
    if let PageKey::View(ViewKey::List(ListKey::Project(p))) = &query.key {
        let logged: Vec<_> = if views::project_closed(conn, p)? {
            Vec::new()
        } else {
            views::logged_in_project(conn, p, today)?
        }
        .into_iter()
        .map(|l| l.row)
        .filter(|r| matches_filter(r))
        .collect();
        if !logged.is_empty() {
            sections.push(Section {
                kind: SectionKind::Logged,
                rows: logged,
            });
        }
    }
    // 特殊列表（N44）和标签页一样只有一个普通组：空了也留着，界面才有地方显示「空」。
    // 分组的今天（K4）：筛掉以后没有行的领域、项目分组不显示；普通组总在（界面在它末尾新建）。
    // 领域页的 Upcoming、Someday（N8）也一样：筛掉、隐藏以后的项之后空了就不要。
    // 「有截止日期」（N17）、「已归档项目」（N34）、日志（N34c）只有有行的组。
    let rows_only = matches!(
        query.key,
        PageKey::Deadlines
            | PageKey::LoggedProjects
            | PageKey::View(ViewKey::System(View::Logbook))
    );
    sections.retain(|s| {
        !s.rows.is_empty()
            || !(rows_only
                || matches!(
                    s.kind,
                    SectionKind::Container { .. } | SectionKind::Upcoming | SectionKind::Someday
                ))
    });
    Ok(ListPage {
        sections,
        tags: page_tags,
        hidden_later,
    })
}

/// 一行算有的全部标签：自己的和继承的（K4）。筛选、筛选条都看它；行上只显示自己的。
fn all_tags_of(row: &crate::ItemRow) -> impl Iterator<Item = &str> {
    row.tag_ids
        .iter()
        .chain(&row.inherited_tag_ids)
        .map(String::as_str)
}

/// 继续搜索的结果页（K4）：任务和项目的标签（含继承的）组成筛选条；`tags` 非空时只留同时带这些标签
/// （每个都算上它的子标签）的任务、项目（N44，和列表的筛选条一样是交集）。
pub(crate) fn search_page(
    conn: &Connection,
    hits: Vec<crate::SearchHit>,
    filter: &[String],
    today: Day,
) -> Result<SearchPage, CoreError> {
    let all_tags = tags(conn)?;
    let ids: Vec<String> = hits
        .iter()
        .filter(|h| matches!(h.kind.as_str(), "todo" | "project" | "note"))
        .map(|h| h.id.clone())
        .collect();
    let rows = views::load_ids(conn, &ids, today)?;
    let tags_of = |id: &str| -> Vec<String> {
        rows.iter()
            .find(|r| r.row.id == id)
            .map(|r| all_tags_of(&r.row).map(str::to_owned).collect())
            .unwrap_or_default()
    };
    let shown: Vec<String> = ids.iter().flat_map(|id| tags_of(id)).collect();
    let page_tags = all_tags
        .iter()
        .filter(|t| shown.contains(&t.id))
        .map(|t| t.id.clone())
        .collect();
    let mut wanted = Vec::new();
    for tag in filter {
        live_tag(conn, tag)?;
        wanted.push(family(&all_tags, tag));
    }
    let hits = hits
        .into_iter()
        .filter(|h| {
            let mine = tags_of(&h.id);
            wanted
                .iter()
                .all(|group| mine.iter().any(|t| group.contains(t)))
        })
        .collect();
    Ok(SearchPage {
        tags: page_tags,
        hits,
    })
}

/// 一个标签和它的子标签：按父标签筛选时也包括子标签。
fn family(all: &[TagRow], tag: &str) -> Vec<String> {
    all.iter()
        .filter(|t| t.id == tag || t.parent_id.as_deref() == Some(tag))
        .map(|t| t.id.clone())
        .collect()
}
