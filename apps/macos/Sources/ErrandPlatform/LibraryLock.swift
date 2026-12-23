// 同一数据目录只运行一个实例（requirements §2.3a）：打开库之前对数据目录里的 errand.lock 加 flock 排他锁。
// 锁属于打开的文件描述符：进程退出、崩溃或被杀时系统自动释放，不需要清理，也不靠 pid 判断死活。
// 锁文件里写着持有者的 pid，第二个实例用它找到并激活正在运行的那个（套接字连不上时的后备）。
// ERRAND_DATA_DIR 指向别的目录就是另一把锁，可以与正式库并排运行。

import Darwin
import Foundation

public final class LibraryLock: @unchecked Sendable {
    public static let fileName = "errand.lock"

    private var descriptor: Int32

    private init(descriptor: Int32) {
        self.descriptor = descriptor
    }

    deinit { release() }

    /// 拿到锁返回持有者；另一个进程（或本进程另一个描述符）已持有时返回 nil。目录必须已存在。
    /// `recordsHolder` 为 false 时只加锁、不改写锁文件里的 pid（N1 迁移检查旧的 daybook.lock 时用，文件内容原样搬走）。
    public static func acquire(in directory: URL, fileName: String = fileName,
                               recordsHolder: Bool = true) throws -> LibraryLock? {
        let path = directory.appendingPathComponent(fileName).path
        let fd = open(path, O_RDWR | O_CREAT | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            let error = errno
            close(fd)
            if error == EWOULDBLOCK { return nil }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
        guard recordsHolder else { return LibraryLock(descriptor: fd) }
        let pid = Data("\(getpid())\n".utf8)
        ftruncate(fd, 0)
        _ = pid.withUnsafeBytes { pwrite(fd, $0.baseAddress, pid.count, 0) }
        return LibraryLock(descriptor: fd)
    }

    /// 锁文件里记下的持有者 pid（只供激活用；是否持有以锁为准）。
    public static func holder(in directory: URL, fileName: String = fileName) -> pid_t? {
        let url = directory.appendingPathComponent(fileName)
        guard let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return pid_t(text.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    public func release() {
        guard descriptor >= 0 else { return }
        flock(descriptor, LOCK_UN)
        close(descriptor)
        descriptor = -1
    }
}
