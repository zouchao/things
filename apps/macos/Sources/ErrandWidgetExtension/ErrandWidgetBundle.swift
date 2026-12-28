// N42：小组件扩展的入口。scripts/build-errand-app.sh 把这个可执行文件装进
// Errand.app/Contents/PlugIns/ErrandWidgets.appex，Info.plist 里写 NSExtension = com.apple.widgetkit-extension。
// 扩展必须沙盒化（不沙盒化 pkd 直接拒绝），沙盒里读不到应用的库目录，所以只读共享容器里的副本。

import ErrandWidgets
import SwiftUI
import WidgetKit

@available(macOS 14.0, *)
@main
struct ErrandWidgetBundle: WidgetBundle {
    var body: some Widget {
        ErrandListWidget()
    }
}
