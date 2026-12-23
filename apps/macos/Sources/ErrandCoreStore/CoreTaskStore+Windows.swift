// N2：窗口布局存在核心的 window_state 表里（design.md §4.10），Windows 端用同一套接口。
// 本机的界面状态：不进撤销栈、不发变更通知；存在库里，所以 ERRAND_DATA_DIR 的试用库各有各的布局。

import ErrandCore
import ErrandStore
import CoreGraphics
import Foundation

/// 一个主窗口：列表、位置大小（AppKit 屏幕坐标）、所在屏幕、Slim Mode 和侧边栏宽度。
public struct SavedWindow: Equatable, Sendable {
    public var view: ViewID
    public var frame: CGRect
    /// `NSScreenNumber`；屏幕不在了就是 nil 或者认不出来，由应用换到别的屏幕。
    public var screen: String?
    public var sidebarHidden: Bool
    public var sidebarWidth: Double

    public init(view: ViewID, frame: CGRect, screen: String?, sidebarHidden: Bool, sidebarWidth: Double) {
        self.view = view
        self.frame = frame
        self.screen = screen
        self.sidebarHidden = sidebarHidden
        self.sidebarWidth = sidebarWidth
    }
}

public extension CoreTaskStore {
    /// 整体替换：`windows` 从后到前，key 窗口在最后。
    func saveWindowLayout(_ windows: [SavedWindow]) throws {
        try Self.wrap {
            try core.saveWindowLayout(windows: windows.map {
                FfiWindowState(view: $0.view.description, x: $0.frame.minX, y: $0.frame.minY, width: $0.frame.width,
                               height: $0.frame.height, screen: $0.screen, sidebarHidden: $0.sidebarHidden,
                               sidebarWidth: $0.sidebarWidth)
            })
        }
    }

    /// 上次存下的布局。核心已经把不在了的列表换成今天；界面认不出的键也当今天。
    func windowLayout() throws -> [SavedWindow] {
        try Self.wrap { try core.windowLayout() }.map {
            SavedWindow(view: ViewID(key: $0.view) ?? .today, frame: CGRect(x: $0.x, y: $0.y, width: $0.width, height: $0.height),
                        screen: $0.screen, sidebarHidden: $0.sidebarHidden, sidebarWidth: $0.sidebarWidth)
        }
    }
}
