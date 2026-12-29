//! `errand` 命令行（design.md §9.1、T25）。

use std::path::PathBuf;
use std::process::Command;

use errand_cli::{args, client, server, Reply, Request};
use errand_core::{Core, ItemKind, ManualClock};

fn bin() -> Command {
    Command::new(env!("CARGO_BIN_EXE_errand"))
}

#[test]
fn add_arguments_become_the_same_url_the_scheme_uses() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert_eq!(
        to_url(&["add", "写周报", "--when", "fri", "--list", "工作"]).unwrap(),
        Request::Url(
            "errand://add?title=%E5%86%99%E5%91%A8%E6%8A%A5&when=fri&list=%E5%B7%A5%E4%BD%9C"
                .into()
        )
    );
    assert_eq!(
        to_url(&["add", "--deadline=2027-01-08", "a b", "--notes", "n"]).unwrap(),
        Request::Url("errand://add?title=a%20b&deadline=2027-01-08&notes=n".into())
    );
    assert_eq!(
        to_url(&["show", "today"]).unwrap(),
        Request::Url("errand://show?view=today".into())
    );
    assert_eq!(
        to_url(&["show", "all_projects"]).unwrap(),
        Request::Url("errand://show?view=all_projects".into())
    );
    assert_eq!(
        to_url(&["show", "deadlines"]).unwrap(),
        Request::Url("errand://show?view=deadlines".into())
    );
    assert_eq!(
        to_url(&["show", "--id", "0193"]).unwrap(),
        Request::Url("errand://show?id=0193".into())
    );
    for (bad, needle) in [
        (vec!["add"], "title"),
        (vec!["add", "x", "--when"], "--when"),
        (vec!["add", "x", "--colour", "red"], "--colour"),
        (vec!["add", "x", "y"], "one title"),
        (vec!["remove", "x"], "remove"),
        (vec![], "usage"),
    ] {
        let err = to_url(&bad).unwrap_err();
        assert!(err.contains(needle), "{bad:?}: {err}");
    }
}

#[test]
fn replies_round_trip_through_json() {
    for reply in [
        Reply::Ok {
            kind: "created".into(),
            id: Some("1".into()),
            view: None,
        },
        Reply::Error {
            code: "invalid_argument".into(),
            message: "when `x` is not a date".into(),
        },
        // N37：几行文字也是一行回复。
        Reply::Text {
            text: "a\n\n- [ ] b \"c\"\r\n".into(),
        },
    ] {
        assert_eq!(Reply::from_line(&reply.to_line()).unwrap(), reply);
    }
}

/// 应用没运行：CLI 报错退出，不自己打开数据库（不另开写者）。
#[test]
fn without_a_running_app_the_cli_fails_and_touches_no_library() {
    let dir = tempfile::tempdir().unwrap();
    let out = bin()
        .args(["add", "x"])
        .env("ERRAND_DATA_DIR", dir.path())
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(3), "{out:?}");
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(err.contains("not running"), "{err}");
    assert_eq!(
        std::fs::read_dir(dir.path()).unwrap().count(),
        0,
        "no files created"
    );
}

#[test]
fn bad_arguments_exit_with_usage_errors() {
    let out = bin().args(["add"]).output().unwrap();
    assert_eq!(out.status.code(), Some(2));
    assert!(String::from_utf8_lossy(&out.stderr).contains("title"));
}

/// 应用把截止日期前面的文字交给 socket（N37），这里代它给。
const LABEL: &str = "截止日期：";

fn serve(dir: &std::path::Path) -> (std::sync::Arc<std::sync::Mutex<Core>>, server::Server) {
    let core = Core::open_in_memory(ManualClock::new("2026-12-18")).unwrap();
    let core = std::sync::Arc::new(std::sync::Mutex::new(core));
    let handler = core.clone();
    let server = server::Server::start(&server::socket_path(dir), move |url| {
        let core = handler.lock().unwrap();
        Reply::from_result(core.answer_url(url, LABEL))
    })
    .unwrap();
    (core, server)
}

#[test]
fn the_binary_talks_to_a_running_server_and_reports_errors() {
    let dir = tempfile::tempdir().unwrap();
    let (core, server) = serve(dir.path());
    let run = |a: &[&str]| {
        bin()
            .args(a)
            .env("ERRAND_DATA_DIR", dir.path())
            .output()
            .unwrap()
    };

    // 外部添加默认关闭。
    let out = run(&["add", "写周报", "--when", "fri"]);
    assert_eq!(out.status.code(), Some(1));
    assert!(String::from_utf8_lossy(&out.stderr).contains("external_add_disabled"));

    core.lock().unwrap().set_external_add_allowed(true).unwrap();
    let out = run(&["add", "写周报", "--when", "fri 8pm"]);
    assert!(out.status.success(), "{out:?}");
    let id = String::from_utf8_lossy(&out.stdout).trim().to_owned();
    let row = core.lock().unwrap().item(&id).unwrap();
    assert_eq!(row.title, "写周报");
    assert_eq!(row.reminder_time.as_deref(), Some("20:00"));

    let out = run(&["add", "x", "--when", "2月30日"]);
    assert_eq!(out.status.code(), Some(1));
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(
        err.contains("invalid_argument") && err.contains("not a date"),
        "{err}"
    );

    let out = run(&["add", "x", "--json"]);
    let reply: serde_json::Value = serde_json::from_slice(&out.stdout).unwrap();
    assert_eq!(reply["kind"], "created");

    server.stop();
}

#[test]
fn a_second_server_on_the_same_socket_is_refused() {
    let dir = tempfile::tempdir().unwrap();
    let (_core, server) = serve(dir.path());
    let err = server::Server::start(&server::socket_path(dir.path()), |_| Reply::Ok {
        kind: String::new(),
        id: None,
        view: None,
    })
    .unwrap_err();
    assert_eq!(err.kind(), std::io::ErrorKind::AddrInUse);
    server.stop();
    // 停掉后旧的 socket 文件不挡新的应用启动（崩溃留下的文件同理）。
    let (_core, again) = serve(dir.path());
    assert!(client::send(&server::socket_path(dir.path()), "errand://show?view=today").is_ok());
    again.stop();
}

#[test]
fn socket_lives_next_to_the_library() {
    assert_eq!(
        server::socket_path(std::path::Path::new("/x/Errand")),
        PathBuf::from("/x/Errand/errand.sock")
    );
}

/// L2：`errand area rename <领域> <新名字>`、`errand area delete <领域>`，和 URL scheme 同一条路。
#[test]
fn area_commands_become_urls_and_reach_the_app() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert_eq!(
        to_url(&["area", "rename", "工作", "教 英语"]).unwrap(),
        Request::Url(
            "errand://rename-area?area=%E5%B7%A5%E4%BD%9C&title=%E6%95%99%20%E8%8B%B1%E8%AF%AD"
                .into()
        )
    );
    assert_eq!(
        to_url(&["area", "delete", "0193"]).unwrap(),
        Request::Url("errand://delete-area?area=0193".into())
    );
    for bad in [
        vec!["area"],
        vec!["area", "rename", "x"],
        vec!["area", "delete"],
        vec!["area", "delete", "a", "b"],
        vec!["area", "archive", "x"],
    ] {
        assert!(to_url(&bad).is_err(), "{bad:?}");
    }

    let dir = tempfile::tempdir().unwrap();
    let (core, server) = serve(dir.path());
    core.lock().unwrap().set_external_add_allowed(true).unwrap();
    let a = core
        .lock()
        .unwrap()
        .execute(errand_core::Command::CreateArea {
            title: "工作".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let run = |a: &[&str]| {
        bin()
            .args(a)
            .env("ERRAND_DATA_DIR", dir.path())
            .output()
            .unwrap()
    };
    let out = run(&["area", "rename", "工作", "教英语"]);
    assert!(out.status.success(), "{out:?}");
    assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), a);
    assert_eq!(
        core.lock().unwrap().sidebar().unwrap().areas[0].title,
        "教英语"
    );
    let out = run(&["area", "delete", "教英语"]);
    assert!(out.status.success(), "{out:?}");
    assert!(core.lock().unwrap().sidebar().unwrap().areas.is_empty());
    server.stop();
}

/// N6：`errand area move <领域> [--after X] [--before Y]`、`errand project move <项目> [--area A] [--after X] [--before Y]`。
#[test]
fn reorder_commands_become_urls_and_reach_the_app() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert_eq!(
        to_url(&["area", "move", "家", "--before", "工作"]).unwrap(),
        Request::Url("errand://reorder-area?area=%E5%AE%B6&before=%E5%B7%A5%E4%BD%9C".into())
    );
    assert_eq!(
        to_url(&["project", "move", "p1", "--area", "", "--after", "p2"]).unwrap(),
        Request::Url("errand://reorder-project?project=p1&area=&after=p2".into())
    );
    assert_eq!(
        to_url(&["area", "move", "家"]).unwrap(),
        Request::Url("errand://reorder-area?area=%E5%AE%B6".into())
    );
    for bad in [
        vec!["area", "move"],
        vec!["project"],
        vec!["project", "move"],
        vec!["project", "move", "a", "b"],
        vec!["project", "rename", "a"],
        vec!["area", "rename", "a", "b", "--after", "c"],
    ] {
        assert!(to_url(&bad).is_err(), "{bad:?}");
    }

    let dir = tempfile::tempdir().unwrap();
    let (core, server) = serve(dir.path());
    core.lock().unwrap().set_external_add_allowed(true).unwrap();
    let make = |title: &str| {
        core.lock()
            .unwrap()
            .execute(errand_core::Command::CreateArea {
                title: title.into(),
            })
            .unwrap()
            .created_id()
            .unwrap()
    };
    let _work = make("工作");
    let home = make("家");
    let run = |a: &[&str]| {
        bin()
            .args(a)
            .env("ERRAND_DATA_DIR", dir.path())
            .output()
            .unwrap()
    };
    let out = run(&["area", "move", "家", "--before", "工作"]);
    assert!(out.status.success(), "{out:?}");
    assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), home);
    assert_eq!(core.lock().unwrap().sidebar().unwrap().areas[0].title, "家");
    server.stop();
}

/// N12：`errand todo convert <id>` 把任务转换为项目（`errand://convert-todo?id=…`），打印这个 ID。
#[test]
fn todo_convert_becomes_a_url_and_reaches_the_app() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert_eq!(
        to_url(&["todo", "convert", "t1"]).unwrap(),
        Request::Url("errand://convert-todo?id=t1".into())
    );
    for bad in [
        vec!["todo"],
        vec!["todo", "convert"],
        vec!["todo", "convert", "a", "b"],
        vec!["todo", "rename", "a"],
        vec!["todo", "convert", "a", "--area", "b"],
    ] {
        assert!(to_url(&bad).is_err(), "{bad:?}");
    }

    let dir = tempfile::tempdir().unwrap();
    let (core, server) = serve(dir.path());
    core.lock().unwrap().set_external_add_allowed(true).unwrap();
    let t = core
        .lock()
        .unwrap()
        .execute(errand_core::Command::CreateTodo {
            title: "换护照".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let out = bin()
        .args(["todo", "convert", &t])
        .env("ERRAND_DATA_DIR", dir.path())
        .output()
        .unwrap();
    assert!(out.status.success(), "{out:?}");
    assert_eq!(String::from_utf8_lossy(&out.stdout).trim(), t);
    assert_eq!(
        core.lock().unwrap().item(&t).unwrap().kind,
        ItemKind::Project
    );
    server.stop();
}

/// N2：`errand windows` 读应用存下的窗口布局（只读，经同一个 socket）；`--json` 给全部字段。
#[test]
fn windows_prints_the_saved_window_layout() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert_eq!(
        to_url(&["windows"]).unwrap(),
        Request::Url("errand://windows".into())
    );
    assert!(to_url(&["windows", "x"]).is_err());

    let dir = tempfile::tempdir().unwrap();
    let (core, server) = serve(dir.path());
    let window = |view: &str, slim: bool| errand_core::WindowState {
        view: view.into(),
        x: 10.0,
        y: 20.0,
        width: 900.0,
        height: 600.0,
        screen: None,
        sidebar_hidden: slim,
        sidebar_width: 220.0,
    };
    let layout = vec![window("inbox", false), window("logbook", true)];
    core.lock().unwrap().save_window_layout(&layout).unwrap();
    let run = |a: &[&str]| {
        bin()
            .args(a)
            .env("ERRAND_DATA_DIR", dir.path())
            .output()
            .unwrap()
    };
    let out = run(&["windows"]);
    assert!(out.status.success(), "{out:?}");
    assert_eq!(
        String::from_utf8_lossy(&out.stdout),
        "0\tinbox\t10 20 900x600\n1\tlogbook\t10 20 900x600\tslim\n"
    );
    let out = run(&["windows", "--json"]);
    let reply = Reply::from_line(String::from_utf8_lossy(&out.stdout).trim()).unwrap();
    assert_eq!(reply, Reply::Windows { windows: layout });
    server.stop();
}

/// N37：`errand copy <text|json|link> <列表名>`、`--id <ID>`，和界面里的「拷贝为」同一段文字，写到标准输出，不多一个字节。
#[test]
fn copy_prints_what_the_app_would_put_on_the_clipboard() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    for (args, url) in [
        (vec!["copy", "text", "--id", "t1"], "as=text&id=t1"),
        (vec!["copy", "json", "--id=t1"], "as=json&id=t1"),
        (vec!["copy", "link", "today"], "as=link&id=today"),
        (vec!["copy", "json", "a b", "--json"], "as=json&id=a%20b"),
    ] {
        let url = Request::Url(format!("errand://copy?{url}"));
        assert_eq!(to_url(&args).unwrap(), url, "{args:?}");
    }
    for (bad, needle) in [
        (vec!["copy"], "text, json or link"),
        (vec!["copy", "html", "today"], "text, json or link"),
        (vec!["copy", "text"], "--id"),
        (vec!["copy", "text", "today", "--id", "t1"], "--id"),
        (vec!["copy", "text", "today", "inbox"], "--id"),
        (vec!["copy", "text", "today", "--when", "fri"], "--when"),
    ] {
        let err = to_url(&bad).unwrap_err();
        assert!(err.contains(needle), "{bad:?}: {err}");
    }
    assert!(args::USAGE.contains("errand copy <text|json|link>"));

    let dir = tempfile::tempdir().unwrap();
    let (core, server) = serve(dir.path());
    let ids: Vec<String> = ["交报告", "买面包"]
        .iter()
        .map(|title| {
            let core = core.lock().unwrap();
            let id = core
                .execute(errand_core::Command::Create(errand_core::NewTodo {
                    title: title.to_string(),
                    notes: "第一行\n第二行".into(),
                    target: errand_core::CreateTarget::Today,
                    ..Default::default()
                }))
                .unwrap()
                .created_id()
                .unwrap();
            core.execute(errand_core::Command::SetDeadline {
                ids: vec![id.clone()],
                deadline: "2026-12-25".into(),
            })
            .unwrap();
            id
        })
        .collect();
    let run = |a: &[&str]| {
        let out = bin()
            .args(a)
            .env("ERRAND_DATA_DIR", dir.path())
            .output()
            .unwrap();
        assert!(out.stderr.is_empty() || !out.status.success(), "{out:?}");
        (
            out.status.code(),
            String::from_utf8(out.stdout).unwrap(),
            String::from_utf8(out.stderr).unwrap(),
        )
    };
    let shown: Vec<String> = {
        let core = core.lock().unwrap();
        let today = errand_core::ViewKey::System(errand_core::View::Today);
        core.view(&today)
            .unwrap()
            .rows()
            .map(|r| r.id.clone())
            .collect()
    };
    let (text, json) = {
        let core = core.lock().unwrap();
        (
            core.copy_as_text(&shown, LABEL).unwrap(),
            core.copy_as_json(&shown).unwrap(),
        )
    };
    assert_eq!(run(&["copy", "text", "today"]), (Some(0), text, "".into()));
    assert_eq!(run(&["copy", "json", "today"]), (Some(0), json, "".into()));
    let one = "交报告\n第一行\n第二行\n截止日期：2026-12-25".to_owned();
    assert_eq!(
        run(&["copy", "text", "--id", &ids[0]]),
        (Some(0), one.clone(), "".into())
    );
    assert_eq!(
        run(&["copy", "link", "--id", &ids[0]]).1,
        format!("errand://show?id={}", ids[0])
    );
    assert_eq!(
        run(&["copy", "text", "inbox"]),
        (Some(0), "".into(), "".into()),
        "an empty list is not an error"
    );
    let reply = run(&["copy", "text", "--id", &ids[0], "--json"]).1;
    let reply: serde_json::Value = serde_json::from_str(&reply).unwrap();
    assert_eq!(
        reply,
        serde_json::json!({ "ok": true, "kind": "text", "text": one })
    );
    // 写不进去要说（这里是文件大小的上限，磁盘满了也一样）：不能当成拷贝好了。
    let out = Command::new("sh")
        .args([
            "-c",
            "trap '' XFSZ; ulimit -f 0; exec \"$0\" copy text today > \"$1\"",
        ])
        .arg(env!("CARGO_BIN_EXE_errand"))
        .arg(dir.path().join("out"))
        .env("ERRAND_DATA_DIR", dir.path())
        .output()
        .unwrap();
    assert_eq!(out.status.code(), Some(1), "{out:?}");
    let err = String::from_utf8_lossy(&out.stderr);
    assert!(err.contains("cannot write"), "{err}");
    let (status, out, err) = run(&["copy", "text", "--id", "nope"]);
    assert_eq!((status, out.as_str()), (Some(1), ""));
    assert!(err.contains("not_found"), "{err}");
    server.stop();
}
