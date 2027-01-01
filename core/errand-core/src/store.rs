use std::path::{Path, PathBuf};
use std::time::Duration;

use rusqlite::types::Value;
use rusqlite::{params, Connection, OptionalExtension};

use crate::backup;
use crate::date::Day;
use crate::migrations;
use crate::ops;
use crate::search::{
    highlight_ranges, normalize_for_search, SearchHit, SearchHitKind, SearchScope, Snippet,
    NORMALIZATION_VERSION,
};
use crate::undo;
use crate::views;
use crate::{CoreError, ImportBatch, ListKey, LogMode, Status};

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
    /// 这次打开时因结构不兼容被移到旁边的旧库（主库文件的新路径）。
    set_aside: Option<PathBuf>,
}

impl Store {
    pub(crate) fn open_in_memory() -> Result<Self, CoreError> {
        Self::init(Connection::open_in_memory()?, None)
    }

    /// 打开或新建磁盘库：WAL 让读快照不阻塞写，写者遇锁等待 `BUSY_TIMEOUT`。
    /// 先收尾被打断的恢复；库的结构和代码对不上（正式版之前的旧库）时把它移到旁边、另建新库；
    /// 再按 `schema_migrations` 补跑迁移（有数据时先做迁移前快照）。
    pub(crate) fn open(path: &Path) -> Result<Self, CoreError> {
        backup::recover_interrupted_restore(path)?;
        let set_aside = set_aside_if_incompatible(path)?;
        let mut store = Self::open_file(path, Some(path))?;
        store.set_aside = set_aside;
        Ok(store)
    }

    /// 只读打开一个已经存在的库（N42：桌面小组件的扩展进程读应用放进共享容器的副本）。
    /// 不新建、不迁移、不收尾恢复、不做快照，也不把结构对不上的库移开：任何写都会失败。
    /// 结构必须是这个版本正好认得的（`pending` 为 0），否则报错，让调用方去要一份新的副本。
    pub(crate) fn open_read_only(path: &Path) -> Result<Self, CoreError> {
        let conn = Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        conn.busy_timeout(BUSY_TIMEOUT)?;
        match migrations::check(&conn)? {
            migrations::Compat::Current { pending: 0 } => {}
            migrations::Compat::TooNew { found } => {
                return Err(CoreError::SchemaTooNew {
                    found,
                    supported: migrations::SCHEMA_VERSION,
                })
            }
            migrations::Compat::Current { pending } => {
                return Err(CoreError::SnapshotInvalid {
                    reason: format!("the library still needs {pending} migrations"),
                })
            }
            migrations::Compat::Empty => {
                return Err(CoreError::SnapshotInvalid {
                    reason: "the library has no tables".into(),
                })
            }
            migrations::Compat::Incompatible { reason } => {
                return Err(CoreError::SnapshotInvalid { reason })
            }
        }
        conn.execute_batch("PRAGMA foreign_keys = ON; PRAGMA cache_size = -8000;")?;
        // 撤销栈是这个连接的 TEMP 表，不写主库；只读连接照样建得了。
        conn.execute_batch(undo::UNDO_SCHEMA)?;
        Ok(Self {
            conn,
            path: None,
            set_aside: None,
        })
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
        // 页缓存 8 MB：默认的 2 MB 装不下 1 万条的 items 表（3.5 MB），每次读随时都要重新从文件读（N32）。
        conn.execute_batch("PRAGMA foreign_keys = ON; PRAGMA cache_size = -8000;")?;
        migrations::migrate(&conn, path.as_deref())?;
        // IMMEDIATE：两个连接同时打开时，搜索投影只重建一次。
        let tx =
            rusqlite::Transaction::new_unchecked(&conn, rusqlite::TransactionBehavior::Immediate)?;
        let version: i64 =
            tx.query_row("SELECT search_norm_version FROM meta", [], |r| r.get(0))?;
        if version != NORMALIZATION_VERSION {
            rebuild_search(&tx)?;
            tx.execute(
                "UPDATE meta SET search_norm_version = ?1",
                [NORMALIZATION_VERSION],
            )?;
        }
        tx.commit()?;
        // 撤销栈是这个连接的 TEMP 表：每次打开都是空的。
        conn.execute_batch(undo::UNDO_SCHEMA)?;
        Ok(Self {
            conn,
            path,
            set_aside: None,
        })
    }

    /// 写事务一开始就拿写锁（IMMEDIATE）：撤销组要先读前镜像再写，
    /// 从读锁升级到写锁在 WAL 下遇到并发写者会直接返回 BUSY，不走 busy_timeout 等待。
    pub(crate) fn write_tx(&self) -> Result<rusqlite::Transaction<'_>, CoreError> {
        Ok(rusqlite::Transaction::new_unchecked(
            &self.conn,
            rusqlite::TransactionBehavior::Immediate,
        )?)
    }

    pub(crate) fn path(&self) -> Option<&Path> {
        self.path.as_deref()
    }

    pub(crate) fn set_aside(&self) -> Option<&Path> {
        self.set_aside.as_deref()
    }

    pub(crate) fn conn(&self) -> &Connection {
        &self.conn
    }

    /// 在调用方的写事务里撤销或重做一组，重算搜索投影并递增 revision。
    /// 受影响的视图取还原前后两次成员的并集。失败（空栈、冲突）时调用方回滚，两个栈都不变。
    pub(crate) fn undo_step(
        &self,
        tx: &Connection,
        direction: undo::Direction,
        today: Day,
    ) -> Result<ops::Applied, CoreError> {
        let peek = undo::peek(tx, direction)?;
        let item_ids: Vec<String> = peek
            .iter()
            .filter(|(t, _)| t == "items")
            .map(|(_, id)| id.clone())
            .collect();
        // 分组标题本身也是列表。
        let mut lists: Vec<ListKey> = peek
            .iter()
            .filter(|(t, _)| t == "headings")
            .map(|(_, id)| ListKey::Heading(id.clone()))
            .collect();
        // 分组标题所在的项目、改动的领域、领域标签所属的领域：新建的行撤销后没了、重做前还没有，
        // 所以还原前后各取一次，取并集（N76）。
        let mut owners = owners_of(tx, &peek)?;
        let before = views::membership_map(tx, &item_ids, today)?;
        // 撤销落实会删掉副本那一行：还原前后都看。
        let has_copies = copies_among(tx, &item_ids)?;
        let applied = undo::step(tx, direction, now_ms())?;
        let mut ids = Vec::new();
        for row in applied.iter().filter(|a| a.table == "items") {
            let exists: bool = tx.query_row(
                "SELECT EXISTS(SELECT 1 FROM items WHERE id = ?1)",
                [&row.id],
                |r| r.get(0),
            )?;
            if exists {
                index_item(tx, &row.id)?;
            } else {
                tx.execute("DELETE FROM search_docs WHERE entity_id = ?1", [&row.id])?;
            }
            ids.push(row.id.clone());
        }
        for row in &applied {
            match row.table.as_str() {
                "areas" => index_named(tx, "areas", "area", &row.id)?,
                "headings" => index_named(tx, "headings", "heading", &row.id)?,
                "tags" => index_tag(tx, &row.id)?,
                _ => {}
            }
        }
        // 通知里的 ID 按命令原来的顺序，不按撤销的倒序。
        if direction == undo::Direction::Undo {
            ids.reverse();
        }
        let after = views::membership_map(tx, &item_ids, today)?;
        owners.extend(owners_of(tx, &peek)?);
        // 领域的名字、顺序、标签（K4）变了：里面的项所在的视图都要重查，和正向命令的
        // `Ctx::tagged_areas` 一样。
        let mut reached: Vec<String> = Vec::new();
        for owner in owners {
            match owner {
                ListKey::Area(a) => reached.push(a),
                project => lists.push(project),
            }
        }
        let (mut views, mut lists) = views::affected([&before, &after], &lists);
        if !reached.is_empty() {
            let (v, l) = views::area_reach(tx, &reached, today)?;
            for v in v {
                if !views.contains(&v) {
                    views.push(v);
                }
            }
            for l in l {
                if !lists.contains(&l) {
                    lists.push(l);
                }
            }
            views.sort_by_key(|v| views::view_rank(*v));
            lists.sort();
        }
        // 重复规则、跳过的期次和副本决定计划视图的预测行，成员推导看不出来（副本可能在今天、某天）。
        let forecasts = peek
            .iter()
            .any(|(t, _)| t == "repeat_rules" || t == "skipped_occurrences")
            || has_copies
            || copies_among(tx, &item_ids)?;
        if forecasts && !views.contains(&crate::View::Upcoming) {
            views.push(crate::View::Upcoming);
            views.sort_by_key(|v| views::view_rank(*v));
        }
        Ok(ops::Applied {
            created: None,
            ids,
            views,
            lists,
            revision: Some(bump_revision(tx)?),
        })
    }

    pub(crate) fn set_setting(&self, key: &str, value: &str) -> Result<(), CoreError> {
        set_setting(&self.conn, key, value)
    }

    /// 新库的默认标签（G2，Things 的 Home、Office、Errand、Important、Pending）：每个库只做一次，
    /// 用 `default_tags_seeded` 设置记住。库里已经有标签（含已删除的）时只记下、不建。
    /// 名字由平台层按界面语言给出。不进撤销栈。返回新建的标签 ID。
    pub(crate) fn seed_default_tags(&self, titles: &[String]) -> Result<Vec<String>, CoreError> {
        let tx = self.write_tx()?;
        if setting(&tx, "default_tags_seeded")?.is_some() {
            return Ok(Vec::new());
        }
        let any: bool = tx.query_row("SELECT EXISTS(SELECT 1 FROM tags)", [], |r| r.get(0))?;
        let mut ids = Vec::new();
        if !any {
            let now = now_ms();
            for (n, title) in titles.iter().map(|t| t.trim()).enumerate() {
                if title.is_empty() {
                    continue;
                }
                let taken: bool = tx.query_row(
                    "SELECT EXISTS(SELECT 1 FROM tags WHERE title = ?1 AND deleted_at IS NULL)",
                    [title],
                    |r| r.get(0),
                )?;
                if taken {
                    continue;
                }
                let id = uuid::Uuid::now_v7().to_string();
                tx.execute(
                    "INSERT INTO tags (id, title, sort_order, created_at, updated_at)
                     VALUES (?1, ?2, ?3, ?4, ?4)",
                    params![id, title, (n + 1) as f64, now],
                )?;
                index_tag(&tx, &id)?;
                ids.push(id);
            }
            if !ids.is_empty() {
                bump_revision(&tx)?;
            }
        }
        set_setting(&tx, "default_tags_seeded", "1")?;
        tx.commit()?;
        Ok(ids)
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
                "INSERT INTO checklist_items (id, item_id, title, sort_order, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?5)",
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

    /// 规范化后 ≥3 个标量走 FTS5 trigram 字面短语，1–2 个走 `instr`；两条路径同一字段范围和排序。
    /// 结果按列表（领域、项目）→ 分组标题 → 标签 → 任务排，组内标题命中优先、开放优先、稳定 ID。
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
        const LOGGED: &str = "(i.logged_at IS NOT NULL OR (d.kind = 'note'
                    AND (p.logged_at IS NOT NULL OR nh.archived_at IS NOT NULL)))";
        // Quick Find 只查活动标题；继续搜索扩大到日志（§4.7）。
        let logged = if in_body {
            String::new()
        } else {
            format!("AND NOT COALESCE({LOGGED}, 0)")
        };
        let sql = format!(
            "SELECT d.entity_id, d.kind, COALESCE(i.title, a.title, h.title, t.title),
                    COALESCE(i.status, 'open'), instr(d.title, ?1) > 0 AS in_title,
                    COALESCE(h.project_id, i.project_id), COALESCE({LOGGED}, 0),
                    CASE d.kind WHEN 'area' THEN 0 WHEN 'project' THEN 1 WHEN 'heading' THEN 2
                                WHEN 'tag' THEN 3 ELSE 4 END AS rank
             FROM search_docs d
             LEFT JOIN items i ON d.kind IN ('todo', 'project', 'note') AND i.id = d.entity_id
             LEFT JOIN items p ON p.id = i.project_id
             -- 注没有自己的入日志时刻（N31）：随项目入日志、随分组归档。
             LEFT JOIN headings nh ON d.kind = 'note' AND nh.id = i.heading_id
             LEFT JOIN areas a ON d.kind = 'area' AND a.id = d.entity_id
             LEFT JOIN headings h ON d.kind = 'heading' AND h.id = d.entity_id
             LEFT JOIN items hp ON hp.id = h.project_id
             LEFT JOIN tags t ON d.kind = 'tag' AND t.id = d.entity_id
             WHERE {}
               -- 垃圾箱和墓碑不进结果（§4.7）；回收项目里的任务和分组标题随项目不可见。
               AND CASE d.kind
                 WHEN 'area' THEN a.id IS NOT NULL AND a.deleted_at IS NULL
                 WHEN 'tag' THEN t.id IS NOT NULL AND t.deleted_at IS NULL
                 WHEN 'heading' THEN h.id IS NOT NULL AND h.deleted_at IS NULL
                   AND h.archived_at IS NULL AND hp.trashed_at IS NULL AND hp.deleted_at IS NULL
                 ELSE i.id IS NOT NULL AND i.trashed_at IS NULL AND i.deleted_at IS NULL
                   AND p.trashed_at IS NULL AND p.deleted_at IS NULL {logged}
               END
             ORDER BY rank, in_title DESC, COALESCE(i.status, 'open') = 'open' DESC, d.entity_id
             LIMIT ?3",
            filter.0
        );
        let mut stmt = self.conn.prepare_cached(&sql)?;
        let rows = stmt.query_map(params![needle, filter.1, SEARCH_LIMIT as i64], |r| {
            Ok(SearchHit {
                id: r.get(0)?,
                kind: SearchHitKind::parse(&r.get::<_, String>(1)?),
                title: r.get(2)?,
                status: status_of(&r.get::<_, String>(3)?),
                in_title: r.get(4)?,
                project_id: r.get(5)?,
                logged: r.get(6)?,
                title_ranges: Vec::new(),
                snippet: None,
            })
        })?;
        let mut hits: Vec<SearchHit> = rows.collect::<Result<_, _>>()?;
        if !in_body {
            let mut todos = 0;
            hits.retain(|h| {
                if !matches!(h.kind, SearchHitKind::Todo | SearchHitKind::Note) {
                    return true;
                }
                todos += 1;
                todos <= QUICK_FIND_TODOS
            });
        }
        for hit in &mut hits {
            hit.title_ranges = highlight_ranges(&hit.title, query);
            if in_body && !hit.in_title && hit.kind.is_item() {
                hit.snippet = snippet(&self.conn, &hit.id, query)?;
            }
        }
        Ok(hits)
    }
}

/// 正文命中的那一行（备注的一行、一个清单项或标签名），原文加高亮。
fn snippet(conn: &Connection, id: &str, query: &str) -> Result<Option<Snippet>, CoreError> {
    let (notes, checklist, tags) = body_parts(conn, id)?;
    let lines = notes
        .lines()
        .map(str::to_owned)
        .chain(checklist)
        .chain(tags);
    for line in lines {
        let ranges = highlight_ranges(&line, query);
        if !ranges.is_empty() {
            return Ok(Some(Snippet {
                text: line.trim().to_owned(),
                ranges: highlight_ranges(line.trim(), query),
            }));
        }
    }
    Ok(None)
}

/// 一个任务或项目的正文来源：备注、未删除的清单项、未删除的标签名。
fn body_parts(
    conn: &Connection,
    id: &str,
) -> Result<(String, Vec<String>, Vec<String>), CoreError> {
    let notes: String =
        conn.query_row("SELECT notes FROM items WHERE id = ?1", [id], |r| r.get(0))?;
    let checklist: Vec<String> = conn
        .prepare_cached(
            "SELECT title FROM checklist_items WHERE item_id = ?1 AND deleted_at IS NULL
             ORDER BY sort_order, id",
        )?
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    let tags: Vec<String> = conn
        .prepare_cached(
            "SELECT t.title FROM item_tags it JOIN tags t ON t.id = it.tag_id
             WHERE it.item_id = ?1 AND it.deleted_at IS NULL AND t.deleted_at IS NULL
             ORDER BY t.sort_order, t.id",
        )?
        .query_map([id], |r| r.get(0))?
        .collect::<Result<_, _>>()?;
    Ok((notes, checklist, tags))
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
/// 继续搜索的 body = 备注 + 清单 + 标签名（T20）。
pub(crate) fn index_item(conn: &Connection, id: &str) -> Result<(), CoreError> {
    let (kind, title): (String, String) =
        conn.query_row("SELECT kind, title FROM items WHERE id = ?1", [id], |r| {
            Ok((r.get(0)?, r.get(1)?))
        })?;
    let (notes, mut lines, tags) = body_parts(conn, id)?;
    lines.extend(tags);
    // 任务转成项目（N12）、注（N31）或撤销回来：投影按 (kind, entity_id) 唯一，旧种类的那一行要先移走。
    conn.execute(
        "DELETE FROM search_docs WHERE entity_id = ?1 AND kind IN ('todo', 'project', 'note') AND kind != ?2",
        [id, &kind],
    )?;
    upsert_doc(conn, id, &kind, &title, &body_text(&notes, &lines))
}

fn upsert_doc(
    conn: &Connection,
    id: &str,
    kind: &str,
    title: &str,
    body: &str,
) -> Result<(), CoreError> {
    conn.execute(
        "INSERT INTO search_docs (entity_id, kind, title, body) VALUES (?1, ?2, ?3, ?4)
         ON CONFLICT(kind, entity_id) DO UPDATE SET title = excluded.title, body = excluded.body",
        params![
            id,
            kind,
            normalize_for_search(title),
            normalize_for_search(body)
        ],
    )?;
    Ok(())
}

/// 领域、分组标题、标签的投影（Quick Find 的列表、分组标题、标签结果）。
/// 行已删除时移出投影；归档、回收项目这类可见性在查询时判断。
fn index_named(conn: &Connection, table: &str, kind: &str, id: &str) -> Result<(), CoreError> {
    let title: Option<String> = conn
        .query_row(
            &format!("SELECT title FROM {table} WHERE id = ?1 AND deleted_at IS NULL"),
            [id],
            |r| r.get(0),
        )
        .optional()?;
    match title {
        Some(title) => upsert_doc(conn, id, kind, &title, ""),
        None => {
            conn.execute(
                "DELETE FROM search_docs WHERE kind = ?1 AND entity_id = ?2",
                [kind, id],
            )?;
            Ok(())
        }
    }
}

pub(crate) fn index_tag(conn: &Connection, id: &str) -> Result<(), CoreError> {
    index_named(conn, "tags", "tag", id)
}

/// 命令直接改动的列表：领域、分组标题有自己的投影；项目是 items 的一行，随改动的项重算。
pub(crate) fn index_list(conn: &Connection, list: &ListKey) -> Result<(), CoreError> {
    match list {
        ListKey::Area(id) => index_named(conn, "areas", "area", id),
        ListKey::Heading(id) => index_named(conn, "headings", "heading", id),
        ListKey::Project(_) => Ok(()),
    }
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
    for (table, kind) in [("areas", "area"), ("headings", "heading"), ("tags", "tag")] {
        let ids: Vec<String> = conn
            .prepare(&format!("SELECT id FROM {table} ORDER BY rowid"))?
            .query_map([], |r| r.get(0))?
            .collect::<Result<_, _>>()?;
        for id in ids {
            index_named(conn, table, kind, &id)?;
        }
    }
    conn.execute_batch(migrations::FTS_SCHEMA)?;
    conn.execute("INSERT INTO items_fts(items_fts) VALUES ('rebuild')", [])?;
    Ok(())
}

/// 库文件的结构和代码的迁移列表对不上（正式版之前的旧库、别的程序写的库）：连同 -wal、-shm
/// 改名成旁边的 `<名字>.incompatible-<UTC yyyyMMdd-HHmmss>.sqlite`，让 `open` 另建一个新库。
/// 用户的规则（N10）：正式版之前不为旧数据妥协，打不开就清空；旧文件留着，不删。
/// 只读检查，不碰原库：更新版本写的库照旧返回 `SchemaTooNew`，什么都不移。
fn set_aside_if_incompatible(path: &Path) -> Result<Option<PathBuf>, CoreError> {
    if !path.exists() {
        return Ok(None);
    }
    let reason = {
        let conn = Connection::open_with_flags(path, rusqlite::OpenFlags::SQLITE_OPEN_READ_ONLY)?;
        conn.busy_timeout(BUSY_TIMEOUT)?;
        match migrations::check(&conn)? {
            migrations::Compat::Incompatible { reason } => reason,
            _ => return Ok(None),
        }
    };
    let aside = backup::incompatible_path(path, now_ms());
    backup::move_db_files(path, &aside)?;
    eprintln!(
        "errand-core: {} is not compatible with this build ({reason}); moved it to {} and created a new library",
        path.display(),
        aside.display()
    );
    Ok(Some(aside))
}

pub(crate) fn setting(conn: &Connection, key: &str) -> Result<Option<String>, CoreError> {
    Ok(conn
        .query_row("SELECT value FROM settings WHERE key = ?1", [key], |r| {
            r.get(0)
        })
        .optional()?)
}

/// 撤销组里的行此刻牵连到的上层列表：分组标题 → 所在的项目；领域、领域的标签 → 那个领域。
/// 行不存在时没有。
fn owners_of(conn: &Connection, rows: &[(String, String)]) -> Result<Vec<ListKey>, CoreError> {
    let mut owners = Vec::new();
    for (table, id) in rows {
        let (sql, key): (&str, fn(String) -> ListKey) = match table.as_str() {
            "headings" => (
                "SELECT project_id FROM headings WHERE id = ?1",
                ListKey::Project,
            ),
            "areas" => ("SELECT id FROM areas WHERE id = ?1", ListKey::Area),
            "area_tags" => ("SELECT area_id FROM area_tags WHERE id = ?1", ListKey::Area),
            _ => continue,
        };
        if let Some(owner) = conn
            .prepare_cached(sql)?
            .query_row([id], |r| r.get(0))
            .optional()?
        {
            owners.push(key(owner));
        }
    }
    Ok(owners)
}

fn copies_among(conn: &Connection, ids: &[String]) -> Result<bool, CoreError> {
    Ok(conn.query_row(
        "SELECT EXISTS(SELECT 1 FROM items WHERE repeat_rule_id IS NOT NULL
           AND id IN (SELECT value FROM json_each(?1)))",
        [views::serde_json_array(ids)],
        |r| r.get(0),
    )?)
}

pub(crate) fn set_setting(conn: &Connection, key: &str, value: &str) -> Result<(), CoreError> {
    conn.execute(
        "INSERT INTO settings (key, value, updated_at) VALUES (?1, ?2, ?3)
         ON CONFLICT(key) DO UPDATE SET value = excluded.value, updated_at = excluded.updated_at",
        params![key, value, now_ms()],
    )?;
    Ok(())
}

/// 当前的入日志模式，未设置时为默认「次日」。
pub(crate) fn log_mode(conn: &Connection) -> Result<LogMode, CoreError> {
    Ok(setting(conn, "log_mode")?
        .as_deref()
        .and_then(LogMode::parse)
        .unwrap_or_default())
}

/// 「在今天列表中分组」（K4），默认关。
pub(crate) fn group_today(conn: &Connection) -> Result<bool, CoreError> {
    Ok(setting(conn, "group_today")?.as_deref() == Some("1"))
}

fn status_of(s: &str) -> Status {
    if s == "open" {
        Status::Open
    } else {
        Status::Completed
    }
}

pub(crate) fn bump_revision(conn: &Connection) -> Result<u64, CoreError> {
    let revision: i64 = conn.query_row(
        "UPDATE meta SET revision = revision + 1 RETURNING revision",
        [],
        |r| r.get(0),
    )?;
    Ok(revision as u64)
}

/// 改同步表（`migrations::SYNCED_TABLES`）的一行：所有表同一规则（N10）。值都没变时不写，
/// 版本号也不动，返回 false；否则 `version + 1`、`updated_at = now`，返回 true。
/// 表名和列名来自代码，不来自用户输入。
pub(crate) fn update_row(
    conn: &Connection,
    table: &str,
    id: &str,
    cols: &[(&str, Value)],
    now: i64,
) -> Result<bool, CoreError> {
    debug_assert!(migrations::SYNCED_TABLES.contains(&table), "{table}");
    let sets: Vec<String> = cols
        .iter()
        .enumerate()
        .map(|(n, (c, _))| format!("{c} = ?{}", n + 3))
        .collect();
    let differs: Vec<String> = cols
        .iter()
        .enumerate()
        .map(|(n, (c, _))| format!("{c} IS NOT ?{}", n + 3))
        .collect();
    let sql = format!(
        "UPDATE {table} SET {}, version = version + 1, updated_at = ?2
         WHERE id = ?1 AND ({})",
        sets.join(", "),
        differs.join(" OR ")
    );
    let mut values = vec![Value::Text(id.to_owned()), Value::Integer(now)];
    values.extend(cols.iter().map(|(_, v)| v.clone()));
    Ok(conn.execute(&sql, rusqlite::params_from_iter(values))? > 0)
}

/// 行自己的列没变、显示的内容变了（任务的清单项、标签）：只递增版本号和 `updated_at`，
/// 界面按版本号刷新这一行。
pub(crate) fn bump_row(
    conn: &Connection,
    table: &str,
    id: &str,
    now: i64,
) -> Result<(), CoreError> {
    debug_assert!(migrations::SYNCED_TABLES.contains(&table), "{table}");
    conn.execute(
        &format!("UPDATE {table} SET version = version + 1, updated_at = ?2 WHERE id = ?1"),
        params![id, now],
    )?;
    Ok(())
}

/// 当前 UTC 毫秒：写入 `created_at`、`updated_at`、`closed_at` 和快照元数据。
pub(crate) fn now_ms() -> i64 {
    std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|d| d.as_millis() as i64)
        .unwrap_or(0)
}
