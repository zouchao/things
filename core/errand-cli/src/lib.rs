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
mod transport;

use serde_json::{json, Value};

/// CLI 要做的事。
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum Request {
    Url(String),
    Help,
}

/// 应用的回复（N58 Stage 3b）：ID / 视图键跟着变体走，「created 带 view」这种非法态写不出来。
/// **socket 上的 JSON 写法不变**（`to_json` / `from_line`）：CLI 要和正在运行的旧版应用互通，
/// 字符串 ↔ 变体的解析只留在 `from_line` 这个 wire 反序列化边界，认不出的回复照旧返回 `None`。
#[derive(Debug, Clone, PartialEq)]
pub enum Reply {
    Created {
        id: String,
    },
    ShowItem {
        id: String,
    },
    ShowView {
        view: String,
    },
    /// 改了一个已有的对象（L2：领域改名、删除）。
    Changed {
        id: String,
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
            Ok(UrlOutcome::Created { id }) => Reply::Created { id },
            Ok(UrlOutcome::ShowItem { id }) => Reply::ShowItem { id },
            Ok(UrlOutcome::Changed { id }) => Reply::Changed { id },
            Ok(UrlOutcome::ShowView { view }) => Reply::ShowView { view },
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
            // 线上写法与类型化前逐字节相同：kind 照发，缺的那个字段照发 null。
            Reply::Created { id } => {
                json!({ "ok": true, "kind": "created", "id": id, "view": null })
            }
            Reply::ShowItem { id } => {
                json!({ "ok": true, "kind": "show_item", "id": id, "view": null })
            }
            Reply::ShowView { view } => {
                json!({ "ok": true, "kind": "show_view", "id": null, "view": view })
            }
            Reply::Changed { id } => {
                json!({ "ok": true, "kind": "changed", "id": id, "view": null })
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
            // wire 边界：kind 字符串 → 变体。认不出的 kind、或该带的字段没带，
            // 都走 `from_line` 既有的拒绝契约（None → client 报 InvalidData）。
            Some(match s("kind")?.as_str() {
                "created" => Reply::Created { id: s("id")? },
                "show_item" => Reply::ShowItem { id: s("id")? },
                "show_view" => Reply::ShowView { view: s("view")? },
                "changed" => Reply::Changed { id: s("id")? },
                _ => return None,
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
