// Errand.app 的入口。逻辑都在 ErrandApp 库里（可测），这里只启动 NSApplication。

import AppKit
import ErrandApp

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = ErrandApplication()
app.delegate = delegate
app.run()
