//! 服务端：应用启动时在数据目录里监听 `errand.sock`，每个连接一行请求、一行回复。
//!
//! 同一时刻只能有一个应用服务这个 socket：已经能连上时 `start` 返回 `AddrInUse`，
//! 连不上的旧文件（上次崩溃留下）删掉重建。socket 文件权限 0600，只有本用户能连。
//! Windows 上是命名管道，`errand.sock` 这个路径只用来派生管道名（见 `transport`）。

use std::io::{BufRead, BufReader, Write};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::thread::JoinHandle;
use std::time::Duration;

use crate::transport::{self, Control, Listener, Stream};
use crate::Reply;

/// 数据目录里的 socket 路径。
pub fn socket_path(data_dir: &Path) -> PathBuf {
    data_dir.join("errand.sock")
}

#[derive(Debug)]
pub struct Server {
    control: Control,
    stop: Arc<AtomicBool>,
    thread: Option<JoinHandle<()>>,
}

impl Server {
    /// 开始监听；`handle` 在后台线程里按到达顺序逐个调用。
    pub fn start(
        path: &Path,
        handle: impl Fn(&str) -> Reply + Send + 'static,
    ) -> std::io::Result<Server> {
        let listener = Listener::bind(path)?;
        let control = listener.control();
        let stop = Arc::new(AtomicBool::new(false));
        let flag = stop.clone();
        let thread = std::thread::Builder::new()
            .name("errand-ipc".into())
            .spawn(move || loop {
                let stream = listener.accept();
                if flag.load(Ordering::SeqCst) {
                    break;
                }
                if let Ok(stream) = stream {
                    serve_one(stream, &handle);
                }
            })?;
        Ok(Server {
            control,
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
        self.control.wake();
        let _ = thread.join();
        self.control.cleanup();
    }
}

impl Drop for Server {
    fn drop(&mut self) {
        self.shutdown();
    }
}

fn serve_one(stream: Stream, handle: &impl Fn(&str) -> Reply) {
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
    transport::finish(&stream);
}
