//! 只读查询（N49）：界面读数据的那一面，和写命令分开。写命令在 `ops` 和 `organize`，
//! 这里只有 `SELECT`：不改一行、不加 `version`、不进撤销组、不递增 revision。
//!
//! `Core` 上的同名方法只是转发到这里，签名不变；Windows 端要照着写的契约就是下面这些函数。
//! 两个例外是 `live_tag` 和 `children_of`：写命令也要用它们校验和数数，留在这里给两边共用，
//! 不再各留一份。
//!
//! 列表页的成员本身由 `views` 推导（design.md §4.1）；这里做的是页面上的事：标签筛选条、
//! 标签交集筛选（N44）、隐藏以后的项（T26d）、项目页末尾的已归档任务（L3）。

use std::collections::HashMap;

use rusqlite::{Connection, OptionalExtension};

use crate::date::Day;
use crate::domain::{
    ChecklistRow, DeletePreview, HeadingRow, ItemStatus, ListKey, ListPage, ListQuery, PageKey,
    SearchPage, Section, SectionKind, TagRow, TagState, ViewKey, When,
};
use crate::views;
use crate::{CoreError, View};

#[cfg(test)]
mod tests;

// MARK: 清单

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

// MARK: 标签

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

/// 未删除的标签，返回它的父标签 ID（没有父标签是 `None`）；标签不存在返回 `not_found`。
/// 写命令拿它校验标签在不在（`RenameTag`、`SetTagParent`、`ToggleTag`…），标签页和继续搜索
/// 拿它校验筛选用的标签，所以放在读模块里给两边共用。
pub(crate) fn live_tag(conn: &Connection, id: &str) -> Result<Option<String>, CoreError> {
    conn.query_row(
        "SELECT parent_id FROM tags WHERE id = ?1 AND deleted_at IS NULL",
        [id],
        |r| r.get(0),
    )
    .optional()?
    .ok_or_else(|| CoreError::NotFound { id: id.to_owned() })
}

/// 一个标签和它的子标签：按父标签筛选时也包括子标签。
fn family(all: &[TagRow], tag: &str) -> Vec<String> {
    all.iter()
        .filter(|t| t.id == tag || t.parent_id.as_deref() == Some(tag))
        .map(|t| t.id.clone())
        .collect()
}

/// 一行算有的全部标签：自己的和继承的（K4）。筛选、筛选条都看它；行上只显示自己的。
fn all_tags_of(row: &crate::ItemRow) -> impl Iterator<Item = &str> {
    row.tag_ids
        .iter()
        .chain(&row.inherited_tag_ids)
        .map(String::as_str)
}

// MARK: 分组标题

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

// MARK: 垃圾箱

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
/// 「清空垃圾箱」的确认数量（`empty_trash_preview`）和命令本身都数它，两边共用这一份。
pub(crate) fn children_of(
    conn: &Connection,
    projects: &[String],
) -> Result<Vec<String>, CoreError> {
    Ok(conn
        .prepare_cached(
            "SELECT id FROM items WHERE project_id IN (SELECT value FROM json_each(?1))
               AND trashed_at IS NULL AND deleted_at IS NULL ORDER BY sort_order, id",
        )?
        .query_map([views::serde_json_array(projects)], |r| r.get(0))?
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

// MARK: 删除前的影响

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

// MARK: 继续搜索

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
