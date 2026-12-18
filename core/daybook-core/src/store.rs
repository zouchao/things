use std::path::Path;
use std::time::Duration;

use rusqlite::{params, Connection, OptionalExtension};

use crate::search::{normalize_for_search, SearchHit, SearchScope, NORMALIZATION_VERSION};
use crate::{CoreError, ImportBatch, Status, TodoRow};

/// 别的连接持有写锁时最多等这么久，超时返回可重试的存储错误。
const BUSY_TIMEOUT: Duration = Duration::from_secs(5);

/// Quick Find 最多返回的任务数（design.md §4.7）；项目不计入。
const QUICK_FIND_TODOS: usize = 8;
/// 单次搜索的行数上限：界面按需分页，核心不把上万行一次搬过 FFI。
/// Quick Find 也先取这么多，再截断任务数，项目不占任务名额。
const SEARCH_LIMIT: usize = 200;

const SCHEMA: &str = "
CREATE TABLE IF NOT EXISTS meta (
  revision INTEGER NOT NULL,
  search_norm_version INTEGER NOT NULL
);
CREATE TABLE IF NOT EXISTS items (
  id TEXT PRIMARY KEY,
  kind TEXT NOT NULL DEFAULT 'todo' CHECK (kind IN ('todo','project')),
  title TEXT NOT NULL,
  notes TEXT NOT NULL DEFAULT '',
  project_id TEXT REFERENCES items(id),
  start_bucket TEXT NOT NULL DEFAULT 'inbox' CHECK (start_bucket IN ('inbox','anytime')),
  status TEXT NOT NULL DEFAULT 'open' CHECK (status IN ('open','completed')),
  closed_day TEXT,
  CHECK ((status = 'open') = (closed_day IS NULL)),
  CHECK (kind = 'todo' OR project_id IS NULL),
  CHECK (start_bucket != 'inbox' OR (project_id IS NULL AND kind = 'todo'))
);
CREATE TABLE IF NOT EXISTS checklist_items (
  id TEXT PRIMARY KEY,
  item_id TEXT NOT NULL REFERENCES items(id),
  title TEXT NOT NULL,
  sort_order REAL NOT NULL
);
CREATE INDEX IF NOT EXISTS checklist_by_item ON checklist_items(item_id, sort_order);

-- 搜索投影：每个实体一行，title/body 存规范化文本；原文留在领域表。
CREATE TABLE IF NOT EXISTS search_docs (
  doc_id INTEGER PRIMARY KEY, entity_id TEXT NOT NULL, kind TEXT NOT NULL,
  title TEXT NOT NULL, body TEXT NOT NULL, UNIQUE(kind, entity_id)
);
-- 输入已规范化，trigram 不再做自己的大小写折叠，避免和 Rust 端规则不一致。
CREATE VIRTUAL TABLE IF NOT EXISTS items_fts USING fts5(
  title, body, content='search_docs', content_rowid='doc_id',
  tokenize='trigram case_sensitive 1'
);
CREATE TRIGGER IF NOT EXISTS search_docs_ai AFTER INSERT ON search_docs BEGIN
  INSERT INTO items_fts(rowid, title, body) VALUES (new.doc_id, new.title, new.body);
END;
CREATE TRIGGER IF NOT EXISTS search_docs_ad AFTER DELETE ON search_docs BEGIN
  INSERT INTO items_fts(items_fts, rowid, title, body) VALUES ('delete', old.doc_id, old.title, old.body);
END;
CREATE TRIGGER IF NOT EXISTS search_docs_au AFTER UPDATE ON search_docs BEGIN
  INSERT INTO items_fts(items_fts, rowid, title, body) VALUES ('delete', old.doc_id, old.title, old.body);
  INSERT INTO items_fts(rowid, title, body) VALUES (new.doc_id, new.title, new.body);
END;
";

pub(crate) struct Store {
    conn: Connection,
}

impl Store {
    pub(crate) fn open_in_memory() -> Result<Self, CoreError> {
        Self::init(Connection::open_in_memory()?)
    }

    /// 打开或新建磁盘库：WAL 让读快照不阻塞写，写者遇锁等待 `BUSY_TIMEOUT`。
    pub(crate) fn open(path: &Path) -> Result<Self, CoreError> {
        let conn = Connection::open(path)?;
        conn.busy_timeout(BUSY_TIMEOUT)?;
        let mode: String = conn.query_row("PRAGMA journal_mode = WAL", [], |r| r.get(0))?;
        if !mode.eq_ignore_ascii_case("wal") {
            return Err(CoreError::Storage(rusqlite::Error::InvalidParameterName(
                format!("journal_mode stayed {mode}"),
            )));
        }
        Self::init(conn)
    }

    fn init(conn: Connection) -> Result<Self, CoreError> {
        conn.execute_batch("PRAGMA foreign_keys = ON;")?;
        // IMMEDIATE：两个连接同时首次打开时，建表和初始行只做一次。
        let tx =
            rusqlite::Transaction::new_unchecked(&conn, rusqlite::TransactionBehavior::Immediate)?;
        tx.execute_batch(SCHEMA)?;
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
        index_item(&tx, &id)?;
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

    /// 一个事务写入整批项目、任务和清单，并维护搜索投影；返回 (新 ID, 新 revision)。
    pub(crate) fn import(&self, batch: &ImportBatch) -> Result<(Vec<String>, u64), CoreError> {
        let tx = self.conn.unchecked_transaction()?;
        let mut ids = Vec::with_capacity(batch.projects.len() + batch.todos.len());
        {
            let mut item = tx.prepare(
                "INSERT INTO items (id, kind, title, notes, project_id, start_bucket)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6)",
            )?;
            let mut check = tx.prepare(
                "INSERT INTO checklist_items (id, item_id, title, sort_order) VALUES (?1, ?2, ?3, ?4)",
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
                    "anytime"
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
                item.execute(params![id, "todo", t.title, t.notes, project, bucket])?;
                for (n, line) in t.checklist.iter().enumerate() {
                    check.execute(params![
                        uuid::Uuid::now_v7().to_string(),
                        id,
                        line,
                        n as f64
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
             WHERE start_bucket = 'inbox' AND kind = 'todo' ORDER BY rowid",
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
    conn.execute_batch(SCHEMA)?;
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
