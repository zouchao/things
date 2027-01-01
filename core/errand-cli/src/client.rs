//! 客户端：连上正在运行的应用，发一行请求，读一行回复。

use std::io::{BufRead, BufReader, Write};
use std::path::Path;
use std::time::Duration;

use crate::transport;
use crate::Reply;

/// 连接失败（应用没运行、socket 是崩溃留下的旧文件）返回 `NotConnected` 或 `NotFound` 一类的错误。
pub fn send(socket: &Path, url: &str) -> std::io::Result<Reply> {
    let stream = transport::connect(socket)?;
    stream.set_read_timeout(Some(Duration::from_secs(10)))?;
    let mut out = &stream;
    out.write_all(url.as_bytes())?;
    out.write_all(b"\n")?;
    let mut line = String::new();
    BufReader::new(&stream).read_line(&mut line)?;
    Reply::from_line(line.trim()).ok_or_else(|| {
        std::io::Error::new(
            std::io::ErrorKind::InvalidData,
            format!("bad reply `{}`", line.trim()),
        )
    })
}
