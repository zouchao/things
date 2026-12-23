// 快速添加并自动填充（T18、ui-design §7：⌃⌥Space）：按下时读最前面的应用，把内容填进快速添加面板。
// - Safari / Chrome / Edge：网页标题作标题，网址放进备注（Apple Events，需要用户在「自动化」里允许）；
// - 其他应用：辅助功能读得到选中文字时，选中文字作标题；
// - 都读不到：备注里写上应用名。
// 权限不够时一律退回空面板加一行提示，从不阻塞、从不弹系统授权框之外的东西。
// 规则（AutofillResolver）是纯 Swift，读系统的部分在 AutofillReading 后面，测试用替身，不发 Apple Event。

import AppKit
import ApplicationServices

/// 填进面板的内容；`hint` 是面板底部的一行说明（读不到时说明原因）。
public struct AutofillContent: Equatable, Sendable {
    public var title: String
    public var notes: String
    public var hint: String?

    public init(title: String = "", notes: String = "", hint: String? = nil) {
        self.title = title
        self.notes = notes
        self.hint = hint
    }

    public var draft: QuickAddDraft { QuickAddDraft(title: title, notes: notes) }
}

/// 最前面的应用。
public struct FrontmostApp: Equatable, Sendable {
    public var bundleID: String
    public var name: String

    public init(bundleID: String, name: String) {
        self.bundleID = bundleID
        self.name = name
    }
}

public enum AutofillFailure: Error, Equatable, Sendable {
    /// 用户没有允许 Daybook 控制这个应用（errAEEventNotPermitted），或者辅助功能未授权。
    case notPermitted
    /// 应用没有回答、没有打开的窗口等。
    case unavailable
}

/// 读系统：最前面的应用、浏览器当前页、选中文字。
@MainActor
public protocol AutofillReading: AnyObject {
    func frontmostApp() -> FrontmostApp?
    func browserPage(bundleID: String) -> Result<(title: String, url: String), AutofillFailure>
    func selectedText() -> Result<String, AutofillFailure>
}

/// 一行提示的文案，由应用本地化。
public struct AutofillTexts: Sendable {
    public var browserNotPermitted: @Sendable (String) -> String = { "没有权限读取 \($0) 的网页：在 系统设置 › 隐私与安全性 › 自动化 中允许 Daybook" }
    public var browserUnavailable: @Sendable (String) -> String = { "没有读到 \($0) 的当前网页" }
    public var from: @Sendable (String) -> String = { "来自 \($0)" }

    public init() {}
}

@MainActor
public struct AutofillResolver {
    /// 用 Apple Events 读当前页的浏览器。
    public static let browsers: Set<String> = ["com.apple.Safari", "com.google.Chrome", "com.microsoft.edgemac"]

    public let reader: AutofillReading
    public let texts: AutofillTexts
    /// 自己（在 Daybook 里按下时不填任何东西）。
    public let ownBundleID: String?

    public init(reader: AutofillReading, texts: AutofillTexts = AutofillTexts(),
                ownBundleID: String? = Bundle.main.bundleIdentifier) {
        self.reader = reader
        self.texts = texts
        self.ownBundleID = ownBundleID
    }

    public func resolve() -> AutofillContent {
        guard let app = reader.frontmostApp(), app.bundleID != ownBundleID else { return AutofillContent() }
        if Self.browsers.contains(app.bundleID) {
            switch reader.browserPage(bundleID: app.bundleID) {
            case .success(let page):
                let title = page.title.trimmingCharacters(in: .whitespacesAndNewlines)
                return AutofillContent(title: title.isEmpty ? page.url : title, notes: page.url)
            case .failure(.notPermitted):
                return AutofillContent(hint: texts.browserNotPermitted(app.name))
            case .failure(.unavailable):
                return AutofillContent(hint: texts.browserUnavailable(app.name))
            }
        }
        if case .success(let text) = reader.selectedText() {
            let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !line.isEmpty {
                // 标题只取第一行，其余（多行选中）放进备注。
                let lines = line.split(separator: "\n", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
                let rest = lines.count > 1 ? lines[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
                return AutofillContent(title: lines[0], notes: rest.isEmpty ? texts.from(app.name) : rest + "\n\n" + texts.from(app.name))
            }
        }
        return AutofillContent(notes: texts.from(app.name))
    }
}

/// 真实系统：NSWorkspace、NSAppleScript、辅助功能 API。辅助功能未授权时不提示授权，直接当作读不到。
@MainActor
public final class SystemAutofillReader: AutofillReading {
    public init() {}

    public func frontmostApp() -> FrontmostApp? {
        guard let app = NSWorkspace.shared.frontmostApplication, let id = app.bundleIdentifier else { return nil }
        return FrontmostApp(bundleID: id, name: app.localizedName ?? id)
    }

    public func browserPage(bundleID: String) -> Result<(title: String, url: String), AutofillFailure> {
        let source: String
        switch bundleID {
        case "com.apple.Safari":
            source = """
            with timeout of 2 seconds
              tell application id "com.apple.Safari" to return {name, URL} of current tab of front window
            end timeout
            """
        default:
            source = """
            with timeout of 2 seconds
              tell application id "\(bundleID)" to return {title, URL} of active tab of front window
            end timeout
            """
        }
        var error: NSDictionary?
        guard let result = NSAppleScript(source: source)?.executeAndReturnError(&error) else {
            let code = (error?[NSAppleScript.errorNumber] as? Int) ?? 0
            // 读不到时记下系统给的错误号和说明：权限、窗口、超时各是不同的号，排查时要看。
            let message = (error?[NSAppleScript.errorMessage] as? String) ?? ""
            FileHandle.standardError.write(Data("daybook: autofill \(bundleID) failed \(code) \(message)\n".utf8))
            // -1743 errAEEventNotPermitted：用户拒绝了「自动化」；-1744 需要用户同意但现在不能问。
            return .failure(code == -1743 || code == -1744 ? .notPermitted : .unavailable)
        }
        guard result.numberOfItems == 2, let title = result.atIndex(1)?.stringValue, let url = result.atIndex(2)?.stringValue
        else { return .failure(.unavailable) }
        return .success((title, url))
    }

    public func selectedText() -> Result<String, AutofillFailure> {
        guard AXIsProcessTrusted() else { return .failure(.notPermitted) }
        let system = AXUIElementCreateSystemWide()
        var focused: CFTypeRef?
        guard AXUIElementCopyAttributeValue(system, kAXFocusedUIElementAttribute as CFString, &focused) == .success,
              let element = focused, CFGetTypeID(element) == AXUIElementGetTypeID()
        else { return .failure(.unavailable) }
        var selected: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element as! AXUIElement, kAXSelectedTextAttribute as CFString, &selected) == .success,
              let text = selected as? String
        else { return .failure(.unavailable) }
        return .success(text)
    }
}
