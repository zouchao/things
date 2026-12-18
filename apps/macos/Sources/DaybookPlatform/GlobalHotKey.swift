// 全局快捷键（design.md §5）：Carbon `RegisterEventHotKey`。不需要辅助功能权限，
// 也不监听其他按键。A1 固定用 ⌃⌥Space 验证；正式默认键与录制在 ui-design.md §7。

import Carbon.HIToolbox
import Foundation

@MainActor
public final class GlobalHotKey {
    /// `eventTime`：Carbon 事件的时间戳（开机以来秒数，与 `ProcessInfo.systemUptime` 同一时基）。
    public typealias Handler = @MainActor (_ eventTime: TimeInterval) -> Void

    private var hotKey: EventHotKeyRef?
    private var handlerRef: EventHandlerRef?
    private let box: HandlerBox

    /// 注册失败（例如组合键已被其他应用占用）时抛出 OSStatus。
    public init(keyCode: UInt32, modifiers: UInt32, handler: @escaping Handler) throws {
        box = HandlerBox(handler)
        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        var status = InstallEventHandler(
            GetEventDispatcherTarget(), hotKeyCallback, 1, &spec,
            Unmanaged.passUnretained(box).toOpaque(), &handlerRef
        )
        guard status == noErr else { throw HotKeyError(status: status) }
        let id = EventHotKeyID(signature: OSType(0x4459_424B) /* 'DYBK' */, id: 1)
        status = RegisterEventHotKey(keyCode, modifiers, id, GetEventDispatcherTarget(), 0, &hotKey)
        guard status == noErr else {
            if let handlerRef { RemoveEventHandler(handlerRef) }
            throw HotKeyError(status: status)
        }
    }

    /// ⌃⌥Space
    public static func controlOptionSpace(handler: @escaping Handler) throws -> GlobalHotKey {
        try GlobalHotKey(keyCode: UInt32(kVK_Space), modifiers: UInt32(controlKey | optionKey), handler: handler)
    }

    isolated deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handlerRef { RemoveEventHandler(handlerRef) }
    }
}

public struct HotKeyError: Error, CustomStringConvertible {
    public let status: OSStatus
    public var description: String { "RegisterEventHotKey failed: OSStatus \(status)" }
}

@MainActor
private final class HandlerBox {
    let handler: GlobalHotKey.Handler
    init(_ handler: @escaping GlobalHotKey.Handler) { self.handler = handler }
}

/// Carbon 在主线程的事件循环里调用它。
private func hotKeyCallback(_: EventHandlerCallRef?, event: EventRef?, userData: UnsafeMutableRawPointer?) -> OSStatus {
    guard let event, let userData else { return OSStatus(eventNotHandledErr) }
    let eventTime = GetEventTime(event)
    let pointer = UInt(bitPattern: userData)
    MainActor.assumeIsolated {
        let box = Unmanaged<HandlerBox>.fromOpaque(UnsafeRawPointer(bitPattern: pointer)!).takeUnretainedValue()
        box.handler(eventTime)
    }
    return noErr
}
