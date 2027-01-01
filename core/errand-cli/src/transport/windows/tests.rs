//! 命名管道自己的细节，只在 Windows 上跑；两个平台共同的行为在 `tests/transport.rs`。

use std::fs::{File, OpenOptions};
use std::io::{Read, Write};
use std::sync::mpsc;

use windows_sys::Win32::Security::Authorization::ConvertSecurityDescriptorToStringSecurityDescriptorW;
use windows_sys::Win32::Security::DACL_SECURITY_INFORMATION;

use super::*;
use crate::{client, server, Reply};

fn name_of(socket: &Path) -> String {
    let name = pipe_name(socket).unwrap();
    String::from_utf16(&name[..name.len() - 1]).unwrap()
}

/// 不经 `client` 直接打开管道；实例正忙时稍等再试。
fn raw_client(socket: &Path) -> File {
    let deadline = Instant::now() + Duration::from_secs(8);
    loop {
        match OpenOptions::new()
            .read(true)
            .write(true)
            .open(name_of(socket))
        {
            Ok(file) => return file,
            Err(e) if is_os_error(&e, ERROR_PIPE_BUSY) && Instant::now() < deadline => {
                std::thread::sleep(Duration::from_millis(10));
            }
            Err(e) => panic!("{e}"),
        }
    }
}

fn echo(socket: &Path) -> server::Server {
    server::Server::start(socket, |url| Reply::Text { text: url.into() }).unwrap()
}

fn asked(socket: &Path, text: &str) {
    let expected = Reply::Text { text: text.into() };
    assert_eq!(client::send(socket, text).unwrap(), expected);
}

#[test]
fn one_directory_has_one_name_however_it_is_written() {
    let dir = tempfile::tempdir().unwrap();
    let data = dir.path().join("Data");
    std::fs::create_dir(&data).unwrap();
    let name = name_of(&server::socket_path(&data));
    assert!(name.starts_with(r"\\.\pipe\errand-"), "{name}");
    assert_eq!(name.len(), r"\\.\pipe\errand-".len() + 32, "{name}");
    let upper = data.to_string_lossy().to_uppercase();
    let slashes = data.to_string_lossy().replace('\\', "/");
    for same in [
        Path::new(&upper).join("errand.sock"),
        Path::new(&slashes).join("ERRAND.SOCK"),
        data.join("..").join("Data").join("errand.sock"),
    ] {
        assert_eq!(name_of(&same), name, "{}", same.display());
    }
    assert_ne!(name_of(&server::socket_path(dir.path())), name);
    assert_ne!(name_of(&data.join("other.sock")), name);
}

/// CLI 和应用可能是两次构建：哈希一变就互相找不到，所以钉住标准的 FNV-1a 128 位结果。
#[test]
fn the_hash_never_changes() {
    assert_eq!(
        fnv1a_128(std::iter::empty()),
        0x6c62272e07bb014262b821756295c58d
    );
    assert_eq!(
        fnv1a_128(std::iter::once(b'a')),
        0xd228cb696f1a8caf78912b704e4a8964
    );
}

#[test]
fn only_the_current_user_is_allowed_in() {
    let dir = tempfile::tempdir().unwrap();
    let listener = Listener::bind(&server::socket_path(dir.path())).unwrap();
    let mut descriptor = null_mut();
    let mut text: PWSTR = null_mut();
    // SAFETY: 两块内存都由 Local 释放，字符串以 NUL 结尾。
    let sddl = unsafe {
        let status = GetSecurityInfo(
            listener.pipe.raw(),
            SE_KERNEL_OBJECT,
            DACL_SECURITY_INFORMATION,
            null_mut(),
            null_mut(),
            null_mut(),
            null_mut(),
            &mut descriptor,
        );
        assert_eq!(status, 0);
        let _descriptor = Local(descriptor);
        assert_ne!(
            ConvertSecurityDescriptorToStringSecurityDescriptorW(
                descriptor,
                SDDL_REVISION_1,
                DACL_SECURITY_INFORMATION,
                &mut text,
                null_mut(),
            ),
            0
        );
        let _text = Local(text.cast());
        let len = (0..).take_while(|&i| *text.add(i) != 0).count();
        String::from_utf16_lossy(std::slice::from_raw_parts(text, len))
    };
    // 受保护、不继承，只有一条允许。
    assert!(sddl.starts_with("D:P(A;;"), "{sddl}");
    assert_eq!(sddl.matches('(').count(), 1, "{sddl}");
    ensure_owned_by(&listener.pipe, &User::current().unwrap()).unwrap();
}

/// 连上却不说话的客户端 5 秒后被断开，排队的接着被服务。
#[test]
fn a_silent_client_is_dropped_after_five_seconds() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    let server = echo(&socket);
    let silent = raw_client(&socket);
    let started = Instant::now();
    asked(&socket, "x");
    let waited = started.elapsed();
    assert!(
        (Duration::from_millis(4500)..Duration::from_secs(9)).contains(&waited),
        "{waited:?}"
    );
    drop(silent);
    server.stop();
}

/// 连上马上就走的客户端不影响后面的。
#[test]
fn clients_that_leave_at_once_do_not_wedge_the_server() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    let server = echo(&socket);
    for _ in 0..20 {
        drop(raw_client(&socket));
    }
    asked(&socket, "x");
    server.stop();
}

/// 断开管道会丢掉没读完的数据：客户端读得慢也要拿到整行回复。
#[test]
fn a_slow_reader_still_gets_the_whole_reply() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    let server = echo(&socket);
    let mut raw = raw_client(&socket);
    raw.write_all(b"hi\n").unwrap();
    std::thread::sleep(Duration::from_millis(500));
    let expected = b"{\"kind\":\"text\",\"ok\":true,\"text\":\"hi\"}\n";
    let mut reply = vec![0; expected.len()];
    raw.read_exact(&mut reply).unwrap();
    assert_eq!(reply, expected);
    drop(raw);
    server.stop();
}

/// 没有人接的管道：客户端 10 秒后放弃。
#[test]
fn the_client_gives_up_on_a_mute_server_after_ten_seconds() {
    let dir = tempfile::tempdir().unwrap();
    let socket = server::socket_path(dir.path());
    let _mute = Listener::bind(&socket).unwrap();
    let (tx, rx) = mpsc::channel();
    let started = Instant::now();
    std::thread::spawn(move || tx.send(client::send(&socket, "x")));
    let result = rx.recv_timeout(Duration::from_secs(20)).expect("hangs");
    assert_eq!(result.unwrap_err().kind(), ErrorKind::TimedOut);
    assert!(started.elapsed() >= Duration::from_millis(9500));
}
