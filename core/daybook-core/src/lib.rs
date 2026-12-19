//! Daybook 核心：领域模型、命令、视图查询。
//! 界面层（Swift / C#）只通过这里导出的命令、查询和变更通知与数据交互。

mod backup;
mod clock;
pub mod commands;
mod error;
mod migrations;
mod search;
pub mod seed;
mod store;
mod undo;

pub use backup::{backup_dir_for, SnapshotInfo, SnapshotKind, APP_VERSION, SNAPSHOT_KEEP};
#[doc(hidden)]
pub use backup::{fail_next_restore, RestoreFailpoint};
pub use clock::{Clock, FixedClock};
pub use error::{CoreError, ErrorCode};
pub use migrations::SCHEMA_VERSION;
pub use search::{normalize_for_search, SearchHit, SearchScope, NORMALIZATION_VERSION};
pub use undo::{History, UNDO_LIMIT};

use store::Store;

/// 写命令。每个变体对应一个稳定的命令 ID（见 `Command::id`）。
#[derive(Debug, Clone, PartialEq)]
pub enum Command {
    CreateTodo {
        title: String,
    },
    Complete {
        ids: Vec<String>,
    },
    /// 撤销最近一组用户修改。
    Undo,
    /// 重做最近一次撤销。
    Redo,
}

impl Command {
    /// 稳定命令 ID：菜单、快捷键、撤销标签和契约样例都引用它，发布后不得改名。
    pub fn id(&self) -> &'static str {
        match self {
            Command::CreateTodo { .. } => "todo.create",
            Command::Complete { .. } => "todo.complete",
            Command::Undo => "edit.undo",
            Command::Redo => "edit.redo",
        }
    }
}

/// 业务状态。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Status {
    Open,
    Completed,
}

/// 提交成功后发出的变更：界面层据此刷新受影响的视图。
#[derive(Debug, Clone, PartialEq, Default)]
pub struct ChangeSet {
    pub revision: u64,
    pub ids: Vec<String>,
    pub views: Vec<View>,
}

/// 命令执行结果。
#[derive(Debug, Clone, PartialEq)]
pub struct Outcome {
    created: Option<String>,
    change: ChangeSet,
}

impl Outcome {
    /// 创建类命令返回新对象的 ID。
    pub fn created_id(&self) -> Option<String> {
        self.created.clone()
    }

    pub fn change(&self) -> &ChangeSet {
        &self.change
    }
}

/// 系统视图。
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum View {
    Inbox,
}

impl View {
    /// 稳定视图名，用于契约样例与界面层的视图键。
    pub fn as_str(&self) -> &'static str {
        match self {
            View::Inbox => "inbox",
        }
    }

    pub fn parse(name: &str) -> Option<View> {
        match name {
            "inbox" => Some(View::Inbox),
            _ => None,
        }
    }
}

/// 视图中的一行。
#[derive(Debug, Clone, PartialEq)]
pub struct TodoRow {
    pub id: String,
    pub title: String,
    pub status: Status,
    /// 关闭时的本地日期；未关闭为 `None`。
    pub closed_day: Option<String>,
}

/// 批量导入的一个项目。
#[derive(Debug, Clone, PartialEq)]
pub struct ImportProject {
    pub title: String,
    pub notes: String,
}

/// 批量导入的一个任务；`project` 是同批 `projects` 的下标，`None` 进收件箱。
#[derive(Debug, Clone, PartialEq)]
pub struct ImportTodo {
    pub title: String,
    pub notes: String,
    pub checklist: Vec<String>,
    pub project: Option<usize>,
}

/// 一次事务写入的一批数据：基准种子与将来的导入共用。
#[derive(Debug, Clone, PartialEq, Default)]
pub struct ImportBatch {
    pub projects: Vec<ImportProject>,
    pub todos: Vec<ImportTodo>,
}

/// 变更订阅者：每次提交成功后调用一次，失败的命令不调用。
pub type Listener = Box<dyn Fn(&ChangeSet) + Send>;

pub struct Core {
    store: Store,
    clock: Box<dyn Clock>,
    listeners: std::sync::Mutex<Vec<Listener>>,
}

impl Core {
    pub fn open_in_memory(clock: impl Clock + 'static) -> Result<Self, CoreError> {
        Ok(Self {
            store: Store::open_in_memory()?,
            clock: Box::new(clock),
            listeners: Default::default(),
        })
    }

    /// 打开（或新建）磁盘库：WAL、外键、有限 busy_timeout。
    pub fn open(path: &std::path::Path, clock: impl Clock + 'static) -> Result<Self, CoreError> {
        Ok(Self {
            store: Store::open(path)?,
            clock: Box::new(clock),
            listeners: Default::default(),
        })
    }

    pub fn subscribe(&self, listener: Listener) {
        self.listeners
            .lock()
            .expect("listeners lock")
            .push(listener);
    }

    /// 执行命令；提交成功后通知订阅者。
    pub fn execute(&self, command: Command) -> Result<Outcome, CoreError> {
        let outcome = self.apply(command)?;
        self.notify(&outcome.change);
        Ok(outcome)
    }

    fn apply(&self, command: Command) -> Result<Outcome, CoreError> {
        match command {
            Command::CreateTodo { title } => {
                let (id, revision) = self.store.insert_inbox_todo(&title)?;
                Ok(Outcome {
                    created: Some(id.clone()),
                    change: ChangeSet {
                        revision,
                        ids: vec![id],
                        views: vec![View::Inbox],
                    },
                })
            }
            Command::Complete { ids } => {
                let revision = self.store.complete(&ids, &self.clock.today())?;
                Ok(Outcome {
                    created: None,
                    change: ChangeSet {
                        revision,
                        ids,
                        views: vec![View::Inbox],
                    },
                })
            }
            Command::Undo | Command::Redo => {
                let direction = if command == Command::Undo {
                    undo::Direction::Undo
                } else {
                    undo::Direction::Redo
                };
                let (ids, revision) = self.store.undo_step(direction)?;
                Ok(Outcome {
                    created: None,
                    change: ChangeSet {
                        revision,
                        ids,
                        views: vec![View::Inbox],
                    },
                })
            }
        }
    }

    fn notify(&self, change: &ChangeSet) {
        for listener in self.listeners.lock().expect("listeners lock").iter() {
            listener(change);
        }
    }

    /// 撤销/重做菜单的状态。只读本连接的 TEMP 表，读失败按空历史处理。
    pub fn history(&self) -> History {
        self.store.history().unwrap_or_default()
    }

    /// 立即做一份每日快照（Online Backup API，校验后原子发布，只在成功后轮换最近 7 份）。
    /// 内存库没有快照，返回存储错误。
    pub fn snapshot(&self) -> Result<SnapshotInfo, CoreError> {
        let path = self.file_path()?;
        backup::write_snapshot_on(
            self.store.conn(),
            path,
            SnapshotKind::Daily,
            SCHEMA_VERSION,
            Some(&self.clock.today()),
        )
    }

    /// 每日首次运行或跨日调用：今天还没有每日快照时做一份，否则返回 `None`。
    pub fn snapshot_if_due(&self) -> Result<Option<SnapshotInfo>, CoreError> {
        let today = self.clock.today();
        let done = self
            .snapshots()?
            .iter()
            .any(|s| s.kind == SnapshotKind::Daily && s.local_day.as_deref() == Some(&today));
        if done {
            return Ok(None);
        }
        self.snapshot().map(Some)
    }

    /// 已发布的快照（三种都在内），按时间从旧到新。
    pub fn snapshots(&self) -> Result<Vec<SnapshotInfo>, CoreError> {
        backup::list(self.file_path()?)
    }

    /// 用快照替换当前库（design.md §6.1）。先在独立路径复制、校验、迁移、试开候选库，
    /// 不可读、损坏或版本过新的快照在这一步被拒绝，原库不动。然后给当前库做恢复前快照，
    /// 关闭连接、隔离原库及 WAL/SHM、把候选库换到原位；切换失败则放回原库并重新打开。
    /// 切换期间留有标记文件，进程中途退出时下次 `open` 回到原库。
    /// 成功后两个撤销栈清空、搜索投影重建，并通知订阅者全部刷新。
    pub fn restore(&mut self, snapshot: &std::path::Path) -> Result<ChangeSet, CoreError> {
        let path = self.file_path()?.to_owned();
        let paths = backup::RestorePaths::for_db(&path);
        // 上次成功恢复后没清掉的隔离副本（已有恢复前快照），先清掉免得和这次混在一起。
        backup::remove_db_files(&paths.isolated)?;
        let staged = (|| {
            backup::prepare_candidate(snapshot, &paths.candidate)?;
            Store::open_file(&paths.candidate, None)?.close()
        })();
        if let Err(e) = staged {
            let _ = backup::remove_db_files(&paths.candidate);
            return Err(e);
        }
        backup::write_snapshot_on(
            self.store.conn(),
            &path,
            SnapshotKind::PreRestore,
            SCHEMA_VERSION,
            Some(&self.clock.today()),
        )?;
        let seen_revision = self.store.revision()?;

        let old = std::mem::replace(&mut self.store, Store::open_in_memory()?);
        if let Err(e) = old.close() {
            self.store = Store::open(&path)?;
            let _ = backup::remove_db_files(&paths.candidate);
            return Err(e);
        }
        match Self::switch(&path, &paths, snapshot) {
            Ok(store) => {
                self.store = store;
                // 删标记是提交点：此后中断也不再回到原库。隔离的原库已有恢复前快照，清理失败不影响结果。
                std::fs::remove_file(&paths.marker)?;
                let _ = backup::remove_db_files(&paths.isolated);
            }
            Err(e) => {
                // 标记还在：按中断恢复的同一路径放回原库，再正常打开。
                backup::recover_interrupted_restore(&path)?;
                self.store = Store::open(&path)?;
                return Err(e);
            }
        }
        let change = ChangeSet {
            revision: self.store.after_restore(seen_revision)?,
            ids: Vec::new(),
            views: vec![View::Inbox],
        };
        self.notify(&change);
        Ok(change)
    }

    fn switch(
        path: &std::path::Path,
        paths: &backup::RestorePaths,
        snapshot: &std::path::Path,
    ) -> Result<Store, CoreError> {
        backup::write_marker(paths, snapshot)?;
        backup::move_db_files(path, &paths.isolated)?;
        backup::move_db_files(&paths.candidate, path)?;
        match backup::take_failpoint() {
            Some(RestoreFailpoint::BeforeReopen) => {
                return Err(CoreError::Io(std::io::Error::other(
                    "injected failure before reopening the restored library",
                )))
            }
            Some(RestoreFailpoint::AbortBeforeReopen) => std::process::abort(),
            None => {}
        }
        Store::open_file(path, Some(path))
    }

    fn file_path(&self) -> Result<&std::path::Path, CoreError> {
        self.store.path().ok_or_else(|| {
            CoreError::Io(std::io::Error::new(
                std::io::ErrorKind::Unsupported,
                "in-memory library has no snapshots",
            ))
        })
    }

    /// 一个事务导入整批数据；成功后通知订阅者。返回的 ID 先项目后任务，与批内顺序一致。
    pub fn import(&self, batch: ImportBatch) -> Result<Vec<String>, CoreError> {
        let (ids, revision) = self.store.import(&batch)?;
        let change = ChangeSet {
            revision,
            ids: ids.clone(),
            views: vec![View::Inbox],
        };
        self.notify(&change);
        Ok(ids)
    }

    pub fn search(&self, query: &str, scope: SearchScope) -> Result<Vec<SearchHit>, CoreError> {
        self.store.search(query, scope)
    }

    pub fn query(&self, view: View) -> Result<Vec<TodoRow>, CoreError> {
        match view {
            View::Inbox => self.store.inbox(),
        }
    }
}
