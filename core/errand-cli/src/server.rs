//! 服务端：应用启动时在数据目录里监听 `daybook.sock`，每个连接一行请求、一行回复。
//!
//! 同一时刻只能有一个应用服务这个 socket：已经能连上时 `start` 返回 `AddrInUse`，
//! 连不上的旧文件（上次崩溃留下）删掉重建。socket 文件权限 0600，只有本用户能连。

use std::io::{BufRead, BufReader, Write};
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::Duration;

use crate::Reply;

/// 数据目录里的 socket 路径。
pub fn socket_path(data_dir: &Path) -> PathBuf {
    data_dir.join("daybook.sock")
}

#[derive(Debug)]
pub struct Server {
    path: PathBuf,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl Server {
    /// 开始监听；`handle` 在后台线程里按到达顺序逐个调用。
    pub fn start(
        path: &Path,
        handle: impl Fn(&str) -> Reply + Send + 'static,
    ) -> std::io::Result<Server> {
        if path.exists() {
            if UnixStream::connect(path).is_ok() {
                return Err(std::io::Error::new(
                    std::io::ErrorKind::AddrInUse,
                    format!("another Daybook is already serving {}", path.display()),
                ));
            }
            std::fs::remove_file(path)?;
        }
        let listener = UnixListener::bind(path)?;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        let thread = std::thread::Builder::new()
            .name("daybook-ipc".into())
            .spawn(move || {
                for stream in listener.incoming() {
                    if flag.load(Ordering::SeqCst) {
                        break;
                    }
                    if let Ok(stream) = stream {
                        serve_one(stream, &handle);
                    }
                }
            })?;
        Ok(Server {
            path: path.to_owned(),
            stop,
            thread: Some(thread),
        })
    }

    /// 停止监听并删除 socket 文件（应用退出时调用）。
    pub fn stop(mut self) {
        self.shutdown();
    }

    fn shutdown(&mut self) {
        let Some(thread) = self.thread.take() else {
            return;
        };
        self.stop.store(true, Ordering::SeqCst);
        // 用一次连接唤醒阻塞在 accept 上的线程。
        let _ = UnixStream::connect(&self.path);
        let _ = thread.join();
        let _ = std::fs::remove_file(&self.path);
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn serve_one(stream: UnixStream, handle: &impl Fn(&str) -> Reply) {
    let _ = stream.set_read_timeout(Some(Duration::from_secs(5)));
    let mut line = String::new();
    let mut reader = BufReader::new(&stream);
    if reader.read_line(&mut line).is_err() || line.trim().is_empty() {
        return;
    }
    let reply = handle(line.trim());
    let mut out = &stream;
    let _ = out.write_all(reply.to_line().as_bytes());
    let _ = out.write_all(b"\n");
}
