//! 本地传输层：`server` 和 `client` 只认这里的几个名字，按平台选实现。
//!
//! - macOS（unix）：数据目录里的 Unix socket 文件，权限 0600。
//! - Windows：命名管道，名字由 socket 路径派生，ACL 只给当前用户（design.md §9.1）。
//!
//! 两边提供同一组东西：
//! - `Listener::bind` / `accept` / `control`：已经有应用在服务时 `bind` 返回 `AddrInUse`。
//! - `Control::wake` 唤醒阻塞在 `accept` 上的线程，`Control::cleanup` 在线程结束后收尾。
//! - `connect`：没有应用在服务时返回 `NotFound` 一类的错误。
//! - `Stream`：`&Stream` 可读可写，`set_read_timeout` 是每次读的上限。
//! - `finish`：服务端写完回复、关连接之前调用。

use std::io;
use std::path::Path;

#[cfg(unix)]
mod unix;
#[cfg(unix)]
pub(crate) use unix::{connect, finish, Control, Listener, Stream};

#[cfg(windows)]
mod windows;
#[cfg(windows)]
pub(crate) use windows::{connect, finish, Control, Listener, Stream};

fn already_serving(path: &Path) -> io::Error {
    io::Error::new(
        io::ErrorKind::AddrInUse,
        format!("another Errand is already serving {}", path.display()),
    )
}
