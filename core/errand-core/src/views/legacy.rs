//! 旧的读取路径（N10 及以前，`load_all`）：每次整库读进来，每行 4 个相关子查询，在 Rust 里分视图。
//! 只在测试里编译，`equivalence` 用它对照新路径；`set(true)` 之后这个线程上的视图查询都走这里。
//! 下面的函数是 N11 之前的原样（只把对兄弟函数的调用改成本模块的）。

use std::cell::Cell;
use std::collections::{BTreeSet, HashMap};

use rusqlite::Connection;

use super::*;

thread_local! {
    static ON: Cell<bool> = const { Cell::new(false) };
}

pub(crate) fn on() -> bool {
    ON.with(Cell::get)
}

pub(crate) fn set(on: bool) {
    ON.with(|c| c.set(on));
}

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
       (SELECT group_concat(it.tag_id, ',' ORDER BY COALESCE(tp.sort_order, t.sort_order),
                            t.parent_id IS NOT NULL, t.sort_order, t.id)
          FROM item_tags it JOIN tags t ON t.id = it.tag_id LEFT JOIN tags tp ON tp.id = t.parent_id
         WHERE it.item_id = i.id AND it.deleted_at IS NULL AND t.deleted_at IS NULL),
       (SELECT COUNT(*) FROM checklist_items c WHERE c.item_id = i.id AND c.deleted_at IS NULL),
       (SELECT COUNT(*) FROM checklist_items c
         WHERE c.item_id = i.id AND c.deleted_at IS NULL AND c.done = 1),
       CASE WHEN i.kind = 'project' THEN (SELECT COUNT(*) FROM items AS k
         WHERE k.project_id = i.id AND k.status = 'open' AND k.kind != 'note' AND k.trashed_at IS NULL
           AND k.deleted_at IS NULL AND k.is_template = 0) ELSE 0 END,
       CASE WHEN i.kind = 'project' THEN (SELECT COUNT(*) FROM items AS k
         WHERE k.project_id = i.id AND k.status = 'completed' AND k.trashed_at IS NULL
           AND k.deleted_at IS NULL AND k.is_template = 0) ELSE 0 END,
       -- K4：继承的标签 = 所在领域（直接的，或项目所在的）的标签 + 所在项目的标签，去掉自己已有的。
       CASE WHEN COALESCE(i.area_id, p.area_id, i.project_id) IS NOT NULL THEN
         (SELECT group_concat(t.id, ',' ORDER BY COALESCE(tp.sort_order, t.sort_order),
                              t.parent_id IS NOT NULL, t.sort_order, t.id)
            FROM tags t LEFT JOIN tags tp ON tp.id = t.parent_id
           WHERE t.deleted_at IS NULL
             AND (EXISTS(SELECT 1 FROM area_tags at WHERE at.tag_id = t.id
                           AND at.area_id = COALESCE(i.area_id, p.area_id) AND at.deleted_at IS NULL)
                  OR EXISTS(SELECT 1 FROM item_tags pt WHERE pt.tag_id = t.id
                           AND pt.item_id = i.project_id AND pt.deleted_at IS NULL))
             AND NOT EXISTS(SELECT 1 FROM item_tags it WHERE it.tag_id = t.id
                           AND it.item_id = i.id AND it.deleted_at IS NULL)) END,
       i.kind = 'note' AND EXISTS(SELECT 1 FROM headings AS h
         WHERE h.id = i.heading_id AND h.archived_at IS NOT NULL)
FROM items AS i LEFT JOIN items AS p ON p.id = i.project_id
LEFT JOIN areas AS a ON a.id = i.area_id";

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
        Some(Rc::new(Parent {
            open: r.get(23)?,
            gone: r.get(24)?,
            bucket: r.get(25)?,
            start_date: day(r.get(26)?),
            template: r.get(32)?,
            // 旧路径在 SQL 里取所属的名字和继承的标签，不用这两个。
            title: String::new(),
            area_id: None,
        }))
    } else {
        None
    };
    let kind = ItemKind::parse(&r.get::<_, String>(1)?);
    let id: String = r.get(0)?;
    let template: bool = r.get(17)?;
    let repeat = crate::repeat::info(&id, r.get(33)?, r.get(29)?, r.get(30)?, r.get(31)?);
    Ok(Loaded {
        project: kind == ItemKind::Project,
        note: kind == ItemKind::Note,
        heading_archived: r.get(40)?,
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
            tag_ids: r
                .get::<_, Option<String>>(34)?
                .map(|s| s.split(',').map(str::to_owned).collect())
                .unwrap_or_default(),
            inherited_tag_ids: r
                .get::<_, Option<String>>(39)?
                .map(|s| s.split(',').map(str::to_owned).collect())
                .unwrap_or_default(),
            checklist_total: r.get::<_, i64>(35)? as usize,
            checklist_done: r.get::<_, i64>(36)? as usize,
            project_open: r.get::<_, i64>(37)? as usize,
            project_completed: r.get::<_, i64>(38)? as usize,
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
    })
}

fn finished(mut l: Loaded, today: Day) -> Loaded {
    l.finish(today);
    l.row.in_today = system_views(&l, today).contains(&View::Today);
    l
}

/// 手动排序的列表：读法和视图一样，整库读进来再筛。
pub(crate) fn ordered(
    conn: &Connection,
    list: &OrderList,
    key: &ViewKey,
    today: Day,
) -> Result<Vec<(String, Option<f64>)>, CoreError> {
    Ok(in_list_order(members(conn, key, today)?, list, today))
}

/// 全部未永久删除的行。视图在 Rust 里按 `membership` 过滤：规则只有一份。
pub(crate) fn load_all(conn: &Connection, today: Day) -> Result<Vec<Loaded>, CoreError> {
    let mut stmt = conn.prepare_cached(&format!("{SELECT} WHERE i.deleted_at IS NULL"))?;
    let rows = stmt.query_map([], read)?;
    Ok(rows
        .map(|r| r.map(|l| finished(l, today)))
        .collect::<Result<_, _>>()?)
}

/// 指定的行（含已永久删除的，它们不属于任何视图）。
pub(crate) fn load_ids(
    conn: &Connection,
    ids: &[String],
    today: Day,
) -> Result<Vec<Loaded>, CoreError> {
    let json = serde_json_array(ids);
    let mut stmt = conn.prepare_cached(&format!(
        "{SELECT} WHERE i.id IN (SELECT value FROM json_each(?1))"
    ))?;
    let rows = stmt.query_map([json], read)?;
    Ok(rows
        .map(|r| r.map(|l| finished(l, today)))
        .collect::<Result<_, _>>()?)
}

pub(crate) fn members(
    conn: &Connection,
    key: &ViewKey,
    today: Day,
) -> Result<Vec<Loaded>, CoreError> {
    Ok(load_all(conn, today)?
        .into_iter()
        .filter(|l| membership(l, today).contains(key))
        .collect())
}

/// 侧边栏：系统视图里未完成任务的数量（今天也数项目，N36）、领域、可见项目和进度。
pub(crate) fn sidebar(conn: &Connection, today: Day) -> Result<Sidebar, CoreError> {
    let all = load_all(conn, today)?;
    let mut counts: Vec<(View, usize)> = View::ALL.iter().map(|v| (*v, 0)).collect();
    let (mut today_due, mut inbox_due) = (0, 0);
    // 垃圾箱视图的行数（N16）：任何状态的任务和项目；随项目进去的子项不单独成行。
    let trash_items = all
        .iter()
        .filter(|l| system_views(l, today).contains(&View::Trash))
        .count();
    for l in all
        .iter()
        .filter(|l| !l.note && l.row.status == ItemStatus::Open)
    {
        let due = l.deadline.is_some_and(|d| d <= today);
        for v in system_views(l, today) {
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
        let children = all.iter().filter(|c| {
            c.row.project_id.as_deref() == Some(&r.id) && !c.row.trashed && !c.template && !c.note
        });
        let (mut open, mut completed) = (0, 0);
        for c in children {
            match c.row.status {
                ItemStatus::Open => open += 1,
                ItemStatus::Completed => completed += 1,
                ItemStatus::Canceled => {}
            }
        }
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

/// 「所有项目」（K3，all-projects-mac.jpg）：未关闭的项目按侧边栏顺序，不在领域里的在最前面（普通组），
/// 再每个领域一组（`Container`，标题是领域名）；每组后面跟着它以后的项目（`Later`，某天、开始日在以后）。
/// 只有以后的项目的领域也有标题；没有项目的领域不出现。最后是已关闭的项目（`Logged`，按关闭时间倒序）。
/// 回收的、重复模板不在里面。行的 `project_open` / `project_completed` 和侧边栏同一个口径（不含已取消）。
pub(crate) fn all_projects(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    let all = load_all(conn, today)?;
    let order = group_order(conn)?;
    let mut projects: Vec<&Loaded> = all
        .iter()
        .filter(|l| l.project && !l.row.trashed && !l.template)
        .collect();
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

/// 全部行此刻所在的视图：跨日前后各取一次（DayClock）。
pub(crate) fn all_memberships(
    conn: &Connection,
    day: Day,
) -> Result<HashMap<String, Vec<ViewKey>>, CoreError> {
    let mut stmt = conn.prepare_cached(&format!("{SELECT} WHERE i.deleted_at IS NULL"))?;
    let rows = stmt.query_map([], read)?;
    let mut map = HashMap::new();
    for l in rows {
        let l = l?;
        map.insert(l.row.id.clone(), membership(&l, day));
    }
    Ok(map)
}

/// 命令前后的成员（`views::membership_map`）：整库读进来，挑出这些项和它们的子项；项目另加自己的列表。
pub(crate) fn membership_map(
    conn: &Connection,
    ids: &[String],
    today: Day,
) -> Result<HashMap<String, Vec<ViewKey>>, CoreError> {
    let mut stmt = conn.prepare_cached(SELECT)?;
    let rows = stmt.query_map([], read)?;
    let mut map = HashMap::new();
    for l in rows {
        let l = l?;
        let child = l.row.project_id.as_ref().is_some_and(|p| ids.contains(p));
        if !child && !ids.contains(&l.row.id) {
            continue;
        }
        let mut keys = membership(&l, today);
        if l.project {
            keys.push(ViewKey::List(ListKey::Project(l.row.id.clone())));
        }
        map.insert(l.row.id, keys);
    }
    Ok(map)
}

/// N11 之前的标签页：全部行按成员筛（`queries::list_page` 原来就地这样写），筛选条取这些行的标签。
pub(crate) fn tag_page(
    conn: &Connection,
    _tags: &[String],
    today: Day,
) -> Result<(Vec<Loaded>, BTreeSet<String>), CoreError> {
    let rows: Vec<Loaded> = load_all(conn, today)?
        .into_iter()
        .filter(|l| {
            let m = membership(l, today);
            !m.is_empty()
                && !put_away(l)
                && !m.contains(&ViewKey::System(View::Trash))
                && !m.contains(&ViewKey::System(View::Logbook))
        })
        .collect();
    let shown = rows
        .iter()
        .flat_map(|l| {
            l.row
                .tag_ids
                .iter()
                .chain(&l.row.inherited_tag_ids)
                .cloned()
        })
        .collect();
    Ok((rows, shown))
}

/// N30 的「拷贝项目」：整库读进来，挑这个项目里没回收的。
pub(crate) fn project_contents(
    conn: &Connection,
    project: &str,
    today: Day,
) -> Result<Vec<ItemRow>, CoreError> {
    let mut rows: Vec<Loaded> = load_all(conn, today)?
        .into_iter()
        .filter(|l| l.row.project_id.as_deref() == Some(project) && !l.row.trashed)
        .collect();
    sort_rows(&mut rows);
    later_last(&mut rows, today);
    Ok(rows.into_iter().map(|l| l.row).collect())
}

/// N17 的「有截止日期」，N11 之前的写法（main 上原样）。
pub(crate) fn deadlines(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    let mut rows: Vec<Loaded> = load_all(conn, today)?
        .into_iter()
        .filter(|l| {
            let m = membership(l, today);
            // 模板留在所属项目、领域的列表里（`lists`），这里要单独去掉。
            l.deadline.is_some()
                && !l.template
                && !l.parent.as_ref().is_some_and(|p| p.template)
                && !m.is_empty()
                && !m.contains(&ViewKey::System(View::Trash))
                && !m.contains(&ViewKey::System(View::Logbook))
        })
        .collect();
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

// ---- 成员规则和分组：N32 之前的原样，加上 N31 的注（main 上的写法）。N32 改了 `Loaded::system_views`、`lists`、`group_order` 和 `grouped`，
// 两条路径共用它们的话，等价测试就是自己比自己。

/// 系统视图成员。优先级：墓碑 → 垃圾箱 → 已归档 → 决策表。
fn system_views(l: &Loaded, today: Day) -> Vec<View> {
    let r = &l.row;
    if l.deleted || l.template {
        return Vec::new();
    }
    if l.parent.as_ref().is_some_and(|p| p.template) {
        return Vec::new();
    }
    if r.trashed {
        return vec![View::Trash];
    }
    // 项目在垃圾箱或已永久删除：子项随项目出现在垃圾箱，不单独成行。
    if l.parent.as_ref().is_some_and(|p| p.gone) {
        return Vec::new();
    }
    if r.logged {
        return vec![View::Logbook];
    }
    // 已关闭的项目不再贡献活动子项。
    if l.heading_archived || l.parent.as_ref().is_some_and(|p| !p.open) {
        return Vec::new();
    }
    let d = l.day(today);
    let due = l.deadline.is_some_and(|x| x <= d);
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
            } else if l.deadline.is_some() {
                push(View::Upcoming);
            }
        }
        When::Anytime => {
            if due {
                push(View::Today);
            }
            push(View::Anytime);
            if !due && l.deadline.is_some() {
                push(View::Upcoming);
            }
        }
        When::On { .. } => {
            let start = l.start_date.expect("dated item has a start date");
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
    let parent_dormant = l
        .parent
        .as_ref()
        .is_some_and(|p| Loaded::dormant(&p.bucket, p.start_date, d));
    if parent_dormant && matches!(r.when, When::Anytime | When::Inbox) {
        views.retain(|v| !matches!(v, View::Anytime | View::Upcoming));
    }
    views.sort_by_key(|v| view_rank(*v));
    views
}

/// 所在的领域、项目、分组标题列表：已归档和回收的项不在容器的活动列表里。
fn lists(l: &Loaded) -> Vec<ListKey> {
    let r = &l.row;
    // 模板留在所属容器里（显示为模板行，可在那里编辑），不进系统视图。
    if l.deleted || r.trashed || r.logged {
        return Vec::new();
    }
    if l.parent.as_ref().is_some_and(|p| p.gone) {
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

/// N31：随分组归档、随项目关闭收起来的注。
fn put_away(l: &Loaded) -> bool {
    l.row.kind == ItemKind::Note
        && (l.heading_archived || l.parent.as_ref().is_some_and(|p| !p.open))
}

fn membership(l: &Loaded, today: Day) -> Vec<ViewKey> {
    let mut keys: Vec<ViewKey> = system_views(l, today)
        .into_iter()
        .map(ViewKey::System)
        .collect();
    keys.extend(lists(l).into_iter().map(ViewKey::List));
    keys
}

pub(crate) fn group_order(
    conn: &Connection,
) -> Result<HashMap<ListKey, (GroupRank, String)>, CoreError> {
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

pub(crate) fn grouped(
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
