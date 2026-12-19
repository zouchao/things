use std::path::{Path, PathBuf};
use std::time::Duration;

use rusqlite::{params, Connection, OptionalExtension};

use crate::backup;
use crate::migrations;
use crate::search::{normalize_for_search, SearchHit, SearchScope, NORMALIZATION_VERSION};
use crate::undo;
use crate::{CoreError, ImportBatch, Status, TodoRow};

/// 别的连接持有写锁时最多等这么久，超时返回可重试的存储错误。
const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

/// Quick Find 最多返回的任务数（design.md §4.7）；项目不计入。
const QUICK_FIND_TODOS: usize = 8;
/// 单次搜索的行数上限：界面按需分页，核心不把上万行一次搬过 FFI。
/// Quick Find 也先取这么多，再截断任务数，项目不占任务名额。
const SEARCH_LIMIT: usize = 200;

pub(crate) struct Store {
    conn: Connection,
    /// 磁盘库路径；内存库为 `None`，不做快照。
    path: Option<PathBuf>,
}

impl Store {
    pub(crate) fn open_in_memory() -> Result<Self, CoreError> {
        Self::init(Connection::open_in_memory()?, None)
    }

    /// 打开或新建磁盘库：WAL 让读快照不阻塞写，写者遇锁等待 `BUSY_TIMEOUT`。
    /// 先收尾被打断的恢复，再按 `schema_migrations` 补跑迁移（有数据时先做迁移前快照）。
    pub(crate) fn open(path: &Path) -> Result<Self, CoreError> {
        backup::recover_interrupted_restore(path)?;
        Self::open_file(path, Some(path))
    }

    /// `snapshot_to`：迁移前快照写到哪个库的快照目录；恢复试开候选库时为 `None`。
    pub(crate) fn open_file(path: &Path, snapshot_to: Option<&Path>) -> Result<Self, CoreError> {
        let conn = Connection::open(path)?;
        conn.busy_timeout(BUSY_TIMEOUT)?;
        let mode: String = conn.query_row("PRAGMA journal_mode = WAL", [], |r| r.get(0))?;
        if !mode.eq_ignore_ascii_case("wal") {
            return Err(CoreError::Storage(rusqlite::Error::InvalidParameterName(
                format!("journal_mode stayed {mode}"),
            )));
        }
        Self::init(conn, snapshot_to.map(Path::to_owned))
    }

    fn init(conn: Connection, path: Option<PathBuf>) -> Result<Self, CoreError> {
        conn.execute_batch("PRAGMA foreign_keys = ON;")?;
        migrations::migrate(&conn, path.as_deref())?;
        // IMMEDIATE：两个连接同时首次打开时，初始行只写一次。
        let tx =
            rusqlite::Transaction::new_unchecked(&conn, rusqlite::TransactionBehavior::Immediate)?;
        let version: Option<i64> = tx
            .query_row("SELECT search_norm_version FROM meta", [], |r| r.get(0))
            .optional()?;
        match version {
            None => {
                tx.execute(
                    "INSERT INTO meta (revision, search_norm_version) VALUES (0, ?1)",
                    [NORMALIZATION_VERSION],
                )?;
            }
            Some(v) if v != NORMALIZATION_VERSION => {
                rebuild_search(&tx)?;
                tx.execute(
                    "UPDATE meta SET search_norm_version = ?1",
                    [NORMALIZATION_VERSION],
                )?;
            }
            Some(_) => {}
        }
        tx.commit()?;
        // 撤销栈是这个连接的 TEMP 表：每次打开都是空的。
        conn.execute_batch(undo::UNDO_SCHEMA)?;
        Ok(Self { conn, path })
    }

    /// 写事务一开始就拿写锁（IMMEDIATE）：撤销组要先读前镜像再写，
    /// 从读锁升级到写锁在 WAL 下遇到并发写者会直接返回 BUSY，不走 busy_timeout 等待。
    fn write_tx(&self) -> Result<rusqlite::Transaction<'_>, CoreError> {
        Ok(rusqlite::Transaction::new_unchecked(
            &self.conn,
            rusqlite::TransactionBehavior::Immediate,
        )?)
    }

    pub(crate) fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    pub(crate) fn conn(&self) -> &Connection {
        &self.conn
    }

    /// 在同一事务里写入、记撤销组并递增 revision，返回 (新 ID, 新 revision)。
    pub(crate) fn insert_inbox_todo(&self, title: &str) -> Result<(String, u64), CoreError> {
        let id = uuid::Uuid::now_v7().to_string();
        let now = now_ms();
        let tx = self.write_tx()?;
        let mut group = undo::Group::new("todo.create");
        group.touch(&tx, "items", &id)?;
        tx.execute(
            "INSERT INTO items (id, kind, title, start_bucket, sort_order, created_at, updated_at)
             VALUES (?1, 'todo', ?2, 'inbox', (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM items), ?3, ?3)",
            (&id, title, now),
        )?;
        index_item(&tx, &id)?;
        group.record(&tx)?;
        let revision = bump_revision(&tx)?;
        tx.commit()?;
        Ok((id, revision))
    }

    /// 整批成功或整批回滚：任一 ID 不存在时返回 NotFound，事务随 `tx` 丢弃而回滚。
    /// 整批是一个撤销组；已关闭的项不改，也不进撤销组。
    pub(crate) fn complete(&self, ids: &[String], today: &str) -> Result<u64, CoreError> {
        let now = now_ms();
        let tx = self.write_tx()?;
        let mut group = undo::Group::new("todo.complete");
        for id in ids {
            let exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1 AND deleted_at IS NULL)",
                [id],
                |r| r.get(0),
            )?;
            if !exists {
                return Err(CoreError::NotFound { id: id.clone() });
            }
            group.touch(&tx, "items", id)?;
            // 入日志模式设置还没有（B2）：先按默认「次日」记录。
            tx.execute(
                "UPDATE items SET status = 'completed', closed_at = ?3, closed_day = ?2,
                   log_mode = 'next_day', version = version + 1, updated_at = ?3
                 WHERE id = ?1 AND status = 'open'",
                (id, today, now),
            )?;
        }
        group.record(&tx)?;
        let revision = bump_revision(&tx)?;
        tx.commit()?;
        Ok(revision)
    }

    /// 撤销或重做一组，同一事务里重算搜索投影并递增 revision；返回 (改动的项, 新 revision)。
    /// 失败（空栈、冲突）时事务回滚，两个栈都不变。
    pub(crate) fn undo_step(
        &self,
        direction: undo::Direction,
    ) -> Result<(Vec<String>, u64), CoreError> {
        let tx = self.write_tx()?;
        let applied = undo::step(&tx, direction, now_ms())?;
        let mut ids = Vec::new();
        for row in applied.iter().filter(|a| a.table == "items") {
            let exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1)",
                [&row.id],
                |r| r.get(0),
            )?;
            if exists {
                index_item(&tx, &row.id)?;
            } else {
                tx.execute("DELETE FROM search_docs WHERE entity_id = ?1", [&row.id])?;
            }
            ids.push(row.id.clone());
        }
        // 通知里的 ID 按命令原来的顺序，不按撤销的倒序。
        if direction == undo::Direction::Undo {
            ids.reverse();
        }
        let revision = bump_revision(&tx)?;
        tx.commit()?;
        Ok((ids, revision))
    }

    pub(crate) fn history(&self) -> Result<undo::History, CoreError> {
        undo::history(&self.conn)
    }

    pub(crate) fn revision(&self) -> Result<u64, CoreError> {
        let revision: i64 = self
            .conn
            .query_row("SELECT revision FROM meta", [], |r| r.get(0))?;
        Ok(revision as u64)
    }

    /// 恢复后：revision 必须高于界面层见过的值，否则「旧快照丢弃」规则会吞掉这次刷新。
    /// 同时从领域表重建搜索投影。
    pub(crate) fn after_restore(&self, seen_revision: u64) -> Result<u64, CoreError> {
        let tx = self.write_tx()?;
        rebuild_search(&tx)?;
        let revision: i64 = tx.query_row(
            "UPDATE meta SET revision = MAX(revision, ?1) + 1 RETURNING revision",
            [seen_revision as i64],
            |r| r.get(0),
        )?;
        tx.commit()?;
        Ok(revision as u64)
    }

    /// 关闭前把 WAL 合并回主库，隔离或改名时只剩一个完整文件。
    pub(crate) fn close(self) -> Result<(), CoreError> {
        self.conn
            .query_row("PRAGMA wal_checkpoint(TRUNCATE)", [], |_| Ok(()))?;
        self.conn.close().map_err(|(_, e)| e)?;
        Ok(())
    }

    /// 一个事务写入整批项目、任务和清单，并维护搜索投影；返回 (新 ID, 新 revision)。
    pub(crate) fn import(&self, batch: &ImportBatch) -> Result<(Vec<String>, u64), CoreError> {
        let now = now_ms();
        let tx = self.write_tx()?;
        let mut ids = Vec::with_capacity(batch.projects.len() + batch.todos.len());
        {
            let mut item = tx.prepare(
                "INSERT INTO items (id, kind, title, notes, project_id, start_bucket,
                                    sort_order, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6,
                         (SELECT COALESCE(MAX(sort_order), 0) + 1 FROM items), ?7, ?7)",
            )?;
            let mut check = tx.prepare(
                "INSERT INTO checklist_items (id, item_id, title, sort_order, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5)",
            )?;
            let mut doc = tx.prepare(
                "INSERT INTO search_docs (entity_id, kind, title, body) VALUES (?1, ?2, ?3, ?4)",
            )?;
            let mut project_ids = Vec::with_capacity(batch.projects.len());
            for p in &batch.projects {
                let id = uuid::Uuid::now_v7().to_string();
                item.execute(params![
                    id,
                    "project",
                    p.title,
                    p.notes,
                    None::<String>,
                    "anytime",
                    now
                ])?;
                doc.execute(params![
                    id,
                    "project",
                    normalize_for_search(&p.title),
                    normalize_for_search(&p.notes)
                ])?;
                project_ids.push(id.clone());
                ids.push(id);
            }
            for t in &batch.todos {
                let id = uuid::Uuid::now_v7().to_string();
                let project = match t.project {
                    Some(n) => Some(project_ids.get(n).ok_or_else(|| CoreError::NotFound {
                        id: format!("project #{n}"),
                    })?),
                    None => None,
                };
                let bucket = if project.is_some() {
                    "anytime"
                } else {
                    "inbox"
                };
                item.execute(params![id, "todo", t.title, t.notes, project, bucket, now])?;
                for (n, line) in t.checklist.iter().enumerate() {
                    check.execute(params![
                        uuid::Uuid::now_v7().to_string(),
                        id,
                        line,
                        n as f64,
                        now
                    ])?;
                }
                doc.execute(params![
                    id,
                    "todo",
                    normalize_for_search(&t.title),
                    normalize_for_search(&body_text(&t.notes, &t.checklist))
                ])?;
                ids.push(id);
            }
        }
        let revision = bump_revision(&tx)?;
        tx.commit()?;
        Ok((ids, revision))
    }

    pub(crate) fn inbox(&self) -> Result<Vec<TodoRow>, CoreError> {
        let mut stmt = self.conn.prepare(
            "SELECT id, title, status, closed_day FROM items
             WHERE start_bucket = 'inbox' AND kind = 'todo'
               AND trashed_at IS NULL AND deleted_at IS NULL
             ORDER BY sort_order, id",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(TodoRow {
                id: r.get(0)?,
                title: r.get(1)?,
                status: status_of(&r.get::<_, String>(2)?),
                closed_day: r.get(3)?,
            })
        })?;
        Ok(rows.collect::<Result<_, _>>()?)
    }

    /// 规范化后 ≥3 个标量走 FTS5 trigram 字面短语，1–2 个走 `instr`；两条路径同一字段范围和排序。
    pub(crate) fn search(
        &self,
        query: &str,
        scope: SearchScope,
    ) -> Result<Vec<SearchHit>, CoreError> {
        let needle = normalize_for_search(query.trim());
        let len = needle.chars().count();
        if len == 0 {
            return Ok(Vec::new());
        }
        let in_body = scope == SearchScope::Full;
        let filter = if len >= 3 {
            let phrase = format!("\"{}\"", needle.replace('"', "\"\""));
            // 列过滤 `title : "…"` 只查标题；短语里的 * : ( ) 等都只是字面字符。
            let expr = if in_body {
                phrase
            } else {
                format!("title : {phrase}")
            };
            (
                "d.doc_id IN (SELECT rowid FROM items_fts WHERE items_fts MATCH ?2)",
                expr,
            )
        } else if in_body {
            (
                "(instr(d.title, ?1) > 0 OR instr(d.body, ?1) > 0)",
                String::new(),
            )
        } else {
            ("instr(d.title, ?1) > 0", String::new())
        };
        let sql = format!(
            "SELECT i.id, i.kind, i.title, i.status, instr(d.title, ?1) > 0 AS in_title
             FROM search_docs d JOIN items i ON i.id = d.entity_id
             WHERE {}
             ORDER BY i.kind = 'project' DESC, in_title DESC, i.status = 'open' DESC, i.id
             LIMIT ?3",
            filter.0
        );
        let mut stmt = self.conn.prepare_cached(&sql)?;
        let rows = stmt.query_map(params![needle, filter.1, SEARCH_LIMIT as i64], |r| {
            Ok(SearchHit {
                id: r.get(0)?,
                kind: r.get(1)?,
                title: r.get(2)?,
                status: status_of(&r.get::<_, String>(3)?),
                in_title: r.get(4)?,
            })
        })?;
        let mut hits: Vec<SearchHit> = rows.collect::<Result<_, _>>()?;
        if !in_body {
            let mut todos = 0;
            hits.retain(|h| {
                if h.kind != "todo" {
                    return true;
                }
                todos += 1;
                todos <= QUICK_FIND_TODOS
            });
        }
        Ok(hits)
    }
}

/// 备注和清单拼成一个 body 字段：继续搜索把它们当同一范围。
fn body_text(notes: &str, checklist: &[String]) -> String {
    let mut body = notes.to_owned();
    for line in checklist {
        body.push('\n');
        body.push_str(line);
    }
    body
}

/// 从领域表重算一个实体的投影；UPDATE 触发器会先从 FTS 移除旧词。
fn index_item(conn: &Connection, id: &str) -> Result<(), CoreError> {
    let (kind, title, notes): (String, String, String) = conn.query_row(
        "SELECT kind, title, notes FROM items WHERE id = ?1",
        [id],
        |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
    )?;
    let mut stmt = conn.prepare_cached(
        "SELECT title FROM checklist_items WHERE item_id = ?1 ORDER BY sort_order",
    )?;
    let checklist: Vec<String> = stmt
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    conn.execute(
        "INSERT INTO search_docs (entity_id, kind, title, body) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(kind, entity_id) DO UPDATE SET title = excluded.title, body = excluded.body",
        params![
            id,
            kind,
            normalize_for_search(&title),
            normalize_for_search(&body_text(&notes, &checklist))
        ],
    )?;
    Ok(())
}

/// 规范化版本变化或索引不一致时：丢弃 FTS 与投影，从领域表重建投影，再让 FTS 整体 `rebuild`。
/// 先删 FTS 和触发器：不一致的索引不能再用旧词做 'delete'。
fn rebuild_search(conn: &Connection) -> Result<(), CoreError> {
    conn.execute_batch(
        "DROP TRIGGER search_docs_ai;
         DROP TRIGGER search_docs_ad;
         DROP TRIGGER search_docs_au;
         DROP TABLE items_fts;
         DELETE FROM search_docs;",
    )?;
    let ids: Vec<String> = conn
        .prepare("SELECT id FROM items ORDER BY rowid")?
        .query_map([], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    for id in ids {
        index_item(conn, &id)?;
    }
    conn.execute_batch(migrations::FTS_SCHEMA)?;
    conn.execute("INSERT INTO items_fts(items_fts) VALUES ('rebuild')", [])?;
    Ok(())
}

fn status_of(s: &str) -> Status {
    if s == "open" {
        Status::Open
    } else {
        Status::Completed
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

/// 当前 UTC 毫秒：写入 `created_at`、`updated_at`、`closed_at` 和快照元数据。
pub(crate) fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}
