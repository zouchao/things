//! 重放 `core/fixtures/contract/*.json`。样例只用稳定字符串（命令 ID、视图名、错误码），
//! 所以 Swift / C# 绑定可以写同样的重放器、读同一批文件。

use std::collections::HashMap;
use std::path::Path;

use daybook_core::{Command, Core, CoreError, FixedClock, Outcome, Status, TodoRow, View};
use serde_json::Value;

#[test]
fn every_contract_fixture_replays() {
    let dir = Path::new(env!("CARGO_MANIFEST_DIR")).join("../fixtures/contract");
    let mut files: Vec<_> = std::fs::read_dir(&dir)
        .expect("fixture dir")
        .map(|e| e.unwrap().path())
        .collect();
    files.sort();
    assert!(!files.is_empty(), "no fixtures in {}", dir.display());
    for file in files {
        let fixture: Value =
            serde_json::from_str(&std::fs::read_to_string(&file).unwrap()).unwrap();
        replay(&fixture).unwrap_or_else(|msg| panic!("{}: {msg}", file.display()));
    }
}

fn replay(fixture: &Value) -> Result<(), String> {
    let clock = &fixture["clock"];
    let core = Core::open_in_memory(FixedClock::at(
        str_of(&clock["day"]),
        str_of(&clock["time"]),
    ))
    .map_err(|e| e.to_string())?;
    let mut aliases: HashMap<String, String> = HashMap::new();

    for (n, step) in fixture["steps"].as_array().unwrap().iter().enumerate() {
        let at = |msg: String| format!("step {n}: {msg}");
        if let Some(action) = step.get("do") {
            let command = build_command(action, &aliases).map_err(at)?;
            check_command_id(action, &command).map_err(at)?;
            let result = core.execute(command);
            check_result(step, result, &mut aliases).map_err(at)?;
        } else if let Some(view) = step.get("query") {
            let rows = core
                .query(view_of(str_of(view)).map_err(at)?)
                .map_err(|e| at(e.to_string()))?;
            check_rows(&step["expect_rows"], &rows, &aliases).map_err(at)?;
        } else {
            return Err(at("step needs `do` or `query`".into()));
        }
    }
    Ok(())
}

fn build_command(action: &Value, aliases: &HashMap<String, String>) -> Result<Command, String> {
    match str_of(&action["command"]) {
        "todo.create" => Ok(Command::CreateTodo {
            title: str_of(&action["title"]).to_owned(),
        }),
        "todo.complete" => Ok(Command::Complete {
            ids: action["ids"]
                .as_array()
                .unwrap()
                .iter()
                .map(|v| resolve(str_of(v), aliases))
                .collect(),
        }),
        other => Err(format!("unknown command id `{other}`")),
    }
}

/// 样例里的命令 ID 必须和核心导出的稳定 ID 一致，界面层的菜单和快捷键也靠它。
fn check_command_id(action: &Value, command: &Command) -> Result<(), String> {
    let expected = str_of(&action["command"]);
    if command.id() != expected {
        return Err(format!(
            "Command::id() is `{}`, fixture says `{expected}`",
            command.id()
        ));
    }
    Ok(())
}

fn check_result(
    step: &Value,
    result: Result<Outcome, CoreError>,
    aliases: &mut HashMap<String, String>,
) -> Result<(), String> {
    match (result, step.get("expect_error")) {
        (Err(err), Some(expected)) => {
            if err.code().as_str() != str_of(&expected["code"]) {
                return Err(format!(
                    "error code `{}`, expected `{}`",
                    err.code().as_str(),
                    str_of(&expected["code"])
                ));
            }
            if err.retryable() != expected["retryable"].as_bool().unwrap() {
                return Err(format!("retryable = {}", err.retryable()));
            }
            Ok(())
        }
        (Err(err), None) => Err(format!("unexpected error: {err}")),
        (Ok(_), Some(_)) => Err("expected an error, command succeeded".into()),
        (Ok(outcome), None) => {
            if let Some(name) = step.get("save_created_as") {
                let id = outcome.created_id().ok_or("command created nothing")?;
                aliases.insert(str_of(name).to_owned(), id);
            }
            if let Some(expected) = step.get("expect_change") {
                let change = outcome.change();
                let want_ids: Vec<String> = expected["ids"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(|v| resolve(str_of(v), aliases))
                    .collect();
                let want_views: Vec<&str> = expected["views"]
                    .as_array()
                    .unwrap()
                    .iter()
                    .map(str_of)
                    .collect();
                let got_views: Vec<&str> = change.views.iter().map(|v| v.as_str()).collect();
                if change.revision != expected["revision"].as_u64().unwrap() {
                    return Err(format!(
                        "revision {}, expected {}",
                        change.revision, expected["revision"]
                    ));
                }
                if change.ids != want_ids {
                    return Err(format!(
                        "change ids {:?}, expected {want_ids:?}",
                        change.ids
                    ));
                }
                if got_views != want_views {
                    return Err(format!(
                        "change views {got_views:?}, expected {want_views:?}"
                    ));
                }
            }
            Ok(())
        }
    }
}

fn check_rows(
    expected: &Value,
    rows: &[TodoRow],
    aliases: &HashMap<String, String>,
) -> Result<(), String> {
    let expected = expected.as_array().unwrap();
    if expected.len() != rows.len() {
        return Err(format!("{} rows, expected {}", rows.len(), expected.len()));
    }
    for (want, got) in expected.iter().zip(rows) {
        let status = match got.status {
            Status::Open => "open",
            Status::Completed => "completed",
        };
        let fields = [
            ("id", resolve(str_of(&want["id"]), aliases), got.id.clone()),
            (
                "title",
                str_of(&want["title"]).to_owned(),
                got.title.clone(),
            ),
            (
                "status",
                str_of(&want["status"]).to_owned(),
                status.to_owned(),
            ),
            (
                "closed_day",
                want["closed_day"].as_str().unwrap_or("null").to_owned(),
                got.closed_day.clone().unwrap_or_else(|| "null".into()),
            ),
        ];
        for (name, want, got) in fields {
            if want != got {
                return Err(format!("row {name} `{got}`, expected `{want}`"));
            }
        }
    }
    Ok(())
}

fn view_of(name: &str) -> Result<View, String> {
    View::parse(name).ok_or_else(|| format!("unknown view `{name}`"))
}

fn resolve(token: &str, aliases: &HashMap<String, String>) -> String {
    token
        .strip_prefix('$')
        .and_then(|k| aliases.get(k))
        .cloned()
        .unwrap_or_else(|| token.to_owned())
}

fn str_of(v: &Value) -> &str {
    v.as_str()
        .unwrap_or_else(|| panic!("expected string, got {v}"))
}
