// Daybook.app 的入口。逻辑都在 DaybookApp 库里（可测），这里只启动 NSApplication。

import AppKit
import DaybookApp

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = DaybookApplication()
app.delegate = delegate
app.run()
