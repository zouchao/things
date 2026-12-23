// 全局快速添加的快捷键（ui-design §7）：Mac 不预设，首次启用时录制；可以跳过，不影响应用内 ⌘N。
// 规则 3：系统拒绝或与系统保留键冲突时说明冲突、保留原绑定。绑定存在 UserDefaults。

import AppKit
import Carbon.HIToolbox

/// 一个组合键：Carbon 的虚拟键码 + 修饰键。
public struct HotKeyCombo: Hashable, Sendable, Codable {
    public struct Modifiers: OptionSet, Hashable, Sendable, Codable {
        public let rawValue: Int
        public init(rawValue: Int) { self.rawValue = rawValue }
        public static let command = Modifiers(rawValue: 1)
        public static let option = Modifiers(rawValue: 2)
        public static let control = Modifiers(rawValue: 4)
        public static let shift = Modifiers(rawValue: 8)
    }

    public let keyCode: UInt32
    public let modifiers: Modifiers

    public init(keyCode: UInt32, modifiers: Modifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    /// 录制时按下的键。
    public init(event: NSEvent) {
        let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        var m: Modifiers = []
        if flags.contains(.command) { m.insert(.command) }
        if flags.contains(.option) { m.insert(.option) }
        if flags.contains(.control) { m.insert(.control) }
        if flags.contains(.shift) { m.insert(.shift) }
        self.init(keyCode: UInt32(event.keyCode), modifiers: m)
    }

    var carbonModifiers: UInt32 {
        var c = 0
        if modifiers.contains(.command) { c |= cmdKey }
        if modifiers.contains(.option) { c |= optionKey }
        if modifiers.contains(.control) { c |= controlKey }
        if modifiers.contains(.shift) { c |= shiftKey }
        return UInt32(c)
    }

    /// ⌃⌥⇧⌘ 的顺序（Apple HIG）。
    public var display: String {
        var s = ""
        if modifiers.contains(.control) { s += "⌃" }
        if modifiers.contains(.option) { s += "⌥" }
        if modifiers.contains(.shift) { s += "⇧" }
        if modifiers.contains(.command) { s += "⌘" }
        return s + Self.keyName(keyCode)
    }

    private static func keyName(_ code: UInt32) -> String {
        let named: [Int: String] = [
            kVK_Space: "Space", kVK_Return: "↩", kVK_Tab: "⇥", kVK_Delete: "⌫", kVK_Escape: "⎋",
            kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
            kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
            kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        ]
        if let name = named[Int(code)] { return name }
        let letters: [Int: String] = [
            kVK_ANSI_A: "A", kVK_ANSI_B: "B", kVK_ANSI_C: "C", kVK_ANSI_D: "D", kVK_ANSI_E: "E", kVK_ANSI_F: "F",
            kVK_ANSI_G: "G", kVK_ANSI_H: "H", kVK_ANSI_I: "I", kVK_ANSI_J: "J", kVK_ANSI_K: "K", kVK_ANSI_L: "L",
            kVK_ANSI_M: "M", kVK_ANSI_N: "N", kVK_ANSI_O: "O", kVK_ANSI_P: "P", kVK_ANSI_Q: "Q", kVK_ANSI_R: "R",
            kVK_ANSI_S: "S", kVK_ANSI_T: "T", kVK_ANSI_U: "U", kVK_ANSI_V: "V", kVK_ANSI_W: "W", kVK_ANSI_X: "X",
            kVK_ANSI_Y: "Y", kVK_ANSI_Z: "Z", kVK_ANSI_0: "0", kVK_ANSI_1: "1", kVK_ANSI_2: "2", kVK_ANSI_3: "3",
            kVK_ANSI_4: "4", kVK_ANSI_5: "5", kVK_ANSI_6: "6", kVK_ANSI_7: "7", kVK_ANSI_8: "8", kVK_ANSI_9: "9",
        ]
        return letters[Int(code)] ?? "#\(code)"
    }

    /// ui-design §7 规则 2：Spotlight（⌘Space、⌥⌘Space）、切换输入源（⌃Space、⌃⌥Space 以外的 ⌃Space 组合）
    /// 不强行注册。⌃⌥Space 留给 Things 习惯的快速添加，不在这里。
    static let systemReserved: Set<HotKeyCombo> = [
        HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.command]),
        HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.command, .option]),
        HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.control]),
        HotKeyCombo(keyCode: UInt32(kVK_Space), modifiers: [.control, .shift]),
    ]
}

/// 注册全局快捷键；返回的对象释放时注销。测试用替身。
@MainActor
public protocol HotKeyRegistering: AnyObject {
    func register(_ combo: HotKeyCombo, handler: @escaping GlobalHotKey.Handler) throws -> AnyObject
}

/// Carbon `RegisterEventHotKey`。
@MainActor
public final class CarbonHotKeyRegistrar: HotKeyRegistering {
    public init() {}
    public func register(_ combo: HotKeyCombo, handler: @escaping GlobalHotKey.Handler) throws -> AnyObject {
        try GlobalHotKey(keyCode: combo.keyCode, modifiers: combo.carbonModifiers, handler: handler)
    }
}

@MainActor
public final class HotKeyBinding {
    public enum Outcome: Equatable, Sendable {
        case bound(HotKeyCombo)
        /// 系统拒绝或与系统保留键冲突；`kept` 是保留下来的原绑定。
        case conflict(HotKeyCombo, kept: HotKeyCombo?)
        /// 没有 ⌘ ⌥ ⌃ 的组合键在别的应用里打字会误触，不接受。
        case needsModifier
    }

    public static let comboKey = "quickAdd.hotKey"

    private let defaults: UserDefaults
    private let registrar: HotKeyRegistering
    private let handler: GlobalHotKey.Handler
    private var registration: AnyObject?
    public private(set) var combo: HotKeyCombo?
    private let comboKey: String
    private let defaultCombo: HotKeyCombo?
    private var skippedKey: String { comboKey + ".skipped" }
    /// 用户清除了有默认键的绑定：下次启动不把默认键装回来。
    private var clearedKey: String { comboKey + ".cleared" }

    /// - Parameters:
    ///   - key: 存组合键的偏好键；每个全局快捷键一个（快速添加、C5 的快速添加并自动填充）。
    ///   - defaultCombo: 默认键（ui-design §7 的 Mac 列）。有默认键的不提示首次录制。
    public init(defaults: UserDefaults = .standard, registrar: HotKeyRegistering = CarbonHotKeyRegistrar(),
                key: String = HotKeyBinding.comboKey, defaultCombo: HotKeyCombo? = nil,
                handler: @escaping GlobalHotKey.Handler) {
        self.defaults = defaults
        self.registrar = registrar
        self.handler = handler
        comboKey = key
        self.defaultCombo = defaultCombo
        let saved = defaults.data(forKey: key).flatMap { try? JSONDecoder().decode(HotKeyCombo.self, from: $0) }
        combo = saved ?? (defaults.bool(forKey: key + ".cleared") ? nil : defaultCombo)
    }

    /// 首次启动还没录制、也没跳过：应用提示录制。有默认键的绑定不提示。
    public var shouldOfferFirstRecording: Bool {
        defaultCombo == nil && combo == nil && !defaults.bool(forKey: skippedKey)
    }

    public func skipFirstRecording() {
        defaults.set(true, forKey: skippedKey)
    }

    /// 启动时注册已保存的组合键。被别的应用占了就先不注册，设置里显示冲突。
    @discardableResult
    public func activate() -> Bool {
        guard let combo, registration == nil else { return registration != nil }
        registration = try? registrar.register(combo, handler: handler)
        return registration != nil
    }

    /// 录到一个新组合键。成功才替换并保存；失败时原绑定继续生效。
    public func record(_ new: HotKeyCombo) -> Outcome {
        guard !new.modifiers.intersection([.command, .option, .control]).isEmpty else { return .needsModifier }
        if new == combo, registration != nil { return .bound(new) }
        if HotKeyCombo.systemReserved.contains(new) { return .conflict(new, kept: combo) }
        // 先释放旧的再注册新的：同一个组合键重新录制时不会自己和自己冲突。失败再把旧的注册回去。
        registration = nil
        do {
            registration = try registrar.register(new, handler: handler)
        } catch {
            if let combo { registration = try? registrar.register(combo, handler: handler) }
            return .conflict(new, kept: combo)
        }
        combo = new
        defaults.set(try? JSONEncoder().encode(new), forKey: comboKey)
        defaults.removeObject(forKey: clearedKey)
        return .bound(new)
    }

    public func clear() {
        registration = nil
        combo = nil
        defaults.removeObject(forKey: comboKey)
        if defaultCombo != nil { defaults.set(true, forKey: clearedKey) }
    }

    /// 退出时注销系统热键；组合键和设置不变。
    public func deactivate() {
        registration = nil
    }
}
