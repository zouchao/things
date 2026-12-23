//! `daybook` 命令行（design.md §9.1、T25）。

use std::path::PathBuf;
use std::process::Command;

use daybook_cli::{args, client, server, Reply, Request};
use daybook_core::{Core, ManualClock};

fn bin() -> Command {
    Command::new(env!("CARGO_BIN_EXE_daybook"))
}

#[test]
fn add_arguments_become_the_same_url_the_scheme_uses() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert_eq!(
        to_url(&["add", "写周报", "--when", "fri", "--list", "工作"]).unwrap(),
        Request::Url(
            "daybook://add?title=%E5%86%99%E5%91%A8%E6%8A%A5&when=fri&list=%E5%B7%A5%E4%BD%9C"
                .into()
        )
    );
    assert_eq!(
        to_url(&["add", "--deadline=2027-01-08", "a b", "--notes", "n"]).unwrap(),
        Request::Url("daybook://add?title=a%20b&deadline=2027-01-08&notes=n".into())
    );
    assert_eq!(
        to_url(&["show", "today"]).unwrap(),
        Request::Url("daybook://show?view=today".into())
    );
    assert_eq!(
        to_url(&["show", "all_projects"]).unwrap(),
        Request::Url("daybook://show?view=all_projects".into())
    );
    assert_eq!(
        to_url(&["show", "--id", "0193"]).unwrap(),
        Request::Url("daybook://show?id=0193".into())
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
        .env("DAYBOOK_DATA_DIR", dir.path())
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

fn serve(dir: &std::path::Path) -> (std::sync::Arc<std::sync::Mutex<Core>>, server::Server) {
    let core = Core::open_in_memory(ManualClock::new("2026-12-18")).unwrap();
    let core = std::sync::Arc::new(std::sync::Mutex::new(core));
    let handler = core.clone();
    let server = server::Server::start(&server::socket_path(dir), move |url| {
        let core = handler.lock().unwrap();
        Reply::from_result(core.open_url(url))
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
            .env("DAYBOOK_DATA_DIR", dir.path())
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
    assert!(client::send(
        &server::socket_path(dir.path()),
        "daybook://show?view=today"
    )
    .is_ok());
    again.stop();
}

#[test]
fn socket_lives_next_to_the_library() {
    assert_eq!(
        server::socket_path(std::path::Path::new("/x/Daybook")),
        PathBuf::from("/x/Daybook/daybook.sock")
    );
}

/// L2：`daybook area rename <领域> <新名字>`、`daybook area delete <领域>`，和 URL scheme 同一条路。
#[test]
fn area_commands_become_urls_and_reach_the_app() {
    let to_url = |a: &[&str]| args::parse(&a.iter().map(|s| s.to_string()).collect::<Vec<_>>());
    assert_eq!(
        to_url(&["area", "rename", "工作", "教 英语"]).unwrap(),
        Request::Url(
            "daybook://rename-area?area=%E5%B7%A5%E4%BD%9C&title=%E6%95%99%20%E8%8B%B1%E8%AF%AD"
                .into()
        )
    );
    assert_eq!(
        to_url(&["area", "delete", "0193"]).unwrap(),
        Request::Url("daybook://delete-area?area=0193".into())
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
        .execute(daybook_core::Command::CreateArea {
            title: "工作".into(),
        })
        .unwrap()
        .created_id()
        .unwrap();
    let run = |a: &[&str]| {
        bin()
            .args(a)
            .env("DAYBOOK_DATA_DIR", dir.path())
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
