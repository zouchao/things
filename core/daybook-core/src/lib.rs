//! Daybook 核心：领域模型、命令、视图查询。
//! 界面层（Swift / C#）只通过这里导出的命令、查询和变更通知与数据交互。

mod clock;
mod error;
mod store;

pub use clock::{Clock, FixedClock};
pub use error::{CoreError, ErrorCode};

use store::Store;

/// 写命令。每个变体对应一个稳定的命令 ID（见 `Command::id`）。
#[derive(Debug, Clone, PartialEq)]
pub enum Command {
    CreateTodo { title: String },
    Complete { ids: Vec<String> },
}

impl Command {
    /// 稳定命令 ID：菜单、快捷键、撤销标签和契约样例都引用它，发布后不得改名。
    pub fn id(&self) -> &'static str {
        match self {
            Command::CreateTodo { .. } => "todo.create",
            Command::Complete { .. } => "todo.complete",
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

    pub fn subscribe(&self, listener: Listener) {
        self.listeners
            .lock()
            .expect("listeners lock")
            .push(listener);
    }

    /// 执行命令；提交成功后通知订阅者。
    pub fn execute(&self, command: Command) -> Result<Outcome, CoreError> {
        let outcome = self.apply(command)?;
        for listener in self.listeners.lock().expect("listeners lock").iter() {
            listener(&outcome.change);
        }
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
        }
    }

    pub fn query(&self, view: View) -> Result<Vec<TodoRow>, CoreError> {
        match view {
            View::Inbox => self.store.inbox(),
        }
    }
}
