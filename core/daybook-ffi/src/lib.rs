//! UniFFI 导出层：把 daybook-core 的命令、查询、变更通知和错误转换成 Swift / C# 可用的类型。
//! 只做类型转换，不放业务逻辑。

use std::panic::{catch_unwind, AssertUnwindSafe};
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};

use daybook_core::{ChangeSet, Command, Core, CoreError, FixedClock, Status, View};

uniffi::setup_scaffolding!();

/// 跨边界的错误：错误码是稳定字符串，界面层按它选择本地化文案。
#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum FfiError {
    #[error("{code}: {message}")]
    Failed {
        code: String,
        message: String,
        retryable: bool,
    },
}

impl From<CoreError> for FfiError {
    fn from(err: CoreError) -> Self {
        FfiError::Failed {
            code: err.code().as_str().into(),
            message: err.to_string(),
            retryable: err.retryable(),
        }
    }
}

fn invalid_argument(message: String) -> FfiError {
    FfiError::Failed {
        code: "invalid_argument".into(),
        message,
        retryable: false,
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiChange {
    pub revision: u64,
    pub ids: Vec<String>,
    pub views: Vec<String>,
}

impl From<&ChangeSet> for FfiChange {
    fn from(change: &ChangeSet) -> Self {
        FfiChange {
            revision: change.revision,
            ids: change.ids.clone(),
            views: change.views.iter().map(|v| v.as_str().to_owned()).collect(),
        }
    }
}

#[derive(Debug, Clone, PartialEq, uniffi::Record)]
pub struct FfiTodoRow {
    pub id: String,
    pub title: String,
    pub status: String,
    pub closed_day: Option<String>,
}

/// 界面层实现的回调。会在任意线程调用，界面层自行切回主线程。
#[uniffi::export(with_foreign)]
pub trait ChangeListener: Send + Sync {
    fn on_change(&self, change: FfiChange);
}

/// 核心句柄。核心本身不是线程安全的，这里用锁串行化；
/// 回调在释放锁之后才调用，界面层在回调里再调核心不会死锁。
#[derive(uniffi::Object)]
pub struct DaybookCore {
    core: Mutex<Core>,
    listeners: Mutex<Vec<(u64, Arc<dyn ChangeListener>)>>,
    next_token: AtomicU64,
}

#[uniffi::export]
impl DaybookCore {
    /// 内存库 + 固定时钟：测试与契约样例使用。
    #[uniffi::constructor]
    pub fn open_in_memory(day: String, time: String) -> Result<Arc<Self>, FfiError> {
        let core = Core::open_in_memory(FixedClock::at(&day, &time))?;
        Ok(Arc::new(Self {
            core: Mutex::new(core),
            listeners: Mutex::default(),
            next_token: AtomicU64::new(1),
        }))
    }

    /// 订阅变更通知，返回订阅令牌；窗口销毁时用它取消订阅（design.md §2.1）。
    pub fn subscribe(&self, listener: Arc<dyn ChangeListener>) -> u64 {
        let token = self.next_token.fetch_add(1, Ordering::Relaxed);
        self.listeners
            .lock()
            .expect("listeners lock")
            .push((token, listener));
        token
    }

    /// 取消订阅。令牌不存在（已取消过）时返回 false，不报错。
    pub fn unsubscribe(&self, token: u64) -> bool {
        let mut listeners = self.listeners.lock().expect("listeners lock");
        let before = listeners.len();
        listeners.retain(|(t, _)| *t != token);
        listeners.len() != before
    }

    pub fn create_todo(&self, title: String) -> Result<String, FfiError> {
        let outcome = self.run(Command::CreateTodo { title })?;
        Ok(outcome.created_id().expect("create returns an id"))
    }

    pub fn complete(&self, ids: Vec<String>) -> Result<(), FfiError> {
        self.run(Command::Complete { ids }).map(|_| ())
    }

    pub fn query(&self, view: String) -> Result<Vec<FfiTodoRow>, FfiError> {
        let view =
            View::parse(&view).ok_or_else(|| invalid_argument(format!("unknown view `{view}`")))?;
        let rows = self.core.lock().expect("core lock").query(view)?;
        Ok(rows
            .into_iter()
            .map(|r| FfiTodoRow {
                id: r.id,
                title: r.title,
                status: match r.status {
                    Status::Open => "open".into(),
                    Status::Completed => "completed".into(),
                },
                closed_day: r.closed_day,
            })
            .collect())
    }
}

impl DaybookCore {
    fn run(&self, command: Command) -> Result<daybook_core::Outcome, FfiError> {
        let outcome = self.core.lock().expect("core lock").execute(command)?;
        let change = FfiChange::from(outcome.change());
        let listeners = self.listeners.lock().expect("listeners lock").clone();
        for (token, listener) in listeners {
            // 命令已经提交：监听器出错（界面层抛异常在这里表现为 panic）只记日志，
            // 不改变命令结果，也不影响其他监听器；否则调用方会以为失败而重试。
            let delivered = catch_unwind(AssertUnwindSafe(|| listener.on_change(change.clone())));
            if delivered.is_err() {
                eprintln!(
                    "daybook: listener {token} failed on revision {}; command result unchanged",
                    change.revision
                );
            }
        }
        Ok(outcome)
    }
}
