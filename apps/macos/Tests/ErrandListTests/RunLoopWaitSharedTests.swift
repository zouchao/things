// N47：列表这边也要用同一份 RunLoopWait（ErrandTestSupport）。以前 ErrandListTests 和 ErrandAppTests
// 各留一份字节相同的复制，N46 修等待语义时得两边同步改，漏一边就又是一次偶发。
// 这条断言钉住「用的是共享模块里的那一份」：复制件放回本模块会盖住导入的类型，就地失败。

import ErrandTestSupport
import XCTest

@MainActor
final class RunLoopWaitSharedTests: XCTestCase {
    func testHelperComesFromTheSharedSupportModule() {
        XCTAssertEqual(String(reflecting: RunLoopWait.self), "ErrandTestSupport.RunLoopWait",
                       "RunLoopWait must resolve to the shared test-support module")
    }
}
