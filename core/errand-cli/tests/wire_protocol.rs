//! N58 Stage 3b：`Reply` 收成 payload 变体后，**socket 上的 JSON 一个字节都不变**。
//! CLI 要和正在运行的旧版应用互通，所以这里把类型化之前抓下来的线上写法原样钉住，
//! 再钉住 `from_line` 既有的拒绝契约：解析不了、或 kind 不认识、或该带的字段没带 → `None`
//! （`client::send` 把它变成 `InvalidData`，和以前一样）。

use errand_cli::Reply;

/// 类型化之前 `Reply::to_line()` 的实际输出（2026-12-30 在 60e33a7 上抓的）。
const CREATED: &str = r#"{"id":"i1","kind":"created","ok":true,"view":null}"#;
const SHOW_ITEM: &str = r#"{"id":"i2","kind":"show_item","ok":true,"view":null}"#;
const SHOW_VIEW: &str = r#"{"id":null,"kind":"show_view","ok":true,"view":"today"}"#;
const CHANGED: &str = r#"{"id":"i3","kind":"changed","ok":true,"view":null}"#;
const WINDOWS: &str = r#"{"kind":"windows","ok":true,"windows":[]}"#;
const TEXT: &str = r#"{"kind":"text","ok":true,"text":"hello"}"#;
const ERROR: &str = r#"{"code":"not_found","message":"nope","ok":false}"#;

fn samples() -> Vec<(Reply, &'static str)> {
    vec![
        (Reply::Created { id: "i1".into() }, CREATED),
        (Reply::ShowItem { id: "i2".into() }, SHOW_ITEM),
        (
            Reply::ShowView {
                view: "today".into(),
            },
            SHOW_VIEW,
        ),
        (Reply::Changed { id: "i3".into() }, CHANGED),
        (Reply::Windows { windows: vec![] }, WINDOWS),
        (
            Reply::Text {
                text: "hello".into(),
            },
            TEXT,
        ),
        (
            Reply::Error {
                code: "not_found".into(),
                message: "nope".into(),
            },
            ERROR,
        ),
    ]
}

#[test]
fn every_reply_writes_the_same_bytes_as_before() {
    for (reply, wire) in samples() {
        assert_eq!(reply.to_line(), wire, "{reply:?}");
    }
}

#[test]
fn every_reply_round_trips_through_the_wire() {
    for (reply, wire) in samples() {
        assert_eq!(Reply::from_line(wire), Some(reply.clone()), "{wire}");
        assert_eq!(Reply::from_line(&reply.to_line()), Some(reply), "{wire}");
    }
}

/// 旧版应用发来的扁平回复（同样的字节）解析成新的变体：协议没破。
#[test]
fn the_old_flat_reply_still_parses() {
    assert_eq!(
        Reply::from_line(CREATED),
        Some(Reply::Created { id: "i1".into() })
    );
    assert_eq!(
        Reply::from_line(SHOW_VIEW),
        Some(Reply::ShowView {
            view: "today".into()
        })
    );
    // 字段顺序不影响解析。
    assert_eq!(
        Reply::from_line(r#"{"ok":true,"kind":"changed","view":null,"id":"i3"}"#),
        Some(Reply::Changed { id: "i3".into() })
    );
}

#[test]
fn an_unknown_kind_is_refused() {
    assert_eq!(
        Reply::from_line(r#"{"ok":true,"kind":"teleport","id":"x"}"#),
        None
    );
    assert_eq!(Reply::from_line(r#"{"ok":true,"id":"x"}"#), None);
}

/// 「created 却没有 id」这种非法态在类型里写不出来，线上收到也照旧拒绝。
#[test]
fn a_payload_reply_missing_its_field_is_refused() {
    for line in [
        r#"{"ok":true,"kind":"created","id":null,"view":null}"#,
        r#"{"ok":true,"kind":"show_item"}"#,
        r#"{"ok":true,"kind":"show_view","id":"x"}"#,
        r#"{"ok":true,"kind":"changed","view":"today"}"#,
    ] {
        assert_eq!(Reply::from_line(line), None, "{line}");
    }
}

#[test]
fn malformed_lines_are_refused() {
    for line in ["", "not json", "{}", r#"{"ok":false}"#] {
        assert_eq!(Reply::from_line(line), None, "{line}");
    }
}
