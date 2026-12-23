// 同一数据目录只运行一个实例（requirements §2.3a）：数据目录里的 daybook.lock 加 flock 排他锁。
// 锁跟着打开的文件走，进程死掉由系统释放，不靠 pid 文件判断。另一个目录是另一把锁。

import Foundation
import XCTest
@testable import DaybookPlatform

final class LibraryLockTests: XCTestCase {
    private var dirs: [URL] = []

    private func directory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("daybook-lock-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        dirs.append(dir)
        return dir
    }

    override func tearDown() {
        for dir in dirs { try? FileManager.default.removeItem(at: dir) }
        super.tearDown()
    }

    func testASecondLockOnTheSameDirectoryIsRefusedUntilTheFirstIsReleased() throws {
        let dir = try directory()
        let first = try XCTUnwrap(try LibraryLock.acquire(in: dir), "the first instance gets the lock")
        // 同一进程里另开一个文件描述符：flock 按打开的文件计，和另一个进程一样被挡住。
        XCTAssertNil(try LibraryLock.acquire(in: dir), "a second instance on the same library is refused")
        first.release()
        XCTAssertNotNil(try LibraryLock.acquire(in: dir), "released locks can be taken again")
    }

    func testADifferentDirectoryIsAnotherLibrary() throws {
        let a = try XCTUnwrap(try LibraryLock.acquire(in: try directory()))
        XCTAssertNotNil(try LibraryLock.acquire(in: try directory()), "DAYBOOK_DATA_DIR elsewhere runs side by side")
        a.release()
    }

    func testTheLockFileNamesTheHolderForActivation() throws {
        let dir = try directory()
        let lock = try XCTUnwrap(try LibraryLock.acquire(in: dir))
        XCTAssertEqual(LibraryLock.holder(in: dir), ProcessInfo.processInfo.processIdentifier)
        lock.release()
    }

    /// 另一个进程持有锁：挡住本进程；那个进程被杀掉后系统释放，不需要清理任何文件。
    func testALockHeldByAnotherProcessIsReleasedWhenItDies() throws {
        let dir = try directory()
        let file = dir.appendingPathComponent(LibraryLock.fileName).path
        let child = Process()
        child.executableURL = URL(fileURLWithPath: "/usr/bin/perl")
        child.arguments = ["-e", #"use Fcntl ":flock"; open(F, ">>", $ARGV[0]) or die; flock(F, LOCK_EX) or die; $| = 1; print "locked\n"; sleep 60"#, file]
        let out = Pipe()
        child.standardOutput = out
        try child.run()
        defer { if child.isRunning { child.terminate() } }
        let line = String(data: out.fileHandleForReading.availableData, encoding: .utf8)
        XCTAssertEqual(line, "locked\n")

        XCTAssertNil(try LibraryLock.acquire(in: dir), "another process holds this library")

        kill(child.processIdentifier, SIGKILL)
        child.waitUntilExit()
        XCTAssertNotNil(try LibraryLock.acquire(in: dir), "the OS released the dead holder's lock")
    }
}
