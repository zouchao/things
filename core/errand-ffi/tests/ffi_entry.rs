//! C2 导出：自然语言创建、Jump Start 文本、多行粘贴、日期预览、`errand://` 与 CLI 的本地 socket。
//! 只验证类型转换；业务规则在 errand-core/tests/quick_entry.rs 和 nlp_date.rs。

use std::sync::{Arc, Mutex};

use errand_ffi::{
    ChangeListener, ErrandCore, FfiCandidateMode, FfiChange, FfiCommand, FfiCreateTarget, FfiError,
    FfiStartBucket, FfiUrlOutcome,
};

fn core() -> Arc<ErrandCore> {
    ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap()
}

fn code(err: FfiError) -> String {
    let FfiError::Failed { code, .. } = err;
    code
}

fn create(core: &ErrandCore, title: &str) -> String {
    let command = FfiCommand::Create {
        title: title.into(),
        notes: String::new(),
        target: FfiCreateTarget::Inbox,
        after: None,
    };
    core.execute(command, vec![]).unwrap().created_id.unwrap()
}

struct Recorder(Mutex<Vec<FfiChange>>);

impl ChangeListener for Recorder {
    fn on_change(&self, change: FfiChange) {
        self.0.lock().unwrap().push(change);
    }
}

#[test]
fn quick_entry_creates_with_the_parsed_date() {
    let core = core();
    let out = core
        .execute(
            FfiCommand::QuickEntry {
                title: "写周报 fri 8pm".into(),
                notes: String::new(),
                when: None,
                deadline: None,
                list: None,
                parse_title: true,
                ignored: vec![],
                tags: vec![],
                new_tags: vec![],
                checklist: vec![],
            },
            vec![],
        )
        .unwrap();
    let row = core.item(out.created_id.unwrap()).unwrap();
    assert_eq!(row.title, "写周报");
    assert_eq!(row.start_bucket, FfiStartBucket::Dated);
    assert_eq!(row.start_date.as_deref(), Some("2026-12-25"));
    assert_eq!(row.reminder_time.as_deref(), Some("20:00"));
    assert_eq!(core.history().undo_label.as_deref(), Some("todo.create"));
}

/// N19：快速添加面板的全部字段（When 带提醒、新标签、清单、截止日）一个命令、一次撤销。
#[test]
fn quick_entry_takes_checklist_and_new_tags() {
    let core = core();
    let out = core
        .execute(
            FfiCommand::QuickEntry {
                title: "买礼物".into(),
                notes: "n".into(),
                when: Some("tomorrow 9am".into()),
                deadline: Some("2026-12-31".into()),
                list: None,
                parse_title: true,
                ignored: vec![],
                tags: vec![],
                new_tags: vec!["节日".into()],
                checklist: vec!["选卡片".into(), "包装".into()],
            },
            vec![],
        )
        .unwrap();
    let id = out.created_id.unwrap();
    let row = core.item(id.clone()).unwrap();
    assert_eq!(row.start_date.as_deref(), Some("2026-12-19"));
    assert_eq!(row.reminder_time.as_deref(), Some("09:00"));
    assert_eq!(row.deadline.as_deref(), Some("2026-12-31"));
    assert_eq!(row.tag_ids.len(), 1);
    let titles: Vec<String> = core
        .checklist(id.clone())
        .unwrap()
        .into_iter()
        .map(|c| c.title)
        .collect();
    assert_eq!(titles, ["选卡片", "包装"]);
    core.execute(FfiCommand::Undo, vec![]).unwrap();
    assert!(core.item(id).is_err());
    assert!(core.tags().unwrap().is_empty());
}

#[test]
fn jump_start_and_paste_are_single_commands() {
    let core = core();
    let out = core
        .execute(
            FfiCommand::CreateTodos {
                text: "- a\n- b".into(),
                target: FfiCreateTarget::Today,
                after: None,
            },
            vec![],
        )
        .unwrap();
    assert_eq!(out.change.ids.len(), 2);
    let ids = out.change.ids.clone();
    core.execute(
        FfiCommand::JumpStart {
            ids: ids.clone(),
            text: "tom".into(),
        },
        vec![],
    )
    .unwrap();
    for id in &ids {
        assert_eq!(
            core.item(id.clone()).unwrap().start_date.as_deref(),
            Some("2026-12-19")
        );
    }
    assert_eq!(
        core.history().undo_label.as_deref(),
        Some("when.jump_start")
    );
    let err = core
        .execute(
            FfiCommand::JumpStart {
                ids,
                text: "banana".into(),
            },
            vec![],
        )
        .unwrap_err();
    assert_eq!(code(err), "invalid_argument");
    assert_eq!(
        errand_ffi::command_id(FfiCommand::CreateTodos {
            text: String::new(),
            target: FfiCreateTarget::Inbox,
            after: None
        })
        .unwrap(),
        "edit.paste"
    );
}

/// 范围按 UTF-16 计（Swift 的 NSString、C# 的 string 都按 UTF-16 下标）。
#[test]
fn parse_date_reports_utf16_ranges() {
    let core = core();
    let p = core
        .parse_date("买牛奶 明天 下午3点".into(), vec![])
        .unwrap();
    assert_eq!(p.title, "买牛奶");
    assert_eq!(
        p.when,
        Some(errand_ffi::FfiParsedWhen::On {
            date: "2026-12-19".into()
        })
    );
    assert_eq!(p.reminder_time.as_deref(), Some("15:00"));
    let spans: Vec<(u32, u32, &str)> = p
        .spans
        .iter()
        .map(|s| (s.start, s.end, s.text.as_str()))
        .collect();
    assert_eq!(spans, [(4, 6, "明天"), (7, 11, "下午3点")]);

    let p = core.parse_date("2月30日交报告".into(), vec![]).unwrap();
    assert_eq!(p.when, None);
    assert_eq!(p.rejected.len(), 1);
    assert_eq!((p.rejected[0].start, p.rejected[0].end), (0, 5));

    let p = core.parse_date("tom".into(), vec!["tom".into()]).unwrap();
    assert_eq!((p.when, p.title.as_str()), (None, "tom"));
    let p = core.parse_date("tonight".into(), vec![]).unwrap();
    assert_eq!(p.when, Some(errand_ffi::FfiParsedWhen::Evening));
}

#[test]
fn open_url_respects_the_setting_and_notifies() {
    let core = core();
    let rec = Arc::new(Recorder(Mutex::new(vec![])));
    core.subscribe(rec.clone());
    assert!(!core.external_add_allowed().unwrap());
    let err = core.open_url("errand://add?title=x".into()).unwrap_err();
    assert_eq!(code(err), "external_add_disabled");
    assert!(rec.0.lock().unwrap().is_empty());

    core.set_external_add_allowed(true).unwrap();
    let out = core
        .open_url("errand://add?title=x&when=today".into())
        .unwrap();
    let FfiUrlOutcome::Created { id } = out else {
        panic!("{out:?}")
    };
    assert_eq!(rec.0.lock().unwrap().len(), 1);
    assert_eq!(
        core.item(id.clone()).unwrap().start_date.as_deref(),
        Some("2026-12-18")
    );

    let out = core.open_url(format!("errand://show?id={id}")).unwrap();
    assert_eq!(out, FfiUrlOutcome::ShowItem { id });
    let out = core.open_url("errand://show?view=upcoming".into()).unwrap();
    assert_eq!(
        out,
        FfiUrlOutcome::ShowView {
            view: "upcoming".into()
        }
    );
    assert_eq!(
        code(core.open_url("errand://nope".into()).unwrap_err()),
        "invalid_argument"
    );
    assert!(errand_ffi::error_codes().contains(&"external_add_disabled".to_owned()));
}

/// 应用持有 socket，CLI 只是客户端：经 socket 的新建和应用内的一样会通知界面。
#[test]
fn ipc_server_forwards_cli_requests_to_the_open_core() {
    let core = core();
    core.set_external_add_allowed(true).unwrap();
    let rec = Arc::new(Recorder(Mutex::new(vec![])));
    core.subscribe(rec.clone());
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("d.sock");
    let server = core
        .clone()
        .start_ipc(socket.to_string_lossy().into_owned(), "截止日期：".into())
        .unwrap();
    let reply = errand_cli::client::send(&socket, "errand://add?title=%E5%86%99&when=tom").unwrap();
    let errand_cli::Reply::Created { id } = reply else {
        panic!("{reply:?}")
    };
    assert_eq!(
        core.item(id).unwrap().start_date.as_deref(),
        Some("2026-12-19")
    );
    assert_eq!(rec.0.lock().unwrap().len(), 1);

    // 已经有一个应用在服务这个 socket：第二个不能再接管（不另开写者）。
    let err = core
        .clone()
        .start_ipc(socket.to_string_lossy().into_owned(), "截止日期：".into())
        .unwrap_err();
    assert_eq!(code(err), "already_running");

    server.stop();
    assert!(errand_cli::client::send(&socket, "errand://show?view=today").is_err());
}

struct Shown(Mutex<Vec<errand_ffi::FfiUrlOutcome>>);

impl errand_ffi::IpcObserver for Shown {
    fn on_outcome(&self, outcome: errand_ffi::FfiUrlOutcome) {
        self.0.lock().unwrap().push(outcome);
    }
}

/// C5：第二个实例（或 `errand show`）经 socket 请求显示时，正在运行的应用收到结果，
/// 由界面层激活并显示主窗口。`send_ipc` 是同一个客户端，应用的第二个实例用它，不必在 Swift 里重写协议。
#[test]
fn observed_ipc_server_reports_outcomes_and_send_ipc_talks_to_it() {
    let core = core();
    let shown = Arc::new(Shown(Mutex::new(vec![])));
    let dir = tempfile::tempdir().unwrap();
    let socket = dir.path().join("d.sock").to_string_lossy().into_owned();
    let server = core
        .clone()
        .start_ipc_observed(socket.clone(), shown.clone(), "截止日期：".into())
        .unwrap();

    let outcome = errand_ffi::send_ipc(socket.clone(), "errand://show?view=today".into()).unwrap();
    assert_eq!(
        outcome,
        FfiUrlOutcome::ShowView {
            view: "today".into()
        }
    );
    assert_eq!(shown.0.lock().unwrap().clone(), vec![outcome]);

    // N37：`errand copy` 的文字，截止日期前面是应用给的字；界面收到的种类它不认得，不会跳出来。
    let a = create(&core, "交报告");
    core.execute(
        FfiCommand::SetDeadline {
            ids: vec![a.clone()],
            deadline: "2026-12-25".into(),
        },
        vec![],
    )
    .unwrap();
    let copy = format!("errand://copy?as=text&id={a}");
    let reply = errand_cli::client::send(std::path::Path::new(&socket), &copy).unwrap();
    let text = "交报告\n截止日期：2026-12-25".to_owned();
    assert_eq!(reply, errand_cli::Reply::Text { text });
    assert_eq!(
        errand_ffi::send_ipc(socket.clone(), copy).unwrap(),
        FfiUrlOutcome::Text
    );
    assert!(shown
        .0
        .lock()
        .unwrap()
        .drain(1..)
        .all(|o| o == FfiUrlOutcome::Text));

    // 应用拒绝的请求照常报错，不通知界面。
    let err = errand_ffi::send_ipc(socket.clone(), "errand://add?title=x".into()).unwrap_err();
    assert_eq!(code(err), "external_add_disabled");
    assert_eq!(shown.0.lock().unwrap().len(), 1);

    server.stop();
    // 没有应用在服务：连接失败是 not_running，第二个实例据此决定重试或放弃。
    let err = errand_ffi::send_ipc(socket, "errand://show?view=today".into()).unwrap_err();
    assert_eq!(code(err), "not_running");
}

/// I3：When / 截止日输入框的候选，只验证类型转换。
#[test]
fn date_candidates_cross_the_ffi() {
    let core = core();
    let list = core
        .parse_date_candidates("10w".into(), FfiCandidateMode::When, false)
        .unwrap();
    assert_eq!(
        list[0].when,
        errand_ffi::FfiParsedWhen::On {
            date: "2027-02-26".into()
        }
    );
    assert_eq!(
        list[0].label,
        errand_ffi::FfiCandidateLabel::Offset {
            count: 10,
            unit: errand_ffi::FfiOffsetUnit::Week
        }
    );
    let list = core
        .parse_date_candidates("tues 8am".into(), FfiCandidateMode::Deadline, false)
        .unwrap();
    assert_eq!(list[0].time, None);
    assert!(list[0].time_ignored);
    let list = core
        .parse_date_candidates("10-3".into(), FfiCandidateMode::When, true)
        .unwrap();
    assert_eq!(
        list[0].when,
        errand_ffi::FfiParsedWhen::On {
            date: "2027-03-10".into()
        }
    );
    // 「later」这种不存在的模式现在写不出来（FfiCandidateMode 只有 When 和 Deadline）；
    // 两个模式的区别见 ffi_typed_params。
}
