//! 命令行参数 → `errand://` 链接。与 URL scheme 同一套参数名，值原样交给核心解析。
//!
//! ```text
//! errand add <title> [--when <text>] [--deadline <text>] [--list <name|id>] [--notes <text>] [--tags <a,b>] [--json]
//! errand show <view> | errand show --id <uuid>
//! errand area rename <area> <title> | errand area delete <area>
//! errand area move <area> [--after <area>] [--before <area>]
//! errand project move <project> [--area <area>] [--after <project>] [--before <project>]
//! errand todo convert <id>
//! errand windows
//! errand copy <text|json|link> <list> | errand copy <text|json|link> --id <uuid>
//! ```

use errand_core::quick_entry::encode;

use crate::Request;

pub const USAGE: &str = "usage: errand add <title> [--when <text>] [--deadline <text>] [--list <name|id>] [--notes <text>] [--tags <a,b>] [--json]
       errand show <inbox|today|upcoming|anytime|someday|logbook|trash|tomorrow|deadlines|repeating|all_projects|logged_projects|notes|YYYY-MM-DD> | errand show --id <uuid>
       errand area rename <name|id> <new title> | errand area delete <name|id>
       errand area move <name|id> [--after <area>] [--before <area>]
       errand project move <name|id> [--area <area>, empty for none] [--after <project>] [--before <project>]
       errand todo convert <id>
       errand windows [--json]
       errand copy <text|json|link> <list, as in show> | errand copy <text|json|link> --id <uuid>";

/// 解析参数（不含程序名）。`--json` 由调用方处理，这里忽略。
pub fn parse(args: &[String]) -> Result<Request, String> {
    let Some((verb, rest)) = args.split_first() else {
        return Err(USAGE.into());
    };
    let (flags, positional) = split(rest)?;
    let allowed: &[&str] = match verb.as_str() {
        "add" => &["when", "deadline", "list", "notes", "tags"],
        "show" | "copy" => &["id"],
        "area" | "project" if positional.first().map(String::as_str) == Some("move") => {
            match verb.as_str() {
                "area" => &["after", "before"],
                _ => &["area", "after", "before"],
            }
        }
        "area" | "windows" | "todo" => &[],
        "help" | "--help" | "-h" => return Ok(Request::Help),
        other => return Err(format!("unknown command `{other}`\n{USAGE}")),
    };
    if let Some((k, _)) = flags.iter().find(|(k, _)| !allowed.contains(&k.as_str())) {
        return Err(format!("unknown option `--{k}` for {verb}"));
    }
    let mut query = Vec::new();
    match verb.as_str() {
        // N2：应用存下的窗口布局（只读；布局由应用自己保存）。
        "windows" if positional.is_empty() => Ok(Request::Url("errand://windows".into())),
        "windows" => Err(format!("windows takes no arguments\n{USAGE}")),
        // 拷贝为（N37）：内置列表的名字和 ID 都是 `show?id=` 认的那些，由应用解析。
        "copy" => {
            let format = match positional.first().map(String::as_str) {
                Some(f @ ("text" | "json" | "link")) => f,
                _ => return Err(format!("copy takes text, json or link\n{USAGE}")),
            };
            let id = flags.first().map(|(_, id)| id);
            match (id, &positional[1..]) {
                (Some(id), []) | (None, [id]) => Ok(Request::Url(format!(
                    "errand://copy?as={format}&id={}",
                    encode(id)
                ))),
                _ => Err(format!("copy needs one list or --id\n{USAGE}")),
            }
        }
        "add" => {
            let title = match positional.as_slice() {
                [t] => t,
                [] => return Err(format!("add needs a title\n{USAGE}")),
                _ => return Err("add takes one title; quote it if it has spaces".into()),
            };
            query.push(format!("title={}", encode(title)));
            for key in ["when", "deadline", "list", "notes", "tags"] {
                if let Some((_, v)) = flags.iter().find(|(k, _)| k == key) {
                    query.push(format!("{key}={}", encode(v)));
                }
            }
            Ok(Request::Url(format!("errand://add?{}", query.join("&"))))
        }
        // 侧边栏的拖动排序（N6）：名称或 ID，由应用解析。
        "area" | "project" if positional.first().map(String::as_str) == Some("move") => {
            let [_, target] = positional.as_slice() else {
                return Err(format!("{verb} move takes one {verb}\n{USAGE}"));
            };
            let (action, key) = if verb == "area" {
                ("reorder-area", "area")
            } else {
                ("reorder-project", "project")
            };
            query.push(format!("{key}={}", encode(target)));
            for key in ["area", "after", "before"] {
                if let Some((_, v)) = flags.iter().find(|(k, _)| k == key) {
                    query.push(format!("{key}={}", encode(v)));
                }
            }
            Ok(Request::Url(format!(
                "errand://{action}?{}",
                query.join("&")
            )))
        }
        // 领域改名、删除（L2）：`area` 是名称或 ID，由应用解析。
        "area" => match positional.as_slice() {
            [op, area, title] if op == "rename" => Ok(Request::Url(format!(
                "errand://rename-area?area={}&title={}",
                encode(area),
                encode(title)
            ))),
            [op, area] if op == "delete" => Ok(Request::Url(format!(
                "errand://delete-area?area={}",
                encode(area)
            ))),
            _ => Err(format!(
                "area takes `rename <area> <title>`, `delete <area>` or `move <area>`\n{USAGE}"
            )),
        },
        "project" => Err(format!("project takes `move <project>`\n{USAGE}")),
        // 任务转换为项目（N12）：只认 ID，任务没有唯一的名字。
        "todo" => match positional.as_slice() {
            [op, id] if op == "convert" => Ok(Request::Url(format!(
                "errand://convert-todo?id={}",
                encode(id)
            ))),
            _ => Err(format!("todo takes `convert <id>`\n{USAGE}")),
        },
        _ => {
            let id = flags.iter().find(|(k, _)| k == "id").map(|(_, v)| v);
            match (id, positional.as_slice()) {
                (Some(id), []) => Ok(Request::Url(format!("errand://show?id={}", encode(id)))),
                (None, [view]) => Ok(Request::Url(format!("errand://show?view={}", encode(view)))),
                _ => Err(format!("show needs a view or --id\n{USAGE}")),
            }
        }
    }
}

type Flags = Vec<(String, String)>;

fn split(args: &[String]) -> Result<(Flags, Vec<String>), String> {
    let mut flags = Vec::new();
    let mut positional = Vec::new();
    let mut it = args.iter();
    while let Some(a) = it.next() {
        if a == "--json" {
            continue;
        }
        if let Some(name) = a.strip_prefix("--") {
            let (k, v) = match name.split_once('=') {
                Some((k, v)) => (k.to_owned(), v.to_owned()),
                None => {
                    let v = it.next().ok_or_else(|| format!("`{a}` needs a value"))?;
                    (name.to_owned(), v.clone())
                }
            };
            if flags.iter().any(|(seen, _)| *seen == k) {
                return Err(format!("`--{k}` given twice"));
            }
            flags.push((k, v));
        } else {
            positional.push(a.clone());
        }
    }
    Ok((flags, positional))
}
