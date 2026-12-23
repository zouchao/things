// Errand.app 的入口。逻辑都在 ErrandApp 库里（可测），这里只启动 NSApplication。

import AppKit
import ErrandApp

// N1：打开库之前把改名前（Daybook）的资料库和偏好接过来。ERRAND_DATA_DIR 设了就跳过；
// 失败时不搬，启动照常（打开的是新目录，旧库原样留着，下次启动再试）。
do {
    try LegacyMigration.atLaunch()
} catch {
    ErrandApplication.log("migration from Daybook failed: \(error)")
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = ErrandApplication()
app.delegate = delegate
app.run()
