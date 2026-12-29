//! N61 最小验证（临时）：`uniffi::Enum` 与 `ToCommand` 消费同一份 token，`#[to_command(...)]`
//! 这个 helper 属性会不会被 uniffi 拒绝？先拿 5 个变体（五类转换各一）验一遍，再铺满 72 个。
//! 铺开之后这个文件就删掉——真正的守卫在 `to_command_tests.rs`。

use super::*;
use errand_ffi_macros::ToCommand;

#[derive(Debug, Clone, PartialEq, uniffi::Enum, ToCommand)]
pub enum FfiProbeCommand {
    #[to_command(wrap = NewTodo)]
    Create {
        title: String,
        notes: String,
        #[to_command(into)]
        target: FfiCreateTarget,
        after: Option<String>,
    },
    Reorder {
        ids: Vec<String>,
        #[to_command(try_call = order_list)]
        list: FfiOrderList,
        after: Option<String>,
        before: Option<String>,
    },
    SetRepeat {
        id: String,
        #[to_command(call = repeat_spec)]
        spec: FfiRepeatSpec,
    },
    Restore {
        ids: Vec<String>,
        #[to_command(option_into)]
        to: Option<FfiListTarget>,
    },
    LogCompleted,
}

#[test]
fn probe_matches_the_handwritten_match() {
    let probes = vec![
        (
            FfiProbeCommand::Create {
                title: "t".into(),
                notes: "n".into(),
                target: FfiCreateTarget::Heading { id: "h".into() },
                after: Some("a".into()),
            },
            FfiCommand::Create {
                title: "t".into(),
                notes: "n".into(),
                target: FfiCreateTarget::Heading { id: "h".into() },
                after: Some("a".into()),
            },
        ),
        (
            FfiProbeCommand::Reorder {
                ids: vec!["i1".into()],
                list: FfiOrderList::AnytimeGroup {
                    group: Some(FfiListKey::Project { id: "p".into() }),
                },
                after: None,
                before: None,
            },
            FfiCommand::Reorder {
                ids: vec!["i1".into()],
                list: FfiOrderList::AnytimeGroup {
                    group: Some(FfiListKey::Project { id: "p".into() }),
                },
                after: None,
                before: None,
            },
        ),
        (
            FfiProbeCommand::SetRepeat {
                id: "x".into(),
                spec: FfiRepeatSpec {
                    mode: FfiRepeatMode::AfterCompletion,
                    rrule: "FREQ=MONTHLY".into(),
                    anchor: None,
                    lead_days: Some(2),
                    reminder_time: Some("09:00".into()),
                },
            },
            FfiCommand::SetRepeat {
                id: "x".into(),
                spec: FfiRepeatSpec {
                    mode: FfiRepeatMode::AfterCompletion,
                    rrule: "FREQ=MONTHLY".into(),
                    anchor: None,
                    lead_days: Some(2),
                    reminder_time: Some("09:00".into()),
                },
            },
        ),
        (
            FfiProbeCommand::Restore {
                ids: vec!["i1".into()],
                to: Some(FfiListTarget::Area { id: "ar".into() }),
            },
            FfiCommand::Restore {
                ids: vec!["i1".into()],
                to: Some(FfiListTarget::Area { id: "ar".into() }),
            },
        ),
        (FfiProbeCommand::LogCompleted, FfiCommand::LogCompleted),
    ];
    for (probe, real) in probes {
        assert_eq!(
            to_command(probe.clone()).unwrap(),
            super::to_command(real.clone()).unwrap(),
            "{probe:?}"
        );
    }
    // try_call 的 `?` 真的往外传错误。
    let err = to_command(FfiProbeCommand::Reorder {
        ids: vec!["i1".into()],
        list: FfiOrderList::AnytimeGroup {
            group: Some(FfiListKey::Heading { id: "h".into() }),
        },
        after: None,
        before: None,
    })
    .expect_err("heading is not a group");
    let FfiError::Failed { code, .. } = err;
    assert_eq!(code, "invalid_argument");
}
