// N35：打印窗口（Things 0.9.1 的 File › Print：先开一个单独的窗口，左边预览，右边选印什么，再点 Print 打开系统的打印面板）。
// 选项和 Things 一样：范围（整个列表 / 选中的项）、备注（全部 / 最多 8 行 / 不打印）、字号。打完窗口自己关掉。

import AppKit
import ErrandCommands
import ErrandList
import ErrandStore

@MainActor
final class PrintWindowController: NSWindowController, NSWindowDelegate {
    enum Scope: String, CaseIterable { case entireList = "entire", selected }

    /// 执行一次打印；参数是任务、打印窗口、结束时的回调（打印或存成 PDF 了是 true，取消是 false）。
    typealias Runner = @MainActor (NSPrintOperation, NSWindow, @escaping @MainActor (Bool) -> Void) -> Void

    private let full: PrintDocument
    private let selection: Set<TaskID>
    private let printInfo: NSPrintInfo
    private let run: Runner
    private let localizer: Localizer
    /// 现在要印的内容（范围选好了以后的）。
    private(set) var content: PrintDocument
    private(set) var options = PrintOptions()
    let preview: PrintPreviewView
    let printButton = NSButton()
    let cancelButton = NSButton()
    private let pages = NSTextField(labelWithString: "")
    private var scopeMenu: NSPopUpButton!
    private var notesMenu: NSPopUpButton!
    private var sizeMenu: NSPopUpButton!
    /// 窗口关了：打完、取消、点了红色按钮。
    var onClose: (() -> Void)?

    /// 列表里有选中的项时才能只印它们。
    var canPrintSelection: Bool { !selection.isEmpty }
    var pageCount: Int { preview.layout.pageCount }

    init(document: PrintDocument, selection: Set<TaskID>, printInfo: NSPrintInfo = .shared, localizer: Localizer, run: @escaping Runner) {
        full = document
        content = document
        self.selection = selection
        self.printInfo = printInfo
        self.run = run
        self.localizer = localizer
        preview = PrintPreviewView(layout: PrintLayout(document: document, options: PrintOptions(), pageSize: printInfo.paperSize, scale: printInfo.scalingFactor))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 760, height: 620), styleMask: [.titled, .closable, .resizable],
                              backing: .buffered, defer: true)
        window.title = String(format: localizer["print.window_title"], document.title)
        window.isReleasedWhenClosed = false
        window.isRestorable = false
        window.collectionBehavior = [.fullScreenAuxiliary]
        window.contentMinSize = NSSize(width: 560, height: 400)
        super.init(window: window)
        window.delegate = self

        scopeMenu = popUp(Scope.allCases.map { localizer["print.scope.\($0.rawValue)"] }, #selector(scopeChanged))
        scopeMenu.autoenablesItems = false
        scopeMenu.item(at: 1)?.isEnabled = canPrintSelection
        notesMenu = popUp(PrintOptions.Notes.allCases.map { localizer["print.notes.\($0.rawValue)"] }, #selector(optionsChanged))
        sizeMenu = popUp(PrintOptions.TextSize.allCases.map { localizer["print.text_size.\($0.rawValue)"] }, #selector(optionsChanged))
        sizeMenu.selectItem(at: 1)
        let rows = [("print.scope", scopeMenu!), ("print.notes", notesMenu!), ("print.text_size", sizeMenu!)].map { key, menu -> [NSView] in
            menu.setAccessibilityLabel(localizer[key])
            return [NSTextField(labelWithString: localizer[key]), menu]
        }
        let grid = NSGridView(views: rows)
        grid.column(at: 0).xPlacement = .trailing
        grid.column(at: 1).xPlacement = .fill
        grid.rowAlignment = .firstBaseline
        grid.rowSpacing = 10
        grid.columnSpacing = 8

        for (button, title, key, action) in [(cancelButton, "print.cancel", "\u{1b}", #selector(cancel)),
                                             (printButton, "print.button", "\r", #selector(printNow))] {
            button.title = localizer[title]
            button.bezelStyle = .rounded
            button.keyEquivalent = key
            button.target = self
            button.action = action
        }
        pages.textColor = .secondaryLabelColor
        let scroll = NSScrollView()
        scroll.documentView = preview
        scroll.hasVerticalScroller = true
        scroll.backgroundColor = .underPageBackgroundColor
        let buttons = NSStackView(views: [cancelButton, printButton])
        let box = NSView()
        for view in [scroll, grid, pages, buttons] as [NSView] {
            view.translatesAutoresizingMaskIntoConstraints = false
            box.addSubview(view)
        }
        NSLayoutConstraint.activate([
            scroll.leadingAnchor.constraint(equalTo: box.leadingAnchor),
            scroll.topAnchor.constraint(equalTo: box.topAnchor),
            scroll.bottomAnchor.constraint(equalTo: box.bottomAnchor),
            scroll.trailingAnchor.constraint(equalTo: grid.leadingAnchor, constant: -20),
            grid.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -20),
            grid.topAnchor.constraint(equalTo: box.topAnchor, constant: 20),
            grid.widthAnchor.constraint(equalToConstant: 220),
            pages.topAnchor.constraint(equalTo: grid.bottomAnchor, constant: 14),
            pages.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            buttons.trailingAnchor.constraint(equalTo: grid.trailingAnchor),
            buttons.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -20),
        ])
        window.contentView = box
        // 预览的宽度跟着滚动区；它变了就重新算每一页的大小。
        scroll.contentView.postsFrameChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(previewResized), name: NSView.frameDidChangeNotification,
                                               object: scroll.contentView)
        window.layoutIfNeeded()
        update()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    private func popUp(_ titles: [String], _ action: Selector) -> NSPopUpButton {
        let menu = NSPopUpButton()
        menu.addItems(withTitles: titles)
        menu.target = self
        menu.action = action
        return menu
    }

    // MARK: 选项

    func choose(scope: Scope) {
        scopeMenu.selectItem(at: Scope.allCases.firstIndex(of: scope)!)
        scopeChanged()
    }

    func choose(notes: PrintOptions.Notes) {
        notesMenu.selectItem(at: PrintOptions.Notes.allCases.firstIndex(of: notes)!)
        optionsChanged()
    }

    @objc private func scopeChanged() {
        content = Scope.allCases[scopeMenu.indexOfSelectedItem] == .selected ? full.only(selection) : full
        update()
    }

    @objc private func optionsChanged() {
        options = PrintOptions(notes: PrintOptions.Notes.allCases[notesMenu.indexOfSelectedItem],
                               textSize: PrintOptions.TextSize.allCases[sizeMenu.indexOfSelectedItem])
        update()
    }

    private func update() {
        preview.layout = PrintLayout(document: content, options: options, pageSize: printInfo.paperSize, scale: printInfo.scalingFactor)
        pages.stringValue = pageCount == 1 ? localizer["print.one_page"] : String(format: localizer["print.pages"], pageCount)
        preview.setAccessibilityLabel(String(format: localizer["print.preview"], pages.stringValue))
    }

    @objc private func previewResized() { preview.fit() }

    // MARK: 按钮

    @objc private func printNow() {
        guard let window else { return }
        run(PrintPagesView.operation(for: content, options: options, printInfo: printInfo), window) { [weak self] printed in
            if printed { self?.close() }
        }
    }

    @objc private func cancel() { close() }

    func windowWillClose(_ notification: Notification) {
        onClose?()
        onClose = nil
    }

    // MARK: 系统打印面板

    /// 平时的 `Runner`：系统的打印面板，挂在打印窗口上（左下角的 PDF 菜单也在那里）。
    static func runWithPanel(_ operation: NSPrintOperation, in window: NSWindow, done: @escaping @MainActor (Bool) -> Void) {
        let finish = PrintFinish(done)
        operation.runModal(for: window, delegate: finish, didRun: #selector(PrintFinish.printOperationDidRun(_:success:contextInfo:)),
                           contextInfo: Unmanaged.passRetained(finish).toOpaque())
    }
}

/// NSPrintOperation 结束时回调一个对象的方法；它靠 contextInfo 活到那时候。
private final class PrintFinish: NSObject {
    private let done: @MainActor (Bool) -> Void

    init(_ done: @escaping @MainActor (Bool) -> Void) { self.done = done }

    @MainActor
    @objc func printOperationDidRun(_ operation: NSPrintOperation, success: Bool, contextInfo: UnsafeMutableRawPointer) {
        Unmanaged<PrintFinish>.fromOpaque(contextInfo).release()
        done(success)
    }
}
