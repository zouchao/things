//! 领域和项目本身的命令（L2）：领域改名、删除领域，复制项目（模板）和 ⌘D 复制任务。
//!
//! - 领域（article 6037627）：长期的、不能完成；可以改名。删除领域时它的项目（连同子项）和直接放在
//!   领域里的任务进垃圾箱，领域本身标记删除。垃圾箱里的项原归属不在了，恢复时走 UX08 选新归属。
//! - 模板（article 2693493）：Things 没有模板功能，做法是一个打了 Template 标签、放在某天的项目，
//!   需要时 More → Duplicate Project。副本是独立的新项目：分组、未关闭的任务、清单（勾选清空）、
//!   备注、标签都复制，When / 截止日照旧（模板在某天，副本也在某天，用户自己清掉日期）。
//!   重复模板不能复制（Things URL scheme：「Repeating projects cannot be duplicated」）。
//! - ⌘D（快捷键文章 2785159「Duplicate selected item」、模板文章的提示：清单、备注等一起复制）：
//!   放在原任务下面，同一个撤销组；项目行的 ⌘D 等于复制项目。

use rusqlite::params;
use rusqlite::types::Value;

use crate::domain::{ListKey, OrderList, ViewKey};
use crate::ops::{invalid, Ctx};
use crate::{CoreError, View};

pub(crate) fn rename_area(ctx: &mut Ctx<'_>, id: &str, title: &str) -> Result<(), CoreError> {
    let title = title.trim();
    if title.is_empty() {
        return Err(invalid("an area needs a title".into()));
    }
    live_area(ctx, id)?;
    ctx.group.touch(ctx.conn, "areas", id)?;
    crate::store::update_row(
        ctx.conn,
        "areas",
        id,
        &[("title", Value::Text(title.to_owned()))],
        ctx.now,
    )?;
    ctx.lists.push(ListKey::Area(id.to_owned()));
    // 领域里的行显示领域名（聚合列表的灰字）：它们所在的视图也要刷新。
    ctx.tagged_areas.push(id.to_owned());
    Ok(())
}

/// 删除领域：项目和直接的任务进垃圾箱（已在垃圾箱的不改时间），领域标记删除。撤销全部回来。
pub(crate) fn delete_area(ctx: &mut Ctx<'_>, id: &str) -> Result<(), CoreError> {
    live_area(ctx, id)?;
    let members = area_members(ctx.conn, id)?;
    for m in &members {
        ctx.touch(m)?;
        ctx.set(m, &[("trashed_at", Value::Integer(ctx.now))])?;
    }
    ctx.group.touch(ctx.conn, "areas", id)?;
    crate::store::update_row(
        ctx.conn,
        "areas",
        id,
        &[("deleted_at", Value::Integer(ctx.now))],
        ctx.now,
    )?;
    ctx.lists.push(ListKey::Area(id.to_owned()));
    ctx.views.push(View::Trash);
    Ok(())
}

/// 领域里直接的项目和任务（不含已在垃圾箱的），按顺序。
pub(crate) fn area_members(
    conn: &rusqlite::Connection,
    id: &str,
) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE area_id = ?1 AND deleted_at IS NULL AND trashed_at IS NULL
             ORDER BY sort_order, id",
        )?
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?)
}

/// 侧边栏里拖动领域（N6）：在显示顺序里放到 `after` 与 `before` 之间，它的项目跟着走（不用改）。
/// 领域里的任务、项目在分组的列表（随时、某天、分组的今天）里换了位置：那些视图也要刷新。
pub(crate) fn reorder_area(
    ctx: &mut Ctx<'_>,
    id: &str,
    after: Option<&str>,
    before: Option<&str>,
) -> Result<(), CoreError> {
    live_area(ctx, id)?;
    let order: Vec<(String, f64)> = ctx
        .conn
        .prepare_cached(
            "SELECT id, sort_order FROM areas WHERE deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    crate::organize::reorder(ctx, "areas", order, id, after, before)?;
    ctx.tagged_areas.push(id.to_owned());
    Ok(())
}

/// 侧边栏里拖动项目（N6）：`area` 和项目现在的领域不同时先移进去（同一个撤销组），
/// 再在那一组侧边栏里看得见的项目之间排序（邻居就是界面上相邻的两行）。
pub(crate) fn reorder_project(
    ctx: &mut Ctx<'_>,
    id: &str,
    area: Option<&str>,
    after: Option<&str>,
    before: Option<&str>,
) -> Result<(), CoreError> {
    if let Some(a) = area {
        live_area(ctx, a)?;
    }
    let item = ctx.item(id)?;
    if !item.project() || item.row.trashed {
        return Err(invalid(format!("`{id}` is not a project in the sidebar")));
    }
    let from = item.row.area_id.clone();
    if from.as_deref() != area {
        let to = match area {
            Some(a) => crate::ListTarget::Area(a.to_owned()),
            None => crate::ListTarget::NoList,
        };
        crate::ops::move_to(ctx, &item, &to)?;
    }
    let visible: Vec<String> = crate::views::sidebar(ctx.conn, ctx.today)?
        .projects
        .into_iter()
        .filter(|p| p.area_id.as_deref() == area && p.id != id)
        .map(|p| p.id)
        .collect();
    let mut order = Vec::with_capacity(visible.len() + 1);
    for p in visible.iter().map(String::as_str).chain([id]) {
        let sort: f64 =
            ctx.conn
                .query_row("SELECT sort_order FROM items WHERE id = ?1", [p], |r| {
                    r.get(0)
                })?;
        order.push((p.to_owned(), sort));
    }
    order.sort_by(|a, b| a.1.total_cmp(&b.1).then_with(|| a.0.cmp(&b.0)));
    crate::organize::reorder(ctx, "items", order, id, after, before)?;
    ctx.touch(id)?;
    ctx.tagged_areas
        .extend(from.into_iter().chain(area.map(str::to_owned)));
    Ok(())
}

fn live_area(ctx: &Ctx<'_>, id: &str) -> Result<(), CoreError> {
    crate::views::ensure_list_exists(ctx.conn, &ListKey::Area(id.to_owned()))
}

/// 复制项目，返回副本 ID。副本排在原项目后面（侧边栏、随时、某天里紧挨着）。
pub(crate) fn duplicate_project(ctx: &mut Ctx<'_>, id: &str) -> Result<String, CoreError> {
    let item = ctx.item(id)?;
    if !item.project() {
        return Err(invalid(format!("`{id}` is not a project")));
    }
    if item.row.trashed {
        return Err(invalid(format!("`{id}` is in the trash")));
    }
    if item.template() {
        return Err(invalid(format!(
            "`{id}` is a repeating project; repeating projects cannot be duplicated"
        )));
    }
    let copy = copy_row(ctx, id, None)?;
    copy_subtree(ctx, id, &copy)?;
    Ok(copy)
}

/// ⌘D：每一项复制一份放在它下面，返回第一份副本的 ID。
pub(crate) fn duplicate(ctx: &mut Ctx<'_>, ids: &[String]) -> Result<Option<String>, CoreError> {
    let mut first = None;
    for id in ids {
        // 分组标题不在 items 表里：先按标题查，查不到再当任务 / 项目（ID 不存在时那里报 not_found）。
        match crate::ops::heading_project(ctx.conn, id) {
            Ok(project) => {
                let copy = duplicate_heading(ctx, id, &project)?;
                first.get_or_insert(copy);
                continue;
            }
            Err(CoreError::NotFound { .. }) => {}
            Err(e) => return Err(e),
        }
        let item = ctx.item(id)?;
        let copy = if item.project() {
            duplicate_project(ctx, id)?
        } else {
            if item.template() {
                return Err(invalid(format!(
                    "`{id}` is a repeating to-do; repeating to-dos cannot be duplicated"
                )));
            }
            let copy = copy_row(ctx, id, None)?;
            place_below(ctx, id, &copy)?;
            copy
        };
        first.get_or_insert(copy);
    }
    Ok(first)
}

/// 复制分组标题（N43）：新分组放在原分组下面，组里未关闭、未回收、不是模板的项跟着复制。
fn duplicate_heading(ctx: &mut Ctx<'_>, id: &str, project: &str) -> Result<String, CoreError> {
    let title: String = ctx.conn.query_row(
        "SELECT title FROM headings WHERE id = ?1 AND deleted_at IS NULL",
        [id],
        |r| r.get(0),
    )?;
    let copy = uuid::Uuid::now_v7().to_string();
    ctx.group.touch(ctx.conn, "headings", &copy)?;
    ctx.conn.execute(
        "INSERT INTO headings (id, project_id, title, sort_order, created_at, updated_at)
         VALUES (?1, ?2, ?3,
                 (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM headings WHERE project_id = ?2), ?4, ?4)",
        params![copy, project, title, ctx.now],
    )?;
    ctx.lists.push(ListKey::Heading(copy.clone()));
    ctx.lists.push(ListKey::Project(project.to_owned()));
    // 组里未关闭、未回收、不是模板的项：清单（勾选清空）、备注、标签、日期跟着复制。
    // 顺序照抄原来的排序值，所以组内相对顺序不变。
    let children: Vec<String> = ctx
        .conn
        .prepare_cached(
            "SELECT id FROM items WHERE heading_id = ?1 AND status = 'open' AND is_template = 0
               AND deleted_at IS NULL AND trashed_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for child in children {
        copy_row(ctx, &child, Some((project, Some(copy.as_str()))))?;
    }
    // 放在原分组下面（只改分组顺序，和拖动分组标题同一条命令）。
    crate::ops::apply(
        ctx,
        &crate::Command::ReorderHeading {
            id: copy.clone(),
            after: Some(id.to_owned()),
            before: None,
        },
    )?;
    Ok(copy)
}

/// 复制一行（任务或项目）：新 ID、打开状态，不是重复副本；清单（勾选清空）和标签一起复制。
/// `project`：放进另一个项目（复制项目的子项），分组标题由调用方重映射。
fn copy_row(
    ctx: &mut Ctx<'_>,
    from: &str,
    project: Option<(&str, Option<&str>)>,
) -> Result<String, CoreError> {
    let id = uuid::Uuid::now_v7().to_string();
    ctx.touch(&id)?;
    // 不换项目时 ?4、?5 为空，取原行的项目和分组。
    let moved = project.is_some();
    let (p, h) = project.unwrap_or_default();
    ctx.conn.execute(
        "INSERT INTO items (id, kind, title, notes, area_id, project_id, heading_id, start_bucket,
                            start_date, evening, reminder_time, deadline, sort_order, today_order,
                            created_at, updated_at)
         SELECT ?1, kind, title, notes, area_id,
                CASE WHEN ?6 THEN ?4 ELSE project_id END, CASE WHEN ?6 THEN ?5 ELSE heading_id END,
                start_bucket, start_date, evening, reminder_time, deadline, sort_order, today_order, ?3, ?3
         FROM items WHERE id = ?2",
        params![id, from, ctx.now, p, h, moved],
    )?;
    crate::repeat::copy_checklist(ctx, from, &id)?;
    crate::organize::copy_tags(ctx, from, &id)?;
    Ok(id)
}

/// 项目的分组（没归档的）和未关闭、未回收的任务，用新 ID；任务的分组重映射到副本的分组。
fn copy_subtree(ctx: &mut Ctx<'_>, from: &str, to: &str) -> Result<(), CoreError> {
    let headings: Vec<(String, String, f64)> = ctx
        .conn
        .prepare_cached(
            "SELECT id, title, sort_order FROM headings
             WHERE project_id = ?1 AND deleted_at IS NULL AND archived_at IS NULL
             ORDER BY sort_order, id",
        )?
        .query_map([from], |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)))?
        .collect::<Result<_, _>>()?;
    let mut mapped = std::collections::HashMap::new();
    for (old, title, order) in headings {
        let hid = uuid::Uuid::now_v7().to_string();
        ctx.group.touch(ctx.conn, "headings", &hid)?;
        ctx.conn.execute(
            "INSERT INTO headings (id, project_id, title, sort_order, created_at, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?5)",
            params![hid, to, title, order, ctx.now],
        )?;
        ctx.lists.push(ListKey::Heading(hid.clone()));
        mapped.insert(old, hid);
    }
    let children: Vec<(String, Option<String>)> = ctx
        .conn
        .prepare_cached(
            "SELECT id, heading_id FROM items
             WHERE project_id = ?1 AND status = 'open' AND is_template = 0
               AND deleted_at IS NULL AND trashed_at IS NULL
               -- 归档分组里的注留在原项目（N31）；那里的任务都已关闭。
               AND NOT (kind = 'note' AND heading_id IS NOT NULL AND heading_id IN
                        (SELECT id FROM headings WHERE archived_at IS NOT NULL))
             ORDER BY sort_order, id",
        )?
        .query_map([from], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    for (old, heading) in children {
        // 已归档分组下的任务都已关闭，上面已经排除；找不到映射的分组就放在项目顶上。
        let heading = heading.and_then(|h| mapped.get(&h).cloned());
        copy_row(ctx, &old, Some((to, heading.as_deref())))?;
    }
    ctx.lists.push(ListKey::Project(to.to_owned()));
    Ok(())
}

/// 副本放在原任务的下面：所在的项目、分组、领域或随时 / 某天的组里，今天里另按今天的顺序。
/// 原任务不在某个有手动顺序的列表里（计划）就不排。
fn place_below(ctx: &mut Ctx<'_>, original: &str, copy: &str) -> Result<(), CoreError> {
    let item = ctx.item(original)?;
    let row = &item.row;
    let mut lists = vec![match (&row.heading_id, &row.project_id, &row.area_id) {
        (Some(h), _, _) => OrderList::Heading(h.clone()),
        (None, Some(p), _) => OrderList::Project(p.clone()),
        (None, None, Some(a)) => OrderList::Area(a.clone()),
        _ if row.when == crate::When::Inbox => OrderList::Inbox,
        _ if row.when == crate::When::Someday => OrderList::SomedayGroup(None),
        _ => OrderList::AnytimeGroup(None),
    }];
    if item
        .membership(ctx.today)
        .contains(&ViewKey::System(View::Today))
    {
        let evening = matches!(&row.when, crate::When::On { evening: true, .. });
        lists.push(if evening {
            OrderList::Evening
        } else {
            OrderList::Today
        });
    }
    let ids = [copy.to_owned()];
    for list in lists {
        let order = crate::views::ordered(ctx.conn, &list, ctx.today)?;
        if order.iter().any(|(x, _)| x == original) && order.iter().any(|(x, _)| x == copy) {
            crate::ops::place(ctx, &list, &ids, Some(original), None)?;
        }
    }
    Ok(())
}
