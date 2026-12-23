//! `daybook` 命令行与应用之间的本地 socket（design.md §9.1、T25）。
//!
//! 应用（唯一的写入宿主）在数据目录里监听 `daybook.sock`；CLI 只是客户端，把参数拼成和 URL scheme
//! 完全一样的 `daybook://` 链接发过去，由应用调用核心的 `Core::open_url`。所以 URL、CLI、快速添加
//! 走的是同一条解析与命令路径，CLI 从不自己打开数据库：应用没运行时报错退出，不另开写者。
//!
//! 协议：一行请求（URL），一行 JSON 回复，然后关闭连接。

pub mod args;
pub mod client;
pub mod server;

use serde_json::{json, Value};

/// CLI 要做的事。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Request {
    Url(String),
    Help,
}

/// 应用的回复。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Reply {
    /// `kind`：`created` / `show_item` / `show_view` / `changed`（L2：领域改名、删除）。
    Ok {
        kind: String,
        id: Option<String>,
        view: Option<String>,
    },
    Error {
        code: String,
        message: String,
    },
}

impl Reply {
    pub fn from_result(
        result: Result<daybook_core::quick_entry::UrlOutcome, daybook_core::CoreError>,
    ) -> Reply {
        use daybook_core::quick_entry::UrlOutcome;
        match result {
            Ok(UrlOutcome::Created { id }) => Reply::Ok {
                kind: "created".into(),
                id: Some(id),
                view: None,
            },
            Ok(UrlOutcome::ShowItem { id }) => Reply::Ok {
                kind: "show_item".into(),
                id: Some(id),
                view: None,
            },
            Ok(UrlOutcome::Changed { id }) => Reply::Ok {
                kind: "changed".into(),
                id: Some(id),
                view: None,
            },
            Ok(UrlOutcome::ShowView { view }) => Reply::Ok {
                kind: "show_view".into(),
                id: None,
                view: Some(view),
            },
            Err(e) => Reply::Error {
                code: e.code().as_str().into(),
                message: e.to_string(),
            },
        }
    }

    pub fn to_json(&self) -> Value {
        match self {
            Reply::Ok { kind, id, view } => {
                json!({ "ok": true, "kind": kind, "id": id, "view": view })
            }
            Reply::Error { code, message } => {
                json!({ "ok": false, "code": code, "message": message })
            }
        }
    }

    pub fn to_line(&self) -> String {
        self.to_json().to_string()
    }

    pub fn from_line(line: &str) -> Option<Reply> {
        let v: Value = serde_json::from_str(line).ok()?;
        let s = |k: &str| v.get(k).and_then(Value::as_str).map(str::to_owned);
        if v.get("ok")?.as_bool()? {
            Some(Reply::Ok {
                kind: s("kind")?,
                id: s("id"),
                view: s("view"),
            })
        } else {
            Some(Reply::Error {
                code: s("code")?,
                message: s("message").unwrap_or_default(),
            })
        }
    }
}
