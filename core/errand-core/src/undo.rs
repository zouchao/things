//! 撤销/重做（T10、design.md §4.4）。
//!
//! 栈放在连接自己的 TEMP 表里：和业务写入同一个事务提交或回滚，连接关闭（重启、恢复）即清空。
//! 每一步记录受影响行的前后镜像（`json_object` 生成的整行 JSON）。撤销把行还原成前镜像，
//! 重做还原成后镜像；还原前先确认当前值仍是预期镜像（忽略 `version`、`updated_at`），
//! 否则返回冲突，不覆盖其他窗口写入的新值。

use rusqlite::{Connection, OptionalExtension};

use crate::CoreError;

/// 撤销栈最多保留的组数；更早的组被淘汰。
pub const UNDO_LIMIT: usize = 50;

pub(crate) const UNDO_SCHEMA: &str = "
CREATE TEMP TABLE IF NOT EXISTS undo_groups (
  id INTEGER PRIMARY KEY, group_id TEXT NOT NULL UNIQUE,
  stack TEXT NOT NULL CHECK (stack IN ('undo','redo')),
  label TEXT NOT NULL,
  pos INTEGER NOT NULL            -- 栈内顺序：越大越新，撤销/重做时移到对面栈顶
);
CREATE TEMP TABLE IF NOT EXISTS undo_rows (
  group_ref INTEGER NOT NULL REFERENCES undo_groups(id) ON DELETE CASCADE,
  n INTEGER NOT NULL, tbl TEXT NOT NULL, row_id TEXT NOT NULL,
  before TEXT, after TEXT,        -- NULL 表示该行不存在
  PRIMARY KEY (group_ref, n)
);
";

/// 一次用户命令的撤销组：写之前 `touch` 每个将要改动的行，提交事务前 `record`。
pub(crate) struct Group {
    label: &'static str,
    rows: Vec<Touched>,
}

struct Touched {
    table: &'static str,
    id: String,
    before: Option<String>,
}

impl Group {
    pub(crate) fn new(label: &'static str) -> Self {
        Self {
            label,
            rows: Vec::new(),
        }
    }

    /// 记下行的前镜像；同一行只记第一次。新建的行在插入前调用，前镜像为空。
    pub(crate) fn touch(
        &mut self,
        conn: &Connection,
        table: &'static str,
        id: &str,
    ) -> Result<(), CoreError> {
        if self.rows.iter().any(|r| r.table == table && r.id == id) {
            return Ok(());
        }
        let before = image(conn, table, id)?;
        self.rows.push(Touched {
            table,
            id: id.to_owned(),
            before,
        });
        Ok(())
    }

    /// 写入撤销栈并清空重做栈。没有任何行真正改变时什么都不记，也不清重做，返回 false。
    pub(crate) fn record(self, conn: &Connection) -> Result<bool, CoreError> {
        let mut changed = Vec::with_capacity(self.rows.len());
        for row in self.rows {
            let after = image(conn, row.table, &row.id)?;
            if after != row.before {
                changed.push((row, after));
            }
        }
        if changed.is_empty() {
            return Ok(false);
        }
        conn.execute("DELETE FROM temp.undo_groups WHERE stack = 'redo'", [])?;
        let group_ref: i64 = conn.query_row(
            "INSERT INTO temp.undo_groups (group_id, stack, label, pos)
             VALUES (?1, 'undo', ?2, (SELECT COALESCE(MAX(pos), 0) + 1 FROM temp.undo_groups))
             RETURNING id",
            (uuid::Uuid::now_v7().to_string(), self.label),
            |r| r.get(0),
        )?;
        let mut insert = conn.prepare_cached(
            "INSERT INTO temp.undo_rows (group_ref, n, tbl, row_id, before, after)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
        )?;
        for (n, (row, after)) in changed.iter().enumerate() {
            insert.execute((group_ref, n as i64, row.table, &row.id, &row.before, after))?;
        }
        trim(conn)?;
        Ok(true)
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub(crate) enum Direction {
    Undo,
    Redo,
}

/// 下一步撤销或重做会改动的行 (表, ID)，按组内顺序；栈空时为空。
/// 命令层在执行前用它取受影响项的视图成员。
pub(crate) fn peek(
    conn: &Connection,
    direction: Direction,
) -> Result<Vec<(String, String)>, CoreError> {
    let from = match direction {
        Direction::Undo => "undo",
        Direction::Redo => "redo",
    };
    let mut stmt = conn.prepare_cached(
        "SELECT tbl, row_id FROM temp.undo_rows WHERE group_ref =
           (SELECT id FROM temp.undo_groups WHERE stack = ?1 ORDER BY pos DESC LIMIT 1)
         ORDER BY n",
    )?;
    let rows = stmt
        .query_map([from], |r| Ok((r.get(0)?, r.get(1)?)))?
        .collect::<Result<_, _>>()?;
    Ok(rows)
}

/// 被撤销/重做改动的一行。
pub(crate) struct Applied {
    pub(crate) table: String,
    pub(crate) id: String,
}

/// 在调用方的写事务里执行一步撤销或重做，返回改动过的行（按组内顺序）。
/// 冲突或空栈时返回错误，调用方回滚事务，两个栈保持原样。
pub(crate) fn step(
    conn: &Connection,
    direction: Direction,
    now: i64,
) -> Result<Vec<Applied>, CoreError> {
    let (from, to) = match direction {
        Direction::Undo => ("undo", "redo"),
        Direction::Redo => ("redo", "undo"),
    };
    let group: Option<i64> = conn
        .query_row(
            "SELECT id FROM temp.undo_groups WHERE stack = ?1 ORDER BY pos DESC LIMIT 1",
            [from],
            |r| r.get(0),
        )
        .optional()?;
    let Some(group) = group else {
        return Err(match direction {
            Direction::Undo => CoreError::NothingToUndo,
            Direction::Redo => CoreError::NothingToRedo,
        });
    };
    // 撤销倒序还原（先删子行再删父行），重做正序。
    let order = match direction {
        Direction::Undo => "DESC",
        Direction::Redo => "ASC",
    };
    let rows: Vec<(String, String, Option<String>, Option<String>)> = conn
        .prepare(&format!(
            "SELECT tbl, row_id, before, after FROM temp.undo_rows
             WHERE group_ref = ?1 ORDER BY n {order}"
        ))?
        .query_map([group], |r| {
            Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?))
        })?
        .collect::<Result<_, _>>()?;
    let mut applied = Vec::with_capacity(rows.len());
    for (table, id, before, after) in rows {
        let (expect, target) = match direction {
            Direction::Undo => (after, before),
            Direction::Redo => (before, after),
        };
        let current = image(conn, &table, &id)?;
        if !same_content(conn, current.as_deref(), expect.as_deref())? {
            return Err(CoreError::Conflict { id });
        }
        restore_row(conn, &table, &id, target.as_deref(), now)?;
        applied.push(Applied { table, id });
    }
    conn.execute(
        "UPDATE temp.undo_groups SET stack = ?2,
           pos = (SELECT MAX(pos) + 1 FROM temp.undo_groups) WHERE id = ?1",
        (group, to),
    )?;
    if direction == Direction::Redo {
        trim(conn)?;
    }
    Ok(applied)
}

/// 菜单用的撤销/重做状态。
#[derive(Debug, Clone, PartialEq, Eq, Default)]
pub struct History {
    undo_label: Option<String>,
    redo_label: Option<String>,
}

impl History {
    pub fn can_undo(&self) -> bool {
        self.undo_label.is_some()
    }

    pub fn can_redo(&self) -> bool {
        self.redo_label.is_some()
    }

    /// 下一步撤销对应的命令 ID（如 `todo.complete`），界面层据此生成「撤销完成」菜单文案。
    pub fn undo_label(&self) -> Option<&str> {
        self.undo_label.as_deref()
    }

    pub fn redo_label(&self) -> Option<&str> {
        self.redo_label.as_deref()
    }
}

pub(crate) fn history(conn: &Connection) -> Result<History, CoreError> {
    let top = |stack: &str| -> Result<Option<String>, CoreError> {
        Ok(conn
            .query_row(
                "SELECT label FROM temp.undo_groups WHERE stack = ?1 ORDER BY pos DESC LIMIT 1",
                [stack],
                |r| r.get(0),
            )
            .optional()?)
    };
    Ok(History {
        undo_label: top("undo")?,
        redo_label: top("redo")?,
    })
}

fn trim(conn: &Connection) -> Result<(), CoreError> {
    conn.execute(
        "DELETE FROM temp.undo_groups WHERE stack = 'undo' AND id NOT IN
           (SELECT id FROM temp.undo_groups WHERE stack = 'undo' ORDER BY pos DESC LIMIT ?1)",
        [UNDO_LIMIT as i64],
    )?;
    Ok(())
}

fn columns(conn: &Connection, table: &str) -> Result<Vec<String>, CoreError> {
    let mut stmt = conn.prepare_cached("SELECT name FROM pragma_table_info(?1) ORDER BY cid")?;
    let cols = stmt
        .query_map([table], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    Ok(cols)
}

/// 整行镜像：按列顺序的 JSON 对象；行不存在为 `None`。表名和列名来自代码与 schema，不来自用户输入。
fn image(conn: &Connection, table: &str, id: &str) -> Result<Option<String>, CoreError> {
    let pairs: Vec<String> = columns(conn, table)?
        .iter()
        .map(|c| format!("'{c}', \"{c}\""))
        .collect();
    let sql = format!(
        "SELECT json_object({}) FROM main.\"{table}\" WHERE id = ?1",
        pairs.join(", ")
    );
    Ok(conn
        .prepare_cached(&sql)?
        .query_row([id], |r| r.get(0))
        .optional()?)
}

/// 业务内容相同：忽略每次写入都会变的 `version` 与 `updated_at`。
fn same_content(conn: &Connection, a: Option<&str>, b: Option<&str>) -> Result<bool, CoreError> {
    match (a, b) {
        (None, None) => Ok(true),
        (Some(a), Some(b)) => Ok(conn.query_row(
            "SELECT json_remove(?1, '$.version', '$.updated_at')
                 = json_remove(?2, '$.version', '$.updated_at')",
            [a, b],
            |r| r.get(0),
        )?),
        _ => Ok(false),
    }
}

/// 把一行改成镜像内容；`None` 删除该行。版本号继续递增、`updated_at` 取当前时间：
/// 撤销是一次新的写入，不是时间回拨。
fn restore_row(
    conn: &Connection,
    table: &str,
    id: &str,
    target: Option<&str>,
    now: i64,
) -> Result<(), CoreError> {
    let Some(img) = target else {
        // 别处已给这一行挂了子行（清单、标签）：删不掉就是冲突，不级联删别人的数据。
        return match conn.execute(&format!("DELETE FROM main.\"{table}\" WHERE id = ?1"), [id]) {
            Ok(_) => Ok(()),
            Err(rusqlite::Error::SqliteFailure(e, _))
                if e.extended_code == rusqlite::ffi::SQLITE_CONSTRAINT_FOREIGNKEY =>
            {
                Err(CoreError::Conflict { id: id.to_owned() })
            }
            Err(e) => Err(e.into()),
        };
    };
    let cols = columns(conn, table)?;
    let value = |c: &str| {
        match c {
        "updated_at" => "?3".to_owned(),
        "version" => format!(
            "COALESCE((SELECT version FROM main.\"{table}\" WHERE id = ?2), json_extract(?1, '$.version')) + 1"
        ),
        _ => format!("json_extract(?1, '$.{c}')"),
    }
    };
    let exists: bool = conn.query_row(
        &format!("SELECT EXISTS(SELECT 1 FROM main.\"{table}\" WHERE id = ?1)"),
        [id],
        |r| r.get(0),
    )?;
    let sql = if exists {
        let sets: Vec<String> = cols
            .iter()
            .filter(|c| *c != "id")
            .map(|c| format!("\"{c}\" = {}", value(c)))
            .collect();
        format!(
            "UPDATE main.\"{table}\" SET {} WHERE id = ?2",
            sets.join(", ")
        )
    } else {
        let names: Vec<String> = cols.iter().map(|c| format!("\"{c}\"")).collect();
        let values: Vec<String> = cols.iter().map(|c| value(c)).collect();
        format!(
            "INSERT INTO main.\"{table}\" ({}) VALUES ({})",
            names.join(", "),
            values.join(", ")
        )
    };
    conn.execute(&sql, rusqlite::params![img, id, now])?;
    Ok(())
}
