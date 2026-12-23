// 测试用的临时偏好设置。套件名用临时目录里的路径：plist 写在那个目录里，不进 ~/Library/Preferences
// （按名字建的套件在那里留一个 plist，cfprefsd 退出后才补写，测试里删不掉，每跑一遍多一批文件）。

import Foundation
import XCTest

extension XCTestCase {
    func scratchDefaults() -> UserDefaults { scratchSuite().defaults }

    /// 要按名字读同一个套件时（`persistentDomain(forName:)`）用这个。
    func scratchSuite() -> (defaults: UserDefaults, name: String) {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("errand-prefs-\(UUID().uuidString)")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = dir.appendingPathComponent("prefs").path
        addTeardownBlock { try? FileManager.default.removeItem(at: dir) }
        return (UserDefaults(suiteName: name)!, name)
    }
}
