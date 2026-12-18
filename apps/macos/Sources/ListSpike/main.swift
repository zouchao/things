// A1 列表验证用的最小 App：1 万行示例数据，验证滚动、多选、拖拽、展开。
// 运行：swift run ListSpike（在 apps/macos 下）。示例数据不是用户数据。

import AppKit
import DaybookList
import SwiftUI

struct SpikeView: View {
    @State private var model = TaskListModel(
        rows: (1...10_000).map { TaskListModel.Row(id: "t\($0)", title: "示例任务 \($0)") }
    )
    @State private var lastMove = "拖动行可排序；⌘ / ⇧ 点击多选；双击或 Return 展开"

    var body: some View {
        VStack(spacing: 0) {
            TaskListView(model: $model) { move in
                lastMove = "移动 \(move.ids.count) 行，前一行 \(move.after ?? "（顶部）")，后一行 \(move.before ?? "（底部）")"
            }
            Divider()
            Text(lastMove).font(.caption).foregroundStyle(.secondary).padding(8)
        }
        .frame(minWidth: 480, minHeight: 360)
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
let window = NSWindow(
    contentRect: NSRect(x: 0, y: 0, width: 640, height: 720),
    styleMask: [.titled, .closable, .resizable, .miniaturizable],
    backing: .buffered, defer: false
)
window.title = "Daybook · A1 列表验证"
window.contentView = NSHostingView(rootView: SpikeView())
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
app.run()
