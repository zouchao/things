//! 本地传输层的行为（W0）：只用公开 API 的部分两个平台都跑（macOS 是 Unix socket，Windows 是命名管道），
//! `unix` 模块钉住 socket 文件本身。命名管道自己的细节在 `src/transport/windows.rs` 的测试里。

use std::io::ErrorKind;
use std::path::Path;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::sync::{mpsc, Arc};
use std::time::Duration;

use errand_cli::{client, server, Reply};

/// 把请求原样回过来的服务端。
fn echo(socket: &Path) -> server::Server {
    server::Server::start(socket, |url| Reply::Text { text: url.into() }).unwrap()
}

fn text(reply: Reply) -> String {
    match reply {
        Reply::Text { text } => text,
        other => panic!("{other:?}"),
    }
}

/// 在限定时间内做完，卡住就失败，不让整个测试进程挂着。
fn within<T: Send + 'static>(secs: u64, what: &str, f: impl FnOnce() -> T + Send + 'static) -> T {
    let (tx, rx) = mpsc::channel();
    std::thread::spawn(move || {
        let _ = tx.send(f());
    });
    rx.recv_timeout(Duration::from_secs(secs))
        .unwrap_or_else(|e| panic!("{what}: {e}"))
}

#[test]
fn requests_and_replies_arrive_whole_and_trimmed() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    let server = echo(&socket);
    assert_eq!(
        text(client::send(&socket, "  errand://add?title=写  ").unwrap()),
        "errand://add?title=写"
    );
    // 比任何一边的缓冲区都大：两个方向都要分多次读写，一个字节不少。
    let long = "长".repeat(400_000);
    assert_eq!(text(client::send(&socket, &long).unwrap()), long);
    server.stop();
}

/// 服务端逐个处理；同时来的都排队，都拿到自己的回复。
#[test]
fn simultaneous_clients_are_served_one_at_a_time() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    let busy = Arc::new(AtomicUsize::new(0));
    let inside = busy.clone();
    let server = server::Server::start(&socket, move |url| {
        assert_eq!(inside.fetch_add(1, Ordering::SeqCst), 0, "overlapping");
        std::thread::sleep(Duration::from_millis(20));
        inside.fetch_sub(1, Ordering::SeqCst);
        Reply::Text { text: url.into() }
    })
    .unwrap();
    let clients: Vec<_> = (0..16)
        .map(|n| {
            let socket = socket.clone();
            std::thread::spawn(move || {
                let url = format!("errand://show?id={n}");
                assert_eq!(text(client::send(&socket, &url).unwrap()), url);
            })
        })
        .collect();
    for c in clients {
        c.join().unwrap();
    }
    server.stop();
}

/// 每个数据目录各有各的应用，请求不会串到别的目录去。
#[test]
fn two_data_directories_do_not_hear_each_other() {
    let (a, b) = (tempfile::tempdir().unwrap(), tempfile::tempdir().unwrap());
    let serve = |dir: &Path, name: &'static str| {
        server::Server::start(&server::socket_path(dir), move |_| Reply::ShowView {
            view: name.into(),
        })
        .unwrap()
    };
    let (sa, sb) = (serve(a.path(), "a"), serve(b.path(), "b"));
    let ask = |dir: &Path| client::send(&server::socket_path(dir), "errand://show?view=today");
    assert_eq!(ask(a.path()).unwrap(), Reply::ShowView { view: "a".into() });
    assert_eq!(ask(b.path()).unwrap(), Reply::ShowView { view: "b".into() });
    sa.stop();
    assert!(ask(a.path()).is_err(), "a is stopped");
    assert_eq!(ask(b.path()).unwrap(), Reply::ShowView { view: "b".into() });
    sb.stop();
}

/// 第二个应用被拒绝时，第一个不受影响，继续服务。
#[test]
fn a_refused_second_server_leaves_the_first_one_serving() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    let server = echo(&socket);
    for _ in 0..3 {
        let err = server::Server::start(&socket, |_| panic!("never serves")).unwrap_err();
        assert_eq!(err.kind(), ErrorKind::AddrInUse);
        let message = err.to_string();
        assert!(message.contains("already serving"), "{message}");
        assert!(message.contains(&socket.display().to_string()), "{message}");
        assert_eq!(text(client::send(&socket, "x").unwrap()), "x");
    }
    server.stop();
}

/// 停止和丢弃都马上返回，之后连不上，同一个目录可以再起一个。
#[test]
fn stopping_or_dropping_the_server_frees_the_directory() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    for round in 0..4 {
        let server = echo(&socket);
        assert_eq!(text(client::send(&socket, "x").unwrap()), "x");
        within(4, "stop", move || {
            if round % 2 == 0 {
                server.stop()
            } else {
                drop(server)
            }
        });
        let err = client::send(&socket, "x").unwrap_err();
        assert_eq!(err.kind(), ErrorKind::NotFound, "{err}");
    }
}

#[test]
fn a_missing_data_directory_is_an_error_on_both_sides() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(&dir.path().join("nope"));
    assert_eq!(
        client::send(&socket, "x").unwrap_err().kind(),
        ErrorKind::NotFound
    );
    let err = server::Server::start(&socket, |_| panic!("never serves")).unwrap_err();
    assert_eq!(err.kind(), ErrorKind::NotFound, "{err}");
    assert!(!dir.path().join("nope").exists());
}

/// socket 文件：权限、崩溃留下的旧文件、退出时删除。
#[cfg(unix)]
mod unix {
    use super::*;
    use std::io::{Read, Write};
    use std::os::unix::fs::{FileTypeExt, PermissionsExt};
    use std::os::unix::net::{UnixListener, UnixStream};
    use std::time::Instant;

    #[test]
    fn the_socket_file_is_private_and_goes_away_with_the_server() {
        let dir = tempfile::tempdir().unwrap();
        let socket = server::socket_path(dir.path());
        let server = echo(&socket);
        let meta = std::fs::symlink_metadata(&socket).unwrap();
        assert!(meta.file_type().is_socket());
        assert_eq!(meta.permissions().mode() & 0o777, 0o600);
        server.stop();
        assert!(!socket.exists(), "removed on stop");
    }

    #[test]
    fn a_stale_socket_from_a_crash_is_replaced() {
        let dir = tempfile::tempdir().unwrap();
        let socket = server::socket_path(dir.path());
        drop(UnixListener::bind(&socket).unwrap());
        assert!(socket.exists(), "a crash leaves the file behind");
        assert_eq!(
            client::send(&socket, "x").unwrap_err().kind(),
            ErrorKind::ConnectionRefused
        );
        let server = echo(&socket);
        assert_eq!(text(client::send(&socket, "x").unwrap()), "x");
        server.stop();
    }

    /// 连上却不说话的客户端 5 秒后被放下，不会挡住后面的；空行没有回复。
    #[test]
    fn a_silent_client_is_dropped_after_five_seconds() {
        let dir = tempfile::tempdir().unwrap();
        let socket = server::socket_path(dir.path());
        let server = echo(&socket);

        let mut blank = UnixStream::connect(&socket).unwrap();
        blank.write_all(b"  \n").unwrap();
        let mut rest = String::new();
        blank.read_to_string(&mut rest).unwrap();
        assert_eq!(rest, "", "a blank line gets no reply");

        let silent = UnixStream::connect(&socket).unwrap();
        let started = Instant::now();
        assert_eq!(text(client::send(&socket, "x").unwrap()), "x");
        let waited = started.elapsed();
        assert!(
            (Duration::from_millis(4500)..Duration::from_secs(9)).contains(&waited),
            "{waited:?}"
        );
        drop(silent);
        server.stop();
    }

    /// 回复是一行 JSON，写完就关连接。
    #[test]
    fn a_reply_is_one_line_and_then_the_connection_closes() {
        let dir = tempfile::tempdir().unwrap();
        let socket = server::socket_path(dir.path());
        let server = echo(&socket);
        let mut raw = UnixStream::connect(&socket).unwrap();
        raw.write_all(b"hi\n").unwrap();
        let mut all = String::new();
        raw.read_to_string(&mut all).unwrap();
        assert_eq!(all, "{\"kind\":\"text\",\"ok\":true,\"text\":\"hi\"}\n");
        server.stop();
    }

    /// 应用接了连接却一直不回：客户端 10 秒后放弃，不会永远挂着。
    #[test]
    fn the_client_gives_up_on_a_mute_server_after_ten_seconds() {
        let dir = tempfile::tempdir().unwrap();
        let socket = server::socket_path(dir.path());
        let mute = UnixListener::bind(&socket).unwrap();
        let started = Instant::now();
        let target = socket.clone();
        let result = within(20, "client timeout", move || client::send(&target, "x"));
        assert!(result.is_err());
        let waited = started.elapsed();
        assert!(
            (Duration::from_millis(9500)..Duration::from_secs(15)).contains(&waited),
            "{waited:?}"
        );
        drop(mute);
    }
}
