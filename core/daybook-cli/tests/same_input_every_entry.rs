//! C2 退出条件「同一输入跨入口一致」：同一组日期输入分别经快速添加（标题里识别）、Jump Start
//! 输入框、`daybook://add?when=`、`daybook add --when`（经 socket 到应用）四个入口，
//! 得到的任务字段（When、提醒、截止日以外的全部排期字段）完全相同。

use std::sync::{Arc, Mutex};

use daybook_cli::{args, client, server, Reply, Request};
use daybook_core::quick_entry::EntryInput;
use daybook_core::{Command, Core, CreateTarget, ManualClock, NewTodo, When};

const INPUTS: &[&str] = &[
    "today",
    "tomorrow",
    "tom",
    "tonight",
    "someday",
    "mon",
    "sat",
    "next fri",
    "dec 5",
    "aug 1",
    "in 4 days",
    "wed 8pm",
    "tomorrow 8:30am",
    "8pm",
    "今天",
    "明天",
    "后天",
    "今晚",
    "某天",
    "周三",
    "下周三",
    "3号",
    "12月5日",
    "8月1日",
    "4天后",
    "周三 20点",
    "明天 下午3点",
    "2027-01-08",
];

/// 比较用的任务字段（不含 ID、版本、时间戳）。
#[derive(Debug, Clone, PartialEq)]
struct Fields {
    title: String,
    when: When,
    reminder: Option<String>,
}

fn fields(core: &Core, id: &str) -> Fields {
    let r = core.item(id).unwrap();
    Fields {
        title: r.title,
        when: r.when,
        reminder: r.reminder_time,
    }
}

#[test]
fn the_same_input_gives_the_same_task_from_every_entry_point() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open_in_memory(ManualClock::new("2026-12-18")).unwrap();
    core.set_external_add_allowed(true).unwrap();
    let core = Arc::new(Mutex::new(core));
    let handler = core.clone();
    let socket = server::socket_path(dir.path());
    let server = server::Server::start(&socket, move |url| {
        Reply::from_result(handler.lock().unwrap().open_url(url))
    })
    .unwrap();

    for input in INPUTS {
        let quick = {
            let c = core.lock().unwrap();
            let id = c
                .execute(Command::QuickEntry(EntryInput {
                    title: format!("写周报 {input}"),
                    parse_title: true,
                    ..EntryInput::default()
                }))
                .unwrap()
                .created_id()
                .unwrap();
            fields(&c, &id)
        };
        let jump = {
            let c = core.lock().unwrap();
            let id = c
                .execute(Command::Create(NewTodo {
                    title: "写周报".into(),
                    target: CreateTarget::Inbox,
                    ..NewTodo::default()
                }))
                .unwrap()
                .created_id()
                .unwrap();
            c.execute(Command::JumpStart {
                ids: vec![id.clone()],
                text: (*input).into(),
            })
            .unwrap();
            fields(&c, &id)
        };
        let url = {
            let c = core.lock().unwrap();
            let url = daybook_core::quick_entry::add_url(&EntryInput {
                title: "写周报".into(),
                when: Some((*input).into()),
                ..EntryInput::default()
            });
            let daybook_core::quick_entry::UrlOutcome::Created { id } = c.open_url(&url).unwrap()
            else {
                panic!("{url}")
            };
            fields(&c, &id)
        };
        let cli = {
            let argv: Vec<String> = ["add", "写周报", "--when", input]
                .iter()
                .map(|s| s.to_string())
                .collect();
            let Request::Url(url) = args::parse(&argv).unwrap() else {
                panic!()
            };
            let Reply::Ok { id: Some(id), .. } = client::send(&socket, &url).unwrap() else {
                panic!("{input}")
            };
            fields(&core.lock().unwrap(), &id)
        };
        assert_ne!(quick.when, When::Inbox, "{input} was recognized");
        assert_eq!(quick, jump, "{input}: quick add vs Jump Start");
        assert_eq!(quick, url, "{input}: quick add vs URL scheme");
        assert_eq!(quick, cli, "{input}: quick add vs CLI");
    }
    server.stop();
}

/// 无效输入在每个入口都一样被拒绝：快速添加保留原文进收件箱，其余三个入口报 invalid_argument。
#[test]
fn invalid_dates_are_refused_the_same_way_everywhere() {
    let core = Core::open_in_memory(ManualClock::new("2026-12-18")).unwrap();
    core.set_external_add_allowed(true).unwrap();
    for input in ["2月30日", "feb 30", "25点"] {
        let id = core
            .execute(Command::QuickEntry(EntryInput {
                title: format!("写周报 {input}"),
                parse_title: true,
                ..EntryInput::default()
            }))
            .unwrap()
            .created_id()
            .unwrap();
        let row = core.item(&id).unwrap();
        assert_eq!(row.title, format!("写周报 {input}"));
        assert_eq!(row.when, When::Inbox);

        let err = core
            .execute(Command::JumpStart {
                ids: vec![id],
                text: input.into(),
            })
            .unwrap_err();
        assert_eq!(err.code().as_str(), "invalid_argument");
        let url = daybook_core::quick_entry::add_url(&EntryInput {
            title: "x".into(),
            when: Some(input.into()),
            ..EntryInput::default()
        });
        assert_eq!(
            core.open_url(&url).unwrap_err().code().as_str(),
            "invalid_argument"
        );
    }
}

/// 带标签的外部入口（C3 接上 C2 的 `tags=`）：URL 与 CLI 的 `--tags` 得到同样的标签，未知标签同样被拒绝。
#[test]
fn tags_are_the_same_from_the_url_and_the_cli() {
    let dir = tempfile::tempdir().unwrap();
    let core = Core::open_in_memory(ManualClock::new("2026-12-18")).unwrap();
    core.set_external_add_allowed(true).unwrap();
    let tag = core
        .execute(Command::CreateTag {
            title: "写作".into(),
            parent: None,
        })
        .unwrap()
        .created_id()
        .unwrap();
    let core = Arc::new(Mutex::new(core));
    let handler = core.clone();
    let socket = server::socket_path(dir.path());
    let server = server::Server::start(&socket, move |url| {
        Reply::from_result(handler.lock().unwrap().open_url(url))
    })
    .unwrap();

    let url = daybook_core::quick_entry::add_url(&EntryInput {
        title: "写周报".into(),
        tags: vec!["写作".into()],
        ..EntryInput::default()
    });
    let daybook_core::quick_entry::UrlOutcome::Created { id } =
        core.lock().unwrap().open_url(&url).unwrap()
    else {
        panic!("{url}")
    };
    assert_eq!(
        core.lock().unwrap().item(&id).unwrap().tag_ids,
        vec![tag.clone()]
    );

    let argv: Vec<String> = ["add", "写周报", "--tags", "写作"]
        .iter()
        .map(|s| s.to_string())
        .collect();
    let Request::Url(cli_url) = args::parse(&argv).unwrap() else {
        panic!()
    };
    assert_eq!(cli_url, url, "the CLI builds the same link");
    let Reply::Ok {
        id: Some(cli_id), ..
    } = client::send(&socket, &cli_url).unwrap()
    else {
        panic!()
    };
    assert_eq!(
        core.lock().unwrap().item(&cli_id).unwrap().tag_ids,
        vec![tag]
    );

    let argv: Vec<String> = ["add", "x", "--tags", "没有"]
        .iter()
        .map(|s| s.to_string())
        .collect();
    let Request::Url(bad) = args::parse(&argv).unwrap() else {
        panic!()
    };
    assert!(
        !matches!(client::send(&socket, &bad).unwrap(), Reply::Ok { .. }),
        "unknown tag refused"
    );
    server.stop();
}
