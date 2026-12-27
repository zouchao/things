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
         WHERE k.project_id = i.id AND k.status = 'open' AND k.trashed_at IS NULL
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
                           AND it.item_id = i.id AND it.deleted_at IS NULL)) END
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
    let kind: String = r.get(1)?;
    let id: String = r.get(0)?;
    let template: bool = r.get(17)?;
    let repeat = crate::repeat::info(&id, r.get(33)?, r.get(29)?, r.get(30)?, r.get(31)?);
    Ok(Loaded {
        project: kind == "project",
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
        .filter(|l| l.membership(today).contains(key))
        .collect())
}

/// 侧边栏：系统视图里未完成任务的数量、领域、可见项目和进度。
pub(crate) fn sidebar(conn: &Connection, today: Day) -> Result<Sidebar, CoreError> {
    let all = load_all(conn, today)?;
    let mut counts: Vec<(View, usize)> = View::ALL.iter().map(|v| (*v, 0)).collect();
    let mut today_due = 0;
    // 垃圾箱视图的行数（N16）：任何状态的任务和项目；随项目进去的子项不单独成行。
    let trash_items = all
        .iter()
        .filter(|l| l.system_views(today).contains(View::Trash))
        .count();
    for l in all
        .iter()
        .filter(|l| !l.project && l.row.status == ItemStatus::Open)
    {
        for v in l.system_views(today).iter() {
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
        let children = all.iter().filter(|c| {
            c.row.project_id.as_deref() == Some(&r.id) && !c.row.trashed && !c.template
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
    let order = group_order(conn, std::iter::empty())?;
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
        map.insert(l.row.id.clone(), l.membership(day));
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
        let mut keys = l.membership(today);
        if l.project {
            keys.push(ViewKey::List(ListKey::Project(l.row.id.clone())));
        }
        map.insert(l.row.id, keys);
    }
    Ok(map)
}

/// N11 之前的标签页：全部行按成员筛（`organize::list_page` 原来就地这样写），筛选条取这些行的标签。
pub(crate) fn tag_page(
    conn: &Connection,
    _tags: &[String],
    today: Day,
) -> Result<(Vec<Loaded>, BTreeSet<String>), CoreError> {
    let rows: Vec<Loaded> = load_all(conn, today)?
        .into_iter()
        .filter(|l| {
            let m = l.membership(today);
            !m.is_empty()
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

/// N17 的「有截止日期」，N11 之前的写法（main 上原样）。
pub(crate) fn deadlines(conn: &Connection, today: Day) -> Result<Vec<Section>, CoreError> {
    let mut rows: Vec<Loaded> = load_all(conn, today)?
        .into_iter()
        .filter(|l| {
            let m = l.membership(today);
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
