//! Windows 命名管道。
//!
//! - **名字**：`\\.\pipe\errand-<哈希>`，哈希取自 socket 路径所在目录的规范路径加文件名。同一个目录不管
//!   怎么写（大小写、斜杠、8.3 短名、相对路径、符号链接）都是同一个名字，不同的数据目录互不相通。
//!   磁盘上没有 `errand.sock` 这个文件：管道随进程结束消失，没有「崩溃留下的旧文件」要清理。
//! - **只有一个服务端**：`FILE_FLAG_FIRST_PIPE_INSTANCE`，名字已经有人用时创建失败，即 `AddrInUse`。
//! - **只给当前用户**：DACL 只有当前用户一条，拒绝远程客户端。管道名是全机共用的，别的用户可以抢先建一个
//!   同名的，所以客户端连上后还要核对管道属于自己，再发请求。
//! - **超时**：管道没有 `SO_RCVTIMEO`，读写都用重叠 I/O，等不到就取消。

use std::cell::Cell;
use std::ffi::c_void;
use std::io::{self, ErrorKind, Read, Write};
use std::os::windows::ffi::OsStrExt;
use std::os::windows::io::{AsRawHandle, FromRawHandle, OwnedHandle};
use std::path::Path;
use std::ptr::{null, null_mut};
use std::sync::Arc;
use std::time::{Duration, Instant};

use windows_sys::core::{BOOL, PWSTR};
use windows_sys::Win32::Foundation::{
    LocalFree, ERROR_ACCESS_DENIED, ERROR_BROKEN_PIPE, ERROR_IO_PENDING, ERROR_NO_DATA,
    ERROR_PIPE_BUSY, ERROR_PIPE_CONNECTED, ERROR_PIPE_NOT_CONNECTED, GENERIC_READ, GENERIC_WRITE,
    HANDLE, INVALID_HANDLE_VALUE, WAIT_OBJECT_0, WAIT_TIMEOUT,
};
use windows_sys::Win32::Security::Authorization::{
    ConvertSidToStringSidW, ConvertStringSecurityDescriptorToSecurityDescriptorW, GetSecurityInfo,
    SDDL_REVISION_1, SE_KERNEL_OBJECT,
};
use windows_sys::Win32::Security::{
    EqualSid, GetTokenInformation, TokenUser, OWNER_SECURITY_INFORMATION, PSID,
    SECURITY_ATTRIBUTES, TOKEN_QUERY, TOKEN_USER,
};
use windows_sys::Win32::Storage::FileSystem::{
    CreateFileW, ReadFile, WriteFile, FILE_FLAG_FIRST_PIPE_INSTANCE, FILE_FLAG_OVERLAPPED,
    OPEN_EXISTING, PIPE_ACCESS_DUPLEX, SECURITY_IDENTIFICATION, SECURITY_SQOS_PRESENT,
};
use windows_sys::Win32::System::Pipes::{
    ConnectNamedPipe, CreateNamedPipeW, DisconnectNamedPipe, WaitNamedPipeW, PIPE_READMODE_BYTE,
    PIPE_REJECT_REMOTE_CLIENTS, PIPE_TYPE_BYTE, PIPE_WAIT,
};
use windows_sys::Win32::System::Threading::{
    CreateEventW, GetCurrentProcess, OpenProcessToken, SetEvent, WaitForMultipleObjects, INFINITE,
};
use windows_sys::Win32::System::IO::{CancelIoEx, GetOverlappedResult, OVERLAPPED};

/// 管道两个方向的缓冲，也是一次写的上限（写超时按这么大一块算）。
const BUFFER: usize = 64 * 1024;
/// 一块数据写不出去（对方不读）时等多久。
const WRITE_TIMEOUT: Duration = Duration::from_secs(10);
/// 应用正在答别的请求时，客户端排队等多久。
const BUSY_TIMEOUT: Duration = Duration::from_secs(10);
/// 回复写完后等客户端读完并关掉连接，最多等多久。
const FINISH_TIMEOUT: Duration = Duration::from_secs(5);

/// 管道名（以 NUL 结尾的 UTF-16）。目录不存在时返回 `NotFound`，和 Unix socket 一样。
fn pipe_name(socket: &Path) -> io::Result<Vec<u16>> {
    let file = socket
        .file_name()
        .ok_or_else(|| io::Error::new(ErrorKind::InvalidInput, "socket path has no file name"))?;
    let dir = match socket.parent() {
        Some(dir) if !dir.as_os_str().is_empty() => dir,
        _ => Path::new("."),
    };
    let dir = std::fs::canonicalize(dir)?;
    let file = file.to_string_lossy().to_lowercase();
    let units = dir
        .as_os_str()
        .encode_wide()
        .chain([0])
        .chain(file.encode_utf16());
    let hash = fnv1a_128(units.flat_map(u16::to_le_bytes));
    Ok(wide(&format!(r"\\.\pipe\errand-{hash:032x}")))
}

/// FNV-1a 128 位。CLI 和应用可能是两次构建，要的是永远不变的哈希，标准库的 `DefaultHasher` 不保证。
fn fnv1a_128(bytes: impl Iterator<Item = u8>) -> u128 {
    bytes.fold(0x6c62_272e_07bb_0142_62b8_2175_6295_c58d, |hash, byte| {
        (hash ^ u128::from(byte)).wrapping_mul(0x0000_0000_0100_0000_0000_0000_0000_013b)
    })
}

fn wide(s: &str) -> Vec<u16> {
    s.encode_utf16().chain([0]).collect()
}

fn is_os_error(e: &io::Error, code: u32) -> bool {
    e.raw_os_error() == Some(code as i32)
}

/// `WaitForMultipleObjects` / `WaitNamedPipeW` 的毫秒数：0 和 `INFINITE` 有别的意思，避开。
fn millis(timeout: Duration) -> u32 {
    timeout.as_millis().clamp(1, (INFINITE - 1).into()) as u32
}

/// Win32 用 `LocalAlloc` 分配、要调用方释放的内存。
struct Local(*mut c_void);

impl Drop for Local {
    fn drop(&mut self) {
        // SAFETY: 指针来自要求用 LocalFree 释放的 API，只释放这一次；空指针是允许的。
        unsafe { LocalFree(self.0) };
    }
}

/// 运行这个进程的用户。`TOKEN_USER` 里的 SID 指针指向同一块内存，所以放在堆上不移动。
struct User(Box<[u64; 16]>);

impl User {
    fn current() -> io::Result<User> {
        let mut token: HANDLE = null_mut();
        // SAFETY: 伪句柄不用关；成功后 token 归 OwnedHandle 关闭。
        let token = unsafe {
            if OpenProcessToken(GetCurrentProcess(), TOKEN_QUERY, &mut token) == 0 {
                return Err(io::Error::last_os_error());
            }
            OwnedHandle::from_raw_handle(token)
        };
        // TOKEN_USER（16 字节）加最长的 SID（68 字节）放得下，按 8 字节对齐。
        let mut user = User(Box::new([0; 16]));
        let mut len = 0;
        // SAFETY: 缓冲区长度如实给出，写不下时函数报错而不越界。
        let ok = unsafe {
            GetTokenInformation(
                token.as_raw_handle(),
                TokenUser,
                user.0.as_mut_ptr().cast(),
                size_of_val(&*user.0) as u32,
                &mut len,
            )
        };
        if ok == 0 {
            return Err(io::Error::last_os_error());
        }
        Ok(user)
    }

    fn sid(&self) -> PSID {
        // SAFETY: `current` 成功后缓冲区开头就是一个 TOKEN_USER。
        unsafe { (*self.0.as_ptr().cast::<TOKEN_USER>()).User.Sid }
    }

    /// `S-1-5-21-…`。
    fn sid_string(&self) -> io::Result<String> {
        let mut text: PWSTR = null_mut();
        // SAFETY: SID 有效；得到的字符串以 NUL 结尾，用完由 Local 释放。
        unsafe {
            if ConvertSidToStringSidW(self.sid(), &mut text) == 0 {
                return Err(io::Error::last_os_error());
            }
            let _free = Local(text.cast());
            let len = (0..).take_while(|&i| *text.add(i) != 0).count();
            Ok(String::from_utf16_lossy(std::slice::from_raw_parts(
                text, len,
            )))
        }
    }
}

/// 手动重置的事件。
#[derive(Debug)]
struct Event(OwnedHandle);

impl Event {
    fn new() -> io::Result<Event> {
        // SAFETY: 不带名字和安全属性；成功后句柄归 OwnedHandle。
        unsafe {
            let handle = CreateEventW(null(), 1, 0, null());
            if handle.is_null() {
                return Err(io::Error::last_os_error());
            }
            Ok(Event(OwnedHandle::from_raw_handle(handle)))
        }
    }

    fn raw(&self) -> HANDLE {
        self.0.as_raw_handle()
    }

    fn set(&self) {
        // SAFETY: 句柄有效。
        unsafe { SetEvent(self.raw()) };
    }
}

/// 等第一个被触发的事件；返回值是 `WAIT_OBJECT_0 + 下标`、`WAIT_TIMEOUT` 或 `WAIT_FAILED`。
fn wait_any(events: &[HANDLE], timeout: Option<Duration>) -> u32 {
    // SAFETY: 句柄在调用期间都有效，个数如实。
    unsafe {
        WaitForMultipleObjects(
            events.len() as u32,
            events.as_ptr(),
            0,
            timeout.map_or(INFINITE, millis),
        )
    }
}

/// 管道的一端，用重叠 I/O 打开。
#[derive(Debug)]
struct Pipe(OwnedHandle);

impl Pipe {
    fn raw(&self) -> HANDLE {
        self.0.as_raw_handle()
    }

    /// 发起一次重叠操作并等它结束：超时返回 `TimedOut`，`stop` 先被触发返回 `ConnectionAborted`。
    /// 不管哪种结局，返回前操作都已经结束，`start` 里交给系统的缓冲区不会再被碰。
    fn run(
        &self,
        timeout: Option<Duration>,
        stop: Option<&Event>,
        start: impl FnOnce(HANDLE, *mut OVERLAPPED) -> BOOL,
    ) -> io::Result<usize> {
        let done = Event::new()?;
        let mut overlapped = OVERLAPPED {
            hEvent: done.raw(),
            ..Default::default()
        };
        let overlapped: *mut OVERLAPPED = &mut overlapped;
        if start(self.raw(), overlapped) == 0 {
            let e = io::Error::last_os_error();
            if !is_os_error(&e, ERROR_IO_PENDING) {
                return Err(e);
            }
        }
        let events = [done.raw(), stop.map_or(null_mut(), Event::raw)];
        let waited = wait_any(&events[..1 + usize::from(stop.is_some())], timeout);
        let mut n = 0;
        // SAFETY: overlapped 一直活到 GetOverlappedResult（bWait）返回，那时操作已结束。
        let ok = unsafe {
            if waited != WAIT_OBJECT_0 {
                CancelIoEx(self.raw(), overlapped);
            }
            GetOverlappedResult(self.raw(), overlapped, &mut n, 1)
        };
        // 取消之前刚好做完的也算做完，读到的数据不能丢。
        if ok != 0 {
            return Ok(n as usize);
        }
        let e = io::Error::last_os_error();
        Err(match waited {
            WAIT_OBJECT_0 => e,
            WAIT_TIMEOUT => io::Error::new(ErrorKind::TimedOut, "the other side did not answer"),
            _ if stop.is_some() => io::Error::new(ErrorKind::ConnectionAborted, "stopped"),
            _ => e,
        })
    }

    fn read(&self, buf: &mut [u8], timeout: Option<Duration>) -> io::Result<usize> {
        let len = buf.len().min(BUFFER) as u32;
        // SAFETY: `run` 返回前读操作已经结束，buf 在此期间一直借着。
        let got = self.run(timeout, None, |h, o| unsafe {
            ReadFile(h, buf.as_mut_ptr(), len, null_mut(), o)
        });
        match got {
            // 对方关了连接就是读到头，和 socket 一样。
            Err(e)
                if is_os_error(&e, ERROR_BROKEN_PIPE)
                    || is_os_error(&e, ERROR_PIPE_NOT_CONNECTED) =>
            {
                Ok(0)
            }
            other => other,
        }
    }

    fn write(&self, buf: &[u8]) -> io::Result<usize> {
        if buf.is_empty() {
            return Ok(0);
        }
        let len = buf.len().min(BUFFER) as u32;
        // SAFETY: 同 `read`。
        self.run(Some(WRITE_TIMEOUT), None, |h, o| unsafe {
            WriteFile(h, buf.as_ptr(), len, null_mut(), o)
        })
    }

    fn disconnect(&self) {
        // SAFETY: 只在服务端一侧调用，句柄有效。
        unsafe { DisconnectNamedPipe(self.raw()) };
    }
}

/// 服务端：一个管道实例反复用。正在答一个请求时别的客户端排队（`connect` 里等），所以请求逐个处理。
pub(crate) struct Listener {
    pipe: Arc<Pipe>,
    stop: Arc<Event>,
}

impl Listener {
    pub(crate) fn bind(path: &Path) -> io::Result<Listener> {
        let name = pipe_name(path)?;
        let sid = User::current()?.sid_string()?;
        // 所有者是自己；DACL 不继承，只有自己一条（GA：全部权限）。
        let sddl = wide(&format!("O:{sid}D:P(A;;GA;;;{sid})"));
        let mut descriptor = null_mut();
        // SAFETY: 字符串以 NUL 结尾；得到的描述符由 Local 释放，活到 CreateNamedPipeW 之后。
        let handle = unsafe {
            if ConvertStringSecurityDescriptorToSecurityDescriptorW(
                sddl.as_ptr(),
                SDDL_REVISION_1,
                &mut descriptor,
                null_mut(),
            ) == 0
            {
                return Err(io::Error::last_os_error());
            }
            let descriptor = Local(descriptor);
            let security = SECURITY_ATTRIBUTES {
                nLength: size_of::<SECURITY_ATTRIBUTES>() as u32,
                lpSecurityDescriptor: descriptor.0,
                bInheritHandle: 0,
            };
            let handle = CreateNamedPipeW(
                name.as_ptr(),
                PIPE_ACCESS_DUPLEX | FILE_FLAG_OVERLAPPED | FILE_FLAG_FIRST_PIPE_INSTANCE,
                PIPE_TYPE_BYTE | PIPE_READMODE_BYTE | PIPE_WAIT | PIPE_REJECT_REMOTE_CLIENTS,
                1,
                BUFFER as u32,
                BUFFER as u32,
                0,
                &security,
            );
            if handle == INVALID_HANDLE_VALUE {
                let e = io::Error::last_os_error();
                // 名字已经有人用：同用户的另一个应用，或者别的用户占着，都不能再开一个。
                let taken =
                    is_os_error(&e, ERROR_ACCESS_DENIED) || is_os_error(&e, ERROR_PIPE_BUSY);
                return Err(if taken {
                    super::already_serving(path)
                } else {
                    e
                });
            }
            OwnedHandle::from_raw_handle(handle)
        };
        Ok(Listener {
            pipe: Arc::new(Pipe(handle)),
            stop: Arc::new(Event::new()?),
        })
    }

    pub(crate) fn accept(&self) -> io::Result<Stream> {
        loop {
            // SAFETY: 句柄是这个管道的服务端。
            let connected = self.pipe.run(None, Some(&self.stop), |h, o| unsafe {
                ConnectNamedPipe(h, o)
            });
            match connected {
                Ok(_) => {}
                // 客户端赶在 ConnectNamedPipe 之前就连上了。
                Err(e) if is_os_error(&e, ERROR_PIPE_CONNECTED) => {}
                // 连上又走了：把实例腾出来接下一个。
                Err(e) if is_os_error(&e, ERROR_NO_DATA) => {
                    self.pipe.disconnect();
                    continue;
                }
                Err(e) => {
                    // 别的错误（系统资源不足之类）：服务端会马上再来，隔一会儿免得空转；停止时不等。
                    self.pipe.disconnect();
                    wait_any(&[self.stop.raw()], Some(Duration::from_millis(100)));
                    return Err(e);
                }
            }
            return Ok(Stream {
                pipe: self.pipe.clone(),
                server: true,
                read_timeout: Cell::new(None),
            });
        }
    }

    pub(crate) fn control(&self) -> Control {
        Control {
            stop: self.stop.clone(),
        }
    }
}

impl Drop for Listener {
    fn drop(&mut self) {
        // 断开还挂着的客户端：不断开的话，它关句柄之前这个名字一直被占着，应用重启会以为还有人在服务。
        self.pipe.disconnect();
    }
}

#[derive(Debug)]
pub(crate) struct Control {
    stop: Arc<Event>,
}

impl Control {
    pub(crate) fn wake(&self) {
        self.stop.set();
    }

    /// 管道随句柄关闭消失，没有文件要删。
    pub(crate) fn cleanup(&self) {}
}

/// 一条连接。服务端的连接丢弃时断开客户端，把管道实例腾出来。
pub(crate) struct Stream {
    pipe: Arc<Pipe>,
    server: bool,
    read_timeout: Cell<Option<Duration>>,
}

impl Stream {
    pub(crate) fn set_read_timeout(&self, timeout: Option<Duration>) -> io::Result<()> {
        self.read_timeout.set(timeout);
        Ok(())
    }
}

impl Read for &Stream {
    fn read(&mut self, buf: &mut [u8]) -> io::Result<usize> {
        self.pipe.read(buf, self.read_timeout.get())
    }
}

impl Write for &Stream {
    fn write(&mut self, buf: &[u8]) -> io::Result<usize> {
        self.pipe.write(buf)
    }

    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}

impl Drop for Stream {
    fn drop(&mut self) {
        if self.server {
            self.pipe.disconnect();
        }
    }
}

/// 断开管道会丢掉对方还没读的数据，所以回复写完后等客户端读完、关掉连接再断开。
/// 不用 `FlushFileBuffers`：客户端一直不读时它永远不返回。
pub(crate) fn finish(stream: &Stream) {
    let deadline = Instant::now() + FINISH_TIMEOUT;
    let mut rest = [0; 256];
    loop {
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() || !matches!(stream.pipe.read(&mut rest, Some(left)), Ok(1..)) {
            return;
        }
    }
}

pub(crate) fn connect(path: &Path) -> io::Result<Stream> {
    let pipe = open(&pipe_name(path)?)?;
    ensure_owned_by(&pipe, &User::current()?)?;
    Ok(Stream {
        pipe: Arc::new(pipe),
        server: false,
        read_timeout: Cell::new(None),
    })
}

fn open(name: &[u16]) -> io::Result<Pipe> {
    let deadline = Instant::now() + BUSY_TIMEOUT;
    loop {
        // SAFETY: 名字以 NUL 结尾；成功后句柄归 OwnedHandle。
        // SECURITY_IDENTIFICATION：服务端只能看到我们是谁，不能冒充我们做事。
        let handle = unsafe {
            CreateFileW(
                name.as_ptr(),
                GENERIC_READ | GENERIC_WRITE,
                0,
                null(),
                OPEN_EXISTING,
                FILE_FLAG_OVERLAPPED | SECURITY_SQOS_PRESENT | SECURITY_IDENTIFICATION,
                null_mut(),
            )
        };
        if handle != INVALID_HANDLE_VALUE {
            // SAFETY: 刚打开的有效句柄。
            return Ok(Pipe(unsafe { OwnedHandle::from_raw_handle(handle) }));
        }
        let e = io::Error::last_os_error();
        if !is_os_error(&e, ERROR_PIPE_BUSY) {
            return Err(e);
        }
        let left = deadline.saturating_duration_since(Instant::now());
        if left.is_zero() {
            return Err(io::Error::new(ErrorKind::TimedOut, "Errand is busy"));
        }
        // 等到有空的实例再试；可能又被别的客户端抢先，所以是循环。失败的原因由下一次打开报告。
        // SAFETY: 名字以 NUL 结尾。
        unsafe { WaitNamedPipeW(name.as_ptr(), millis(left)) };
    }
}

/// 管道不是 `user` 建的就不发：请求里有任务内容。
fn ensure_owned_by(pipe: &Pipe, user: &User) -> io::Result<()> {
    let mut owner: PSID = null_mut();
    let mut descriptor = null_mut();
    // SAFETY: owner 指向 descriptor 里面，descriptor 由 Local 在比较之后释放。
    unsafe {
        let status = GetSecurityInfo(
            pipe.raw(),
            SE_KERNEL_OBJECT,
            OWNER_SECURITY_INFORMATION,
            &mut owner,
            null_mut(),
            null_mut(),
            null_mut(),
            &mut descriptor,
        );
        if status != 0 {
            return Err(io::Error::from_raw_os_error(status as i32));
        }
        let _free = Local(descriptor);
        if owner.is_null() || EqualSid(owner, user.sid()) == 0 {
            return Err(io::Error::new(
                ErrorKind::PermissionDenied,
                "the pipe belongs to another user",
            ));
        }
    }
    Ok(())
}

#[cfg(test)]
mod tests;
