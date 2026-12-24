// 诊断日志（N25）：数据目录里的 errand.log，满 `limit` 字节换成 errand.log.1（只留一份旧的）。
// 用 open 启动的应用看不到标准错误，所以提醒对账另写一份到这里。只记数量、时刻和标识符，不写任务标题和备注。
// 读法：tail -50 ~/Library/Application\ Support/Errand/errand.log

import Foundation

public final class DiagnosticLog {
    public static let fileName = "errand.log"

    private let url: URL
    private let limit: Int
    private let clock: () -> Date
    private let formatter = ISO8601DateFormatter()

    public init(directory: URL, limit: Int = 512 * 1024, clock: @escaping () -> Date = Date.init) {
        url = directory.appendingPathComponent(Self.fileName)
        self.limit = limit
        self.clock = clock
        formatter.timeZone = .current
    }

    /// 写一行。写不进去（只读目录等）就算了：日志不能影响应用。
    public func write(_ message: String) {
        let line = "\(formatter.string(from: clock())) [\(ProcessInfo.processInfo.processIdentifier)] "
            + message.replacingOccurrences(of: "\n", with: " ") + "\n"
        rotateIfFull()
        let fd = open(url.path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0o600)
        guard fd >= 0 else { return }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try? handle.write(contentsOf: Data(line.utf8))
    }

    private func rotateIfFull() {
        let size = (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? Int) ?? 0
        guard size >= limit else { return }
        rename(url.path, url.path + ".1")
    }
}
