//! FFI 外观的行为测试：从绑定层的视角跑 A0 样例。
//! Swift / C# 看到的就是这里的类型和方法。

use std::sync::{Arc, Mutex};

use errand_ffi::{
    ChangeListener, ErrandCore, FfiChange, FfiError, FfiListKey, FfiStatus, FfiView, FfiViewKey,
};

struct Recorder(Mutex<Vec<FfiChange>>);

impl ChangeListener for Recorder {
    fn on_change(&self, change: FfiChange) {
        self.0.lock().unwrap().push(change);
    }
}

#[test]
fn ffi_runs_create_complete_and_calls_back() {
    let core = ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap();
    let recorder = Arc::new(Recorder(Mutex::new(vec![])));
    core.subscribe(recorder.clone());

    let id = core.create_todo("买猫粮".into()).unwrap();
    core.complete(vec![id.clone()]).unwrap();

    let rows = core.query(FfiView::Inbox).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].status, FfiStatus::Completed);
    assert_eq!(rows[0].closed_day.as_deref(), Some("2026-12-18"));

    let changes = recorder.0.lock().unwrap();
    assert_eq!(
        changes.iter().map(|c| c.revision).collect::<Vec<_>>(),
        vec![1, 2]
    );
    assert_eq!(changes[1].ids, vec![id]);
    assert_eq!(changes[1].views, vec![FfiView::Inbox]);
    assert!(changes[1].derived.is_empty(), "收件箱内的关闭不扇出");
}

#[test]
fn ffi_errors_carry_code_and_retryable() {
    let core = ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap();

    match core.complete(vec!["missing".into()]) {
        Err(FfiError::Failed {
            code, retryable, ..
        }) => {
            assert_eq!(code, "not_found");
            assert!(!retryable);
        }
        other => panic!("expected not_found, got {other:?}"),
    }
    // N60：`query` 收 `FfiView`，「不认识的视图」在类型里写不出来（七个变体见 ffi_typed_view_keys）。
    // 仍然可表示的 invalid_argument：空容器 ID。
    assert!(matches!(
        core.view(FfiViewKey::List { key: FfiListKey::Project { id: String::new() } }),
        Err(FfiError::Failed { ref code, .. }) if code == "invalid_argument"
    ));
}

/// 界面层的监听器出错（Swift / C# 抛异常在 Rust 侧表现为 panic）不能改变命令结果：
/// 命令已经提交，调用方必须拿到成功，否则会重试造成重复创建。其他监听器照常收到通知。
struct Throwing;

impl ChangeListener for Throwing {
    fn on_change(&self, _change: FfiChange) {
        panic!("listener blew up");
    }
}

#[test]
fn a_failing_listener_does_not_fail_the_committed_command() {
    let core = ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap();
    let recorder = Arc::new(Recorder(Mutex::new(vec![])));
    core.subscribe(Arc::new(Throwing));
    core.subscribe(recorder.clone());

    let id = core
        .create_todo("回邮件".into())
        .expect("committed command must report success");

    assert_eq!(core.query(FfiView::Inbox).unwrap()[0].id, id);
    assert_eq!(
        recorder.0.lock().unwrap().len(),
        1,
        "later listeners still hear the change"
    );
}

#[test]
fn unsubscribed_listener_stops_hearing_changes() {
    let core = ErrandCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap();
    let kept = Arc::new(Recorder(Mutex::new(vec![])));
    let dropped = Arc::new(Recorder(Mutex::new(vec![])));
    core.subscribe(kept.clone());
    let token = core.subscribe(dropped.clone());

    core.create_todo("第一条".into()).unwrap();
    assert!(
        core.unsubscribe(token),
        "first unsubscribe removes the listener"
    );
    assert!(!core.unsubscribe(token), "second unsubscribe is a no-op");
    core.create_todo("第二条".into()).unwrap();

    assert_eq!(kept.0.lock().unwrap().len(), 2);
    assert_eq!(dropped.0.lock().unwrap().len(), 1);
}
