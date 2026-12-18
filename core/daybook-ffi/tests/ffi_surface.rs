//! FFI 外观的行为测试：从绑定层的视角跑 A0 样例。
//! Swift / C# 看到的就是这里的类型和方法。

use std::sync::{Arc, Mutex};

use daybook_ffi::{ChangeListener, DaybookCore, FfiChange, FfiError};

struct Recorder(Mutex<Vec<FfiChange>>);

impl ChangeListener for Recorder {
    fn on_change(&self, change: FfiChange) {
        self.0.lock().unwrap().push(change);
    }
}

#[test]
fn ffi_runs_create_complete_and_calls_back() {
    let core = DaybookCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap();
    let recorder = Arc::new(Recorder(Mutex::new(vec![])));
    core.subscribe(recorder.clone());

    let id = core.create_todo("买猫粮".into()).unwrap();
    core.complete(vec![id.clone()]).unwrap();

    let rows = core.query("inbox".into()).unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].status, "completed");
    assert_eq!(rows[0].closed_day.as_deref(), Some("2026-12-18"));

    let changes = recorder.0.lock().unwrap();
    assert_eq!(
        changes.iter().map(|c| c.revision).collect::<Vec<_>>(),
        vec![1, 2]
    );
    assert_eq!(changes[1].ids, vec![id]);
    assert_eq!(changes[1].views, vec!["inbox".to_string()]);
}

#[test]
fn ffi_errors_carry_code_and_retryable() {
    let core = DaybookCore::open_in_memory("2026-12-18".into(), "09:00".into()).unwrap();

    match core.complete(vec!["missing".into()]) {
        Err(FfiError::Failed {
            code, retryable, ..
        }) => {
            assert_eq!(code, "not_found");
            assert!(!retryable);
        }
        other => panic!("expected not_found, got {other:?}"),
    }
    assert!(
        matches!(core.query("nope".into()), Err(FfiError::Failed { ref code, .. }) if code == "invalid_argument")
    );
}
