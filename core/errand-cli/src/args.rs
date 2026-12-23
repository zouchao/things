//! 命令行参数 → `daybook://` 链接。与 URL scheme 同一套参数名，值原样交给核心解析。
//!
//! ```text
//! daybook add <title> [--when <text>] [--deadline <text>] [--list <name|id>] [--notes <text>] [--tags <a,b>] [--json]
//! daybook show <view> | daybook show --id <uuid>
//! daybook area rename <area> <title> | daybook area delete <area>
//! ```

use daybook_core::quick_entry::encode;

use crate::Request;

pub const USAGE: &str = "usage: daybook add <title> [--when <text>] [--deadline <text>] [--list <name|id>] [--notes <text>] [--tags <a,b>] [--json]
       daybook show <inbox|today|upcoming|anytime|someday|logbook|trash|all_projects|logged_projects> | daybook show --id <uuid>
       daybook area rename <name|id> <new title> | daybook area delete <name|id>";

/// 解析参数（不含程序名）。`--json` 由调用方处理，这里忽略。
pub fn parse(args: &[String]) -> Result<Request, String> {
    let Some((verb, rest)) = args.split_first() else {
        return Err(USAGE.into());
    };
    let (flags, positional) = split(rest)?;
    let allowed: &[&str] = match verb.as_str() {
        "add" => &["when", "deadline", "list", "notes", "tags"],
        "show" => &["id"],
        "area" => &[],
        "help" | "--help" | "-h" => return Ok(Request::Help),
        other => return Err(format!("unknown command `{other}`\n{USAGE}")),
    };
    if let Some((k, _)) = flags.iter().find(|(k, _)| !allowed.contains(&k.as_str())) {
        return Err(format!("unknown option `--{k}` for {verb}"));
    }
    let mut query = Vec::new();
    match verb.as_str() {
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
            Ok(Request::Url(format!("daybook://add?{}", query.join("&"))))
        }
        // 领域改名、删除（L2）：`area` 是名称或 ID，由应用解析。
        "area" => match positional.as_slice() {
            [op, area, title] if op == "rename" => Ok(Request::Url(format!(
                "daybook://rename-area?area={}&title={}",
                encode(area),
                encode(title)
            ))),
            [op, area] if op == "delete" => Ok(Request::Url(format!(
                "daybook://delete-area?area={}",
                encode(area)
            ))),
            _ => Err(format!(
                "area takes `rename <area> <title>` or `delete <area>`\n{USAGE}"
            )),
        },
        _ => {
            let id = flags.iter().find(|(k, _)| k == "id").map(|(_, v)| v);
            match (id, positional.as_slice()) {
                (Some(id), []) => Ok(Request::Url(format!("daybook://show?id={}", encode(id)))),
                (None, [view]) => Ok(Request::Url(format!(
                    "daybook://show?view={}",
                    encode(view)
                ))),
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
