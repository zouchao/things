//! `errand` 命令行与应用之间的本地 socket（design.md §9.1、T25）。
//!
//! 应用（唯一的写入宿主）在数据目录里监听 `errand.sock`；CLI 只是客户端，把参数拼成和 URL scheme
//! 完全一样的 `errand://` 链接发过去，由应用调用核心的 `Core::answer_url`。所以 URL、CLI、快速添加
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

/// 应用的回复。新的种类加一个新的 `kind`，已有的字段不变。
#[derive(Debug, Clone, PartialEq)]
pub enum Reply {
    /// `kind`：`created` / `show_item` / `show_view` / `changed`（L2：领域改名、删除）。
    Ok {
        kind: String,
        id: Option<String>,
        view: Option<String>,
    },
    /// `errand windows`（N2）：应用存下的窗口布局，从后到前，key 窗口在最后。
    Windows {
        windows: Vec<errand_core::WindowState>,
    },
    /// `errand copy`（N37）：一段文字，可以有换行。
    Text {
        text: String,
    },
    Error {
        code: String,
        message: String,
    },
}

impl Reply {
    pub fn from_result(
        result: Result<errand_core::quick_entry::UrlOutcome, errand_core::CoreError>,
    ) -> Reply {
        use errand_core::quick_entry::UrlOutcome;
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
            Ok(UrlOutcome::Windows { layout }) => Reply::Windows { windows: layout },
            Ok(UrlOutcome::Text { text }) => Reply::Text { text },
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
            Reply::Windows { windows } => {
                let windows: Vec<Value> = windows.iter().map(window_json).collect();
                json!({ "ok": true, "kind": "windows", "windows": windows })
            }
            Reply::Text { text } => json!({ "ok": true, "kind": "text", "text": text }),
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
        if v.get("ok")?.as_bool()? && s("kind")? == "windows" {
            let windows = v.get("windows")?.as_array()?;
            Some(Reply::Windows {
                windows: windows.iter().map(window_of).collect::<Option<_>>()?,
            })
        } else if v.get("ok")?.as_bool()? && s("kind")? == "text" {
            Some(Reply::Text { text: s("text")? })
        } else if v.get("ok")?.as_bool()? {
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

fn window_json(w: &errand_core::WindowState) -> Value {
    json!({
        "view": w.view, "x": w.x, "y": w.y, "width": w.width, "height": w.height,
        "screen": w.screen, "sidebar_hidden": w.sidebar_hidden, "sidebar_width": w.sidebar_width,
    })
}

fn window_of(v: &Value) -> Option<errand_core::WindowState> {
    let f = |k: &str| v.get(k).and_then(Value::as_f64);
    Some(errand_core::WindowState {
        view: v.get("view")?.as_str()?.to_owned(),
        x: f("x")?,
        y: f("y")?,
        width: f("width")?,
        height: f("height")?,
        screen: v.get("screen").and_then(Value::as_str).map(str::to_owned),
        sidebar_hidden: v.get("sidebar_hidden")?.as_bool()?,
        sidebar_width: f("sidebar_width")?,
    })
}
