use rusqlite::Connection;

use crate::{CoreError, Status, TodoRow};

pub(crate) struct Store {
    conn: Connection,
}

impl Store {
    pub(crate) fn open_in_memory() -> Result<Self, CoreError> {
        let conn = Connection::open_in_memory()?;
        conn.execute_batch(
            "PRAGMA foreign_keys = ON;
             CREATE TABLE meta (revision INTEGER NOT NULL);
             INSERT INTO meta (revision) VALUES (0);
             CREATE TABLE items (
               id TEXT PRIMARY KEY,
               title TEXT NOT NULL,
               start_bucket TEXT NOT NULL DEFAULT 'inbox',
               status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','completed')),
               closed_day TEXT,
               CHECK ((status = 'open') = (closed_day IS NULL))
             );",
        )?;
        Ok(Self { conn })
    }

    /// 在同一事务里写入并递增 revision，返回 (新 ID, 新 revision)。
    pub(crate) fn insert_inbox_todo(&self, title: &str) -> Result<(String, u64), CoreError> {
        let id = uuid::Uuid::now_v7().to_string();
        let tx = self.conn.unchecked_transaction()?;
        tx.execute(
            "INSERT INTO items (id, title, start_bucket) VALUES (?1, ?2, 'inbox')",
            (&id, title),
        )?;
        let revision = bump_revision(&tx)?;
        tx.commit()?;
        Ok((id, revision))
    }

    /// 整批成功或整批回滚：任一 ID 不存在时返回 NotFound，事务随 `tx` 丢弃而回滚。
    pub(crate) fn complete(&self, ids: &[String], today: &str) -> Result<u64, CoreError> {
        let tx = self.conn.unchecked_transaction()?;
        for id in ids {
            let exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1)",
                [id],
                |r| r.get(0),
            )?;
            if !exists {
                return Err(CoreError::NotFound { id: id.clone() });
            }
            tx.execute(
                "UPDATE items SET status = 'completed', closed_day = ?2 WHERE id = ?1 AND status = 'open'",
                (id, today),
            )?;
        }
        let revision = bump_revision(&tx)?;
        tx.commit()?;
        Ok(revision)
    }

    pub(crate) fn inbox(&self) -> Result<Vec<TodoRow>, CoreError> {
        let mut stmt = self.conn.prepare(
            "SELECT id, title, status, closed_day FROM items WHERE start_bucket = 'inbox' ORDER BY rowid",
        )?;
        let rows = stmt.query_map([], |r| {
            let status: String = r.get(2)?;
            Ok(TodoRow {
                id: r.get(0)?,
                title: r.get(1)?,
                status: if status == "open" {
                    Status::Open
                } else {
                    Status::Completed
                },
                closed_day: r.get(3)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }
}

fn bump_revision(conn: &Connection) -> Result<u64, CoreError> {
    let revision: i64 = conn.query_row(
        "UPDATE meta SET revision = revision + 1 RETURNING revision",
        [],
        |r| r.get(0),
    )?;
    Ok(revision as u64)
}
