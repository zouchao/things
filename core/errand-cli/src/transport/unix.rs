//! Unix socket：数据目录里的 `errand.sock`。

use std::io;
use std::os::unix::fs::PermissionsExt;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};

pub(crate) type Stream = UnixStream;

pub(crate) struct Listener {
    listener: UnixListener,
    path: PathBuf,
}

impl Listener {
    /// 已经能连上时返回 `AddrInUse`；连不上的旧文件（上次崩溃留下）删掉重建。权限 0600。
    pub(crate) fn bind(path: &Path) -> io::Result<Listener> {
        if path.exists() {
            if UnixStream::connect(path).is_ok() {
                return Err(super::already_serving(path));
            }
            std::fs::remove_file(path)?;
        }
        let listener = UnixListener::bind(path)?;
        std::fs::set_permissions(path, std::fs::Permissions::from_mode(0o600))?;
        Ok(Listener {
            listener,
            path: path.to_owned(),
        })
    }

    pub(crate) fn accept(&self) -> io::Result<Stream> {
        self.listener.accept().map(|(stream, _)| stream)
    }

    pub(crate) fn control(&self) -> Control {
        Control {
            path: self.path.clone(),
        }
    }
}

#[derive(Debug)]
pub(crate) struct Control {
    path: PathBuf,
}

impl Control {
    /// 用一次连接唤醒阻塞在 accept 上的线程。
    pub(crate) fn wake(&self) {
        let _ = UnixStream::connect(&self.path);
    }

    /// 删除 socket 文件。
    pub(crate) fn cleanup(&self) {
        let _ = std::fs::remove_file(&self.path);
    }
}

pub(crate) fn connect(path: &Path) -> io::Result<Stream> {
    UnixStream::connect(path)
}

/// 关掉的 socket 里没读完的数据对方照样读得到，不用等。
pub(crate) fn finish(_: &Stream) {}
