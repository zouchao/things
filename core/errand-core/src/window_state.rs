//! 窗口布局（N2，design.md §4.10）：重启后恢复每个主窗口的列表、位置、大小和侧边栏。
//!
//! 布局是本机的界面状态，不是用户数据：存在库里（`ERRAND_DATA_DIR` 的试用库各有各的布局），
//! 但写入不经命令管线——不进撤销栈、不递增 revision、不发变更通知、不进搜索投影，
//! 将来的同步也不带它（见 `DEVICE_LOCAL_TABLES`）。

use rusqlite::{params, Connection, OptionalExtension};

use crate::date::Day;
use crate::{views, CoreError, View};

/// 只属于这台设备的表：撤销、搜索和将来的同步都不碰它们。
pub const DEVICE_LOCAL_TABLES: &[&str] = &["window_state"];

/// 一个主窗口。坐标是 AppKit 的屏幕坐标（左下角原点，单位 pt）；Windows 端自己约定、自己换算。
#[derive(Debug, Clone, PartialEq)]
pub struct WindowState {
    /// 视图键：`today`、`project:<id>`、`area:<id>`、`tag:<id>`、`all_projects` 等，与 `errand://show?view=` 同一套。
    pub view: String,
    pub x: f64,
    pub y: f64,
    pub width: f64,
    pub height: f64,
    /// 窗口所在屏幕的标识（macOS 是 `NSScreenNumber`）；屏幕不在了由界面层换到别的屏幕。
    pub screen: Option<String>,
    /// Slim Mode：侧边栏收起。
    pub sidebar_hidden: bool,
    pub sidebar_width: f64,
}

/// 列表不在了（删掉的项目、领域、标签，进了垃圾箱的项目）时打开的列表。
pub const FALLBACK_VIEW: &str = "today";

/// 整体替换：`windows` 按从后到前的叠放顺序，key 窗口在最后。一个事务，失败时保留原布局。
pub(crate) fn save(conn: &Connection, windows: &[WindowState]) -> Result<(), CoreError> {
    for (i, w) in windows.iter().enumerate() {
        let finite = [w.x, w.y, w.width, w.height, w.sidebar_width]
            .iter()
            .all(|v| v.is_finite());
        if !finite || w.width <= 0.0 || w.height <= 0.0 || w.sidebar_width < 0.0 {
            return Err(CoreError::Invalid {
                reason: format!("window {i}: frame must be finite with a positive size"),
            });
        }
    }
    let tx = rusqlite::Transaction::new_unchecked(conn, rusqlite::TransactionBehavior::Immediate)?;
    tx.execute("DELETE FROM window_state", [])?;
    let now = crate::store::now_ms();
    for (i, w) in windows.iter().enumerate() {
        tx.execute(
            "INSERT INTO window_state (position, view, x, y, width, height, screen, sidebar_hidden,
                                       sidebar_width, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
            params![
                i as i64,
                w.view,
                w.x,
                w.y,
                w.width,
                w.height,
                w.screen,
                w.sidebar_hidden,
                w.sidebar_width,
                now
            ],
        )?;
    }
    tx.commit()?;
    Ok(())
}

/// 上次存下的布局，顺序同 `save`。打不开的列表换成今天，别的字段原样。
pub(crate) fn load(conn: &Connection, today: Day) -> Result<Vec<WindowState>, CoreError> {
    let mut windows: Vec<WindowState> = conn
        .prepare(
            "SELECT view, x, y, width, height, screen, sidebar_hidden, sidebar_width
             FROM window_state ORDER BY position",
        )?
        .query_map([], |r| {
            Ok(WindowState {
                view: r.get(0)?,
                x: r.get(1)?,
                y: r.get(2)?,
                width: r.get(3)?,
                height: r.get(4)?,
                screen: r.get(5)?,
                sidebar_hidden: r.get(6)?,
                sidebar_width: r.get(7)?,
            })
        })?
        .collect::<Result<_, _>>()?;
    for w in &mut windows {
        if !can_show(conn, &w.view, today)? {
            w.view = FALLBACK_VIEW.into();
        }
    }
    Ok(windows)
}

/// 这个视图键现在还能打开吗。
fn can_show(conn: &Connection, view: &str, today: Day) -> Result<bool, CoreError> {
    if View::parse(view).is_some() || views::is_special_list(view) {
        return Ok(true);
    }
    let Some((kind, id)) = view.split_once(':') else {
        return Ok(false);
    };
    let sql = match kind {
        // 某一天的页（N34）到那一天就完了：它的任务这时都在「今天」里。
        "day" => return Ok(Day::parse(id).is_some_and(|d| d > today)),
        // 进了垃圾箱的项目不再是可以打开的列表（侧边栏里也没有它）。
        "project" => {
            "SELECT 1 FROM items WHERE id = ?1 AND kind = 'project'
               AND deleted_at IS NULL AND trashed_at IS NULL"
        }
        "area" => "SELECT 1 FROM areas WHERE id = ?1 AND deleted_at IS NULL",
        "heading" => {
            "SELECT 1 FROM headings h JOIN items p ON p.id = h.project_id
             WHERE h.id = ?1 AND h.deleted_at IS NULL AND p.deleted_at IS NULL AND p.trashed_at IS NULL"
        }
        "tag" => "SELECT 1 FROM tags WHERE id = ?1 AND deleted_at IS NULL",
        _ => return Ok(false),
    };
    Ok(conn.query_row(sql, [id], |_| Ok(())).optional()?.is_some())
}
