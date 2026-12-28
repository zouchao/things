//! 一致性快照与恢复（design.md §6.1）。
//!
//! 快照目录是库文件旁的 `<库文件名>.backups/`。每份快照是一个自包含的 SQLite 文件
//! （journal_mode=DELETE，不带 -wal），旁边一个同名 `.meta` 文本记录应用版本、schema 版本、
//! 时间和本地日期。先写临时文件，通过 `integrity_check` 与 `foreign_key_check` 后
//! 先发布 `.meta` 再改名发布 `.sqlite`；只有带 `.meta` 的 `.sqlite` 才算一份快照。

use std::cell::Cell;
use std::fs;
use std::path::{Path, PathBuf};

use rusqlite::{Connection, OpenFlags, MAIN_DB};

use crate::migrations;
use crate::CoreError;

/// 每种快照保留的份数；只在新快照发布成功后才删除更旧的。
pub const SNAPSHOT_KEEP: usize = 7;

/// 写进快照元数据的应用版本。
pub const APP_VERSION: &str = env!("CARGO_PKG_VERSION");

/// 快照的来由。三种各自轮换，迁移前和恢复前的快照不会挤掉每日快照。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum SnapshotKind {
    /// 每日首次运行或跨日。
    Daily,
    /// 迁移 schema 之前。
    PreMigration,
    /// 用快照替换当前库之前。
    PreRestore,
}

impl SnapshotKind {
    pub fn as_str(&self) -> &'static str {
        match self {
            SnapshotKind::Daily => "daily",
            SnapshotKind::PreMigration => "pre_migration",
            SnapshotKind::PreRestore => "pre_restore",
        }
    }

    fn parse(s: &str) -> Option<Self> {
        match s {
            "daily" => Some(SnapshotKind::Daily),
            "pre_migration" => Some(SnapshotKind::PreMigration),
            "pre_restore" => Some(SnapshotKind::PreRestore),
            _ => None,
        }
    }
}

/// 一份已发布的快照。
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct SnapshotInfo {
    pub path: PathBuf,
    pub kind: SnapshotKind,
    pub app_version: String,
    pub schema_version: i64,
    /// UTC 毫秒。
    pub created_at: i64,
    /// 创建时的本地日期 `YYYY-MM-DD`；迁移前快照在打开库时创建，没有时钟，为空。
    pub local_day: Option<String>,
}

/// 库文件对应的快照目录：`/x/errand.sqlite` → `/x/errand.sqlite.backups`。
pub fn backup_dir_for(db: &Path) -> PathBuf {
    sibling(db, ".backups")
}

fn sibling(db: &Path, suffix: &str) -> PathBuf {
    let mut name = db.file_name().unwrap_or_default().to_os_string();
    name.push(suffix);
    db.with_file_name(name)
}

/// 用 Online Backup API 从打开的连接做一份快照，校验后发布并轮换同类快照。
pub(crate) fn write_snapshot(
    conn: &Connection,
    db: &Path,
    kind: SnapshotKind,
    schema_version: i64,
) -> Result<SnapshotInfo, CoreError> {
    write_snapshot_on(conn, db, kind, schema_version, None)
}

pub(crate) fn write_snapshot_on(
    conn: &Connection,
    db: &Path,
    kind: SnapshotKind,
    schema_version: i64,
    local_day: Option<&str>,
) -> Result<SnapshotInfo, CoreError> {
    let dir = backup_dir_for(db);
    fs::create_dir_all(&dir)?;
    let created_at = crate::store::now_ms();
    // 同一毫秒的两份快照靠 UUIDv7 区分，文件名仍按时间排序。
    let stem = format!(
        "{}-{created_at:013}-{}",
        kind.as_str(),
        uuid::Uuid::now_v7().simple()
    );
    let tmp = dir.join(format!("{stem}.sqlite.tmp"));
    let path = dir.join(format!("{stem}.sqlite"));
    let meta = dir.join(format!("{stem}.meta"));
    let result = (|| {
        copy_database(conn, &tmp)?;
        verify(&tmp)?;
        let text = format!(
            "kind={}\napp_version={APP_VERSION}\nschema_version={schema_version}\ncreated_at={created_at}\nlocal_day={}\n",
            kind.as_str(),
            local_day.unwrap_or("")
        );
        write_synced(&dir.join(format!("{stem}.meta.tmp")), text.as_bytes())?;
        fs::rename(dir.join(format!("{stem}.meta.tmp")), &meta)?;
        fs::rename(&tmp, &path)?;
        sync_dir(&dir);
        Ok::<_, CoreError>(())
    })();
    if let Err(e) = result {
        let _ = fs::remove_file(&tmp);
        let _ = fs::remove_file(dir.join(format!("{stem}.meta.tmp")));
        let _ = fs::remove_file(&meta);
        return Err(e);
    }
    rotate(&dir, kind)?;
    Ok(SnapshotInfo {
        path,
        kind,
        app_version: APP_VERSION.to_owned(),
        schema_version,
        created_at,
        local_day: local_day.map(str::to_owned),
    })
}

/// 快照目录里已发布的快照，按时间从旧到新。
pub(crate) fn list(db: &Path) -> Result<Vec<SnapshotInfo>, CoreError> {
    list_dir(&backup_dir_for(db))
}

fn list_dir(dir: &Path) -> Result<Vec<SnapshotInfo>, CoreError> {
    let entries = match fs::read_dir(dir) {
        Ok(entries) => entries,
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => return Ok(Vec::new()),
        Err(e) => return Err(e.into()),
    };
    let mut out = Vec::new();
    for entry in entries {
        let path = entry?.path();
        if path.extension().and_then(|e| e.to_str()) != Some("sqlite") {
            continue;
        }
        let Ok(text) = fs::read_to_string(path.with_extension("meta")) else {
            continue;
        };
        if let Some(info) = parse_meta(&path, &text) {
            out.push(info);
        }
    }
    out.sort_by(|a, b| (a.created_at, &a.path).cmp(&(b.created_at, &b.path)));
    Ok(out)
}

fn parse_meta(path: &Path, text: &str) -> Option<SnapshotInfo> {
    let field = |key: &str| {
        text.lines()
            .find_map(|l| l.strip_prefix(key)?.strip_prefix('='))
    };
    Some(SnapshotInfo {
        path: path.to_owned(),
        kind: SnapshotKind::parse(field("kind")?)?,
        app_version: field("app_version")?.to_owned(),
        schema_version: field("schema_version")?.parse().ok()?,
        created_at: field("created_at")?.parse().ok()?,
        local_day: field("local_day")
            .filter(|d| !d.is_empty())
            .map(str::to_owned),
    })
}

/// 同类快照只留最新的 `SNAPSHOT_KEEP` 份。
fn rotate(dir: &Path, kind: SnapshotKind) -> Result<(), CoreError> {
    let same: Vec<SnapshotInfo> = list_dir(dir)?
        .into_iter()
        .filter(|s| s.kind == kind)
        .collect();
    let excess = same.len().saturating_sub(SNAPSHOT_KEEP);
    for old in &same[..excess] {
        fs::remove_file(old.path.with_extension("meta"))?;
        fs::remove_file(&old.path)?;
    }
    Ok(())
}

/// Online Backup API：读者照常读、写者短暂让步，得到某一时刻的一致副本。
/// 副本改成 DELETE 日志模式，成为不依赖 -wal 的单个文件。
fn copy_database(conn: &Connection, dest: &Path) -> Result<(), CoreError> {
    conn.backup(MAIN_DB, dest, None)?;
    let copy = Connection::open(dest)?;
    copy.query_row("PRAGMA journal_mode = DELETE", [], |_| Ok(()))?;
    copy.close().map_err(|(_, e)| e)?;
    Ok(())
}

/// 快照或候选库能被读、内部结构完整、没有悬空外键。
pub(crate) fn verify(path: &Path) -> Result<(), CoreError> {
    let invalid = |reason: String| CoreError::SnapshotInvalid { reason };
    let conn = Connection::open_with_flags(path, OpenFlags::SQLITE_OPEN_READ_ONLY)
        .map_err(|e| invalid(e.to_string()))?;
    let check: Vec<String> = conn
        .prepare("PRAGMA integrity_check")
        .and_then(|mut s| s.query_map([], |r| r.get(0))?.collect())
        .map_err(|e| invalid(e.to_string()))?;
    if check != ["ok"] {
        return Err(invalid(format!("integrity_check: {}", check.join("; "))));
    }
    let dangling: bool = conn
        .query_row(
            "SELECT EXISTS(SELECT 1 FROM pragma_foreign_key_check)",
            [],
            |r| r.get(0),
        )
        .map_err(|e| invalid(e.to_string()))?;
    if dangling {
        return Err(invalid(
            "foreign_key_check found dangling references".into(),
        ));
    }
    Ok(())
}

/// 结构不兼容的旧库移到哪里：`/x/errand.sqlite` → `/x/errand.incompatible-20261223-080910.sqlite`，
/// 同一秒里已有同名文件时加 `-2`、`-3`。
pub(crate) fn incompatible_path(db: &Path, now_ms: i64) -> PathBuf {
    let stem = db
        .file_stem()
        .unwrap_or_default()
        .to_string_lossy()
        .into_owned();
    let ext = db
        .extension()
        .map(|e| e.to_string_lossy().into_owned())
        .unwrap_or_else(|| "sqlite".into());
    let stamp = crate::date::utc_stamp(now_ms);
    let mut n = 1;
    loop {
        let suffix = if n == 1 {
            String::new()
        } else {
            format!("-{n}")
        };
        let candidate = db.with_file_name(format!("{stem}.incompatible-{stamp}{suffix}.{ext}"));
        if db_files(&candidate).iter().all(|f| !f.exists()) {
            return candidate;
        }
        n += 1;
    }
}

/// 把快照复制成候选库并校验、检查版本。迁移和试开由调用方用正常的打开流程完成。
/// 结构对不上的快照（正式版之前的旧快照）不迁移，直接拒绝。
pub(crate) fn prepare_candidate(snapshot: &Path, candidate: &Path) -> Result<(), CoreError> {
    remove_db_files(candidate)?;
    let invalid = |e: rusqlite::Error| CoreError::SnapshotInvalid {
        reason: e.to_string(),
    };
    // 只读打开快照，复制到候选路径：快照文件本身永不改动。
    let source =
        Connection::open_with_flags(snapshot, OpenFlags::SQLITE_OPEN_READ_ONLY).map_err(invalid)?;
    source.backup(MAIN_DB, candidate, None).map_err(invalid)?;
    drop(source);
    verify(candidate)?;
    let conn = Connection::open(candidate)?;
    match migrations::check(&conn)? {
        migrations::Compat::TooNew { found } => Err(CoreError::SchemaTooNew {
            found,
            supported: migrations::SCHEMA_VERSION,
        }),
        migrations::Compat::Incompatible { reason } => Err(CoreError::SnapshotInvalid { reason }),
        migrations::Compat::Empty => Err(CoreError::SnapshotInvalid {
            reason: "the snapshot is an empty database".into(),
        }),
        migrations::Compat::Current { .. } => Ok(()),
    }
}

/// 把当前库完整地写到 `to`（N42：应用把一份副本放进小组件的共享容器）。`VACUUM INTO` 在一个读事务里
/// 逐页写出一个独立、干净的库，不用停写、也不碰原库的 WAL。先写到旁边的临时名，再换上去：
/// 读的一方要么看到旧的、要么看到新的。目标已有的旧副本（含它的 -wal、-shm）先清掉。
pub(crate) fn write_copy(conn: &Connection, to: &Path) -> Result<(), CoreError> {
    if let Some(parent) = to.parent() {
        fs::create_dir_all(parent)?;
    }
    let staging = to.with_extension("sqlite.new");
    remove_db_files(&staging)?;
    conn.execute("VACUUM INTO ?1", [staging.to_string_lossy().as_ref()])?;
    // 旧副本的 WAL 必须先去掉：留着它配新主库会读到错的页。
    for suffix in ["-wal", "-shm"] {
        match fs::remove_file(sibling(to, suffix)) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.into()),
        }
    }
    fs::rename(&staging, to)?;
    Ok(())
}

/// 主库与 WAL/SHM 三个文件。
pub(crate) fn db_files(db: &Path) -> [PathBuf; 3] {
    [db.to_owned(), sibling(db, "-wal"), sibling(db, "-shm")]
}

pub(crate) fn remove_db_files(db: &Path) -> Result<(), CoreError> {
    for f in db_files(db) {
        match fs::remove_file(&f) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}

/// 把 `from` 的三个文件改名到 `to`（不存在的跳过）。
pub(crate) fn move_db_files(from: &Path, to: &Path) -> Result<(), CoreError> {
    for (src, dst) in db_files(from).iter().zip(db_files(to)) {
        match fs::rename(src, &dst) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(e) => return Err(e.into()),
        }
    }
    Ok(())
}

/// 恢复期间的路径：候选库、被隔离的原库、切换标记。
pub(crate) struct RestorePaths {
    pub(crate) candidate: PathBuf,
    pub(crate) isolated: PathBuf,
    pub(crate) marker: PathBuf,
}

impl RestorePaths {
    pub(crate) fn for_db(db: &Path) -> Self {
        Self {
            candidate: sibling(db, ".restore-candidate"),
            isolated: sibling(db, ".restore-original"),
            marker: sibling(db, ".restore-marker"),
        }
    }
}

/// 打开库之前调用：上次恢复在切换中途被打断（崩溃、断电）时，标记仍在。
/// 只要隔离的原库还在就把它放回原位，丢弃切了一半的候选库；然后删掉标记。
/// 切换前原库已 `wal_checkpoint(TRUNCATE)` 并关闭，原位残留的 -wal 不含未合并的数据，可以删。
pub(crate) fn recover_interrupted_restore(db: &Path) -> Result<(), CoreError> {
    let paths = RestorePaths::for_db(db);
    if !paths.marker.exists() {
        return Ok(());
    }
    if paths.isolated.exists() {
        remove_db_files(db)?;
        move_db_files(&paths.isolated, db)?;
    }
    remove_db_files(&paths.candidate)?;
    fs::remove_file(&paths.marker)?;
    sync_dir(db.parent().unwrap_or(Path::new(".")));
    Ok(())
}

pub(crate) fn write_marker(paths: &RestorePaths, snapshot: &Path) -> Result<(), CoreError> {
    write_synced(
        &paths.marker,
        format!("restoring_from={}\n", snapshot.display()).as_bytes(),
    )?;
    Ok(())
}

fn write_synced(path: &Path, bytes: &[u8]) -> std::io::Result<()> {
    use std::io::Write;
    let mut f = fs::File::create(path)?;
    f.write_all(bytes)?;
    f.sync_all()
}

/// 让改名落盘；有的平台（Windows）不能打开目录，失败时忽略。
fn sync_dir(dir: &Path) {
    if let Ok(d) = fs::File::open(dir) {
        let _ = d.sync_all();
    }
}

/// 恢复流程的故障注入点：测试用它模拟切换中途失败或进程被杀。
#[doc(hidden)]
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum RestoreFailpoint {
    /// 原库已隔离、候选库已就位，打开新库前返回错误：应自动回到原库。
    BeforeReopen,
    /// 同一位置直接结束进程：下次打开时按切换标记回到原库。
    AbortBeforeReopen,
}

thread_local! {
    static FAILPOINT: Cell<Option<RestoreFailpoint>> = const { Cell::new(None) };
}

/// 只在测试中使用：让本线程下一次恢复在指定位置失败。
#[doc(hidden)]
pub fn fail_next_restore(at: RestoreFailpoint) {
    FAILPOINT.with(|f| f.set(Some(at)));
}

pub(crate) fn take_failpoint() -> Option<RestoreFailpoint> {
    FAILPOINT.with(|f| f.take())
}
