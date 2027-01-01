// 从 Mac 的 Swift 原实现导出对照基准，C# 的 MacParityTests / TextMatchTests 逐行比对。
// Mac 的 KeyDispatcher、MacKeymap、TextMatch 或命令目录改了之后重跑（在仓库根目录，需要 macOS）：
//
//   S=apps/macos/Sources/ErrandCommands; F=apps/windows/Errand.App.Tests/Fixtures; T=$(mktemp -d)
//   swiftc -swift-version 6 -parse-as-library -o "$T/dump" $S/{Localizer,CommandCatalog,KeyDispatcher,MacKeymap,TextMatch}.swift \
//     $F/dump-mac-commands.swift && ERRAND_COMMANDS_DIR=$S "$T/dump" $F
//
// mac-dispatch.tsv      命令、Mac 主键位、在 8 种焦点下的分派结果（收件箱，选中 1 项）
// mac-availability.tsv  命令、在各种列表／选中数／选中内容下的禁用原因（- 表示可用）
// mac-fold.tsv          BMP 里折叠后有变化的每个字符、折叠结果（十六进制码点）
// mac-match.tsv         标题、查询、两者的折叠结果、是否匹配（前四列是十六进制码点）

import Foundation

/// SwiftPM 的 Bundle.module 在这里不存在，换成按目录读同一批 JSON。
extension Foundation.Bundle {
    static let module = Bundle(path: ProcessInfo.processInfo.environment["ERRAND_COMMANDS_DIR"]!)!
}

@main
struct Dump {
    static func main() throws {
        let out = URL(fileURLWithPath: CommandLine.arguments[1])
        func write(_ name: String, _ lines: [String]) throws {
            try (lines.joined(separator: "\n") + "\n").write(to: out.appendingPathComponent(name), atomically: true, encoding: .utf8)
        }
        let catalog = CommandCatalog.shared, keymap = MacKeymap.standard
        let dispatcher = KeyDispatcher(catalog: catalog, keymap: keymap)

        let focuses: [(String, FocusContext)] = [
            ("list", .init(view: .inbox, selectionCount: 1)),
            ("sidebar", .init(view: .inbox, selectionCount: 1, listFocused: false)),
            ("text", .init(view: .inbox, selectionCount: 1, isTextEditing: true)),
            ("text_outside_list", .init(view: .inbox, selectionCount: 1, listFocused: false, isTextEditing: true)),
            ("composing", .init(view: .inbox, selectionCount: 1, isTextEditing: true, isComposing: true)),
            ("popover", .init(view: .inbox, selectionCount: 1, popover: .move)),
            ("popover_text", .init(view: .inbox, selectionCount: 1, isTextEditing: true, popover: .quickFind)),
            ("popover_composing", .init(view: .inbox, selectionCount: 1, isTextEditing: true, isComposing: true, popover: .quickFind)),
        ]
        var lines = [(["command", "mac_key"] + focuses.map(\.0)).joined(separator: "\t")]
        for binding in keymap.bindings {
            let chord = binding.chords[0]
            let cells = binding.isGlobal ? focuses.map { _ in "global" }
                : focuses.map { describe(dispatcher.dispatch(KeyPress(key: chord.key, modifiers: chord.modifiers), in: $0.1)) }
            lines.append(([binding.commandID, chord.display] + cells).joined(separator: "\t"))
        }
        try write("mac-dispatch.tsv", lines)

        var contexts: [(String, FocusContext)] = []
        for view in ListKind.allCases {
            for count in [0, 1, 3] { contexts.append(("\(view)/\(count)", .init(view: view, selectionCount: count))) }
            contexts.append(("\(view)/1/copied", .init(view: view, selectionCount: 1, pasteboardHasItems: true)))
            var notes = FocusContext(view: view, selectionCount: 1)
            notes.selectionIsAllNotes = true
            contexts.append(("\(view)/1/notes", notes))
        }
        func flagged(_ name: String, _ set: (inout FocusContext) -> Void) {
            var c = FocusContext(view: .inbox, selectionCount: 1)
            set(&c)
            contexts.append(("inbox/1/\(name)", c))
        }
        flagged("repeat_copy") { $0.repeatUnavailable = .repeatCopy }
        flagged("inside_repeating_project") { $0.repeatUnavailable = .insideRepeatingProject }
        flagged("quick_entry") { $0.isQuickEntryOpen = true }
        flagged("templates") { $0.selectionIsAllTemplates = true }
        flagged("to_project") { $0.canConvertToProject = true }
        flagged("to_note") { $0.canConvertToNote = true }
        flagged("nothing_to_print") { $0.hasNothingToPrint = true }
        lines = [(["command"] + contexts.map(\.0)).joined(separator: "\t")]
        for spec in catalog.commands {
            lines.append(([spec.id] + contexts.map { dispatcher.disabledReason(for: spec.id, in: $0.1)?.rawValue ?? "-" }).joined(separator: "\t"))
        }
        try write("mac-availability.tsv", lines)

        lines = []
        for value in UInt32(0x20)...0xFFFD {
            guard let scalar = UnicodeScalar(value) else { continue }
            let folded = TextMatch.fold(String(scalar)).unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ")
            if folded != String(value, radix: 16) { lines.append("\(String(value, radix: 16))\t\(folded)") }
        }
        try write("mac-fold.tsv", lines)

        // 组合记号、假名浊点、字素边界：单个字符扫不出来的。
        let pairs: [(String, String)] = [
            ("Weekly STANDUP", "ｓｔａｎｄｕｐ"), ("修登录超时", "登录"), ("ÉCOLE", "ecole"), ("  Teams  ", "ＴＥＡＭＳ"), ("日历", "日程"),
            ("ＪＩＲＡ-12", "jira-1"), ("　全角，标点！", "全角,标点!"), ("Straße", "STRASSE"), ("İstanbul", "istanbul"), ("ıI", "ii"),
            ("caf\u{65}\u{301}", "café"), ("a\u{338}b", "ab"), ("中\u{301}", "中"), ("Ё Й", "е и"), ("Ά Σας", "α σασ"), ("đồng ờ", "ong"),
            ("カレンダー", "ｶﾚﾝﾀﾞｰ"), ("ｶﾚﾝﾀﾞｰ", "カレンダ"), ("カレンダー", "カレンタ"), ("ガ", "カ"), ("が", "か"), ("か\u{3099}", "が"), ("パパ", "ﾊﾟ"),
            ("한국어", "한국"), ("한국어", "\u{1112}\u{1161}\u{11AB}"), ("नी", "न"), ("مُ", "م"), ("ไทย้", "ไทย"), ("שָׁלוֹם", "שלום"),
            ("👍🏽 ok", "👍"), ("👩‍👩‍👧 家", "👩"), ("👩‍👩‍👧 家", "家"), ("🇨🇳", "🇨"), ("x\u{200D}y", "x"), ("a\r\nb", "\n"), ("ﬁle ŉ", "file"),
            ("abc", ""), ("", ""), ("", "a"),
        ]
        func hex(_ s: String) -> String { s.unicodeScalars.map { String($0.value, radix: 16) }.joined(separator: " ") }
        lines = pairs.map { title, query in
            let needle = TextMatch.fold(query)
            return [hex(title), hex(query), hex(TextMatch.fold(title)), hex(needle), TextMatch.matches(title, needle) ? "yes" : "no"].joined(separator: "\t")
        }
        try write("mac-match.tsv", lines)
    }

    static func describe(_ result: DispatchResult) -> String {
        switch result {
        case .composing: "composing"
        case .text: "text"
        case .popover: "popover"
        case .list: "list"
        case .perform(let id, let layer): "perform \(id) \(layer.rawValue)"
        case .disabled(let id, let reason): "disabled \(id) \(reason.rawValue)"
        case .typeTravel(let text): "type_travel \(text)"
        case .unhandled: "unhandled"
        }
    }
}
