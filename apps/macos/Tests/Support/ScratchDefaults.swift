// 测试用的临时偏好设置：只在内存里，不建 UserDefaults 套件（N40）。
// 套件由 cfprefsd 管，整个用户账户共用一个进程：按名字建的会在 ~/Library/Preferences 留文件；
// 用路径命名的写完马上读偶尔读到旧值；建得太多会拖坏 cfprefsd，用户所有应用的设置都存不下来。
//
// N47：以前这份文件在 ErrandSidebarTests，ErrandAppTests 和 ErrandPlatformTests 用符号链接指过来，
// 同一份源码被编进三个测试目标。现在它住在 ErrandTestSupport（Tests/Support，不进产品），
// 三个目标都依赖这个模块，链接和副本都没有了。

import Foundation
import XCTest

public extension XCTestCase {
    /// 每次调用都是一份新的空偏好。「重新启动后读回」用同一个对象再建一次读它的东西。
    func scratchDefaults() -> UserDefaults { MemoryDefaults() }
}

private final class MemoryDefaults: UserDefaults, @unchecked Sendable {
    private var values: [String: Any] = [:]
    private var domains: [String: [String: Any]] = [:]

    init() { super.init(suiteName: nil)! }

    override func object(forKey key: String) -> Any? { values[key] }
    override func set(_ value: Any?, forKey key: String) { values[key] = value }
    override func removeObject(forKey key: String) { values[key] = nil }

    override func set(_ value: Int, forKey key: String) { values[key] = value }
    override func set(_ value: Float, forKey key: String) { values[key] = value }
    override func set(_ value: Double, forKey key: String) { values[key] = value }
    override func set(_ value: Bool, forKey key: String) { values[key] = value }
    override func set(_ url: URL?, forKey key: String) { values[key] = url }

    override func string(forKey key: String) -> String? { values[key] as? String }
    override func array(forKey key: String) -> [Any]? { values[key] as? [Any] }
    override func dictionary(forKey key: String) -> [String: Any]? { values[key] as? [String: Any] }
    override func data(forKey key: String) -> Data? { values[key] as? Data }
    override func stringArray(forKey key: String) -> [String]? { values[key] as? [String] }
    override func url(forKey key: String) -> URL? { values[key] as? URL }
    override func integer(forKey key: String) -> Int { (values[key] as? NSNumber)?.intValue ?? 0 }
    override func float(forKey key: String) -> Float { (values[key] as? NSNumber)?.floatValue ?? 0 }
    override func double(forKey key: String) -> Double { (values[key] as? NSNumber)?.doubleValue ?? 0 }
    override func bool(forKey key: String) -> Bool { (values[key] as? NSNumber)?.boolValue ?? false }
    override func dictionaryRepresentation() -> [String: Any] { values }

    /// 别的偏好域（旧应用的）也只在内存里。
    override func persistentDomain(forName name: String) -> [String: Any]? { domains[name] }
    override func setPersistentDomain(_ domain: [String: Any], forName name: String) { domains[name] = domain }
    override func removePersistentDomain(forName name: String) { domains[name] = nil }
}
