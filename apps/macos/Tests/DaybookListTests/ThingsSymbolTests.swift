// J1：Things 官方符号（docs/things-reference/symbols/*.svg）。SVG 作为 DaybookList 的资源打包，
// 运行时把单条 path 解析成 CGPath 画（不靠 NSImage 读 SVG）。彩色的用自己的颜色 token，
// #414750 的单色符号（领域、项目、截止日、重复、When）是模板图，由用的地方按 Theme token 着色。
// 不需要屏幕：画进位图里取像素。

import AppKit
import DaybookCommands
import XCTest
@testable import DaybookList

@MainActor
final class ThingsSymbolTests: XCTestCase {
    private func srgb(_ color: NSColor, _ appearance: NSAppearance.Name) -> NSColor {
        var out = color
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance { out = color.usingColorSpace(.sRGB)! }
        return out
    }

    /// 画进 32×32 的位图，返回位图（行从上往下数）。
    private func render(_ image: NSImage, _ appearance: NSAppearance.Name) -> NSBitmapImageRep {
        let side = 32
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                   samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB,
                                   bytesPerRow: 0, bitsPerPixel: 0)!
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
        NSAppearance(named: appearance)!.performAsCurrentDrawingAppearance {
            image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        }
        NSGraphicsContext.restoreGraphicsState()
        return rep
    }

    /// 符号里一个肯定被填上的点（SVG 坐标，y 向下），用路径自己判断。
    private func insidePoint(_ symbol: ThingsSymbol) throws -> (x: Int, y: Int) {
        let path = symbol.path
        for y in stride(from: 4, through: 28, by: 1) {
            for x in stride(from: 4, through: 28, by: 1) {
                let around = [(-0.6, -0.6), (0.6, -0.6), (-0.6, 0.6), (0.6, 0.6), (0, 0)]
                if around.allSatisfy({ path.contains(CGPoint(x: Double(x) + 0.5 + $0.0, y: Double(y) + 0.5 + $0.1),
                                                     using: symbol.fillRule) }) {
                    return (x, y)
                }
            }
        }
        throw XCTSkip("no solid pixel in \(symbol)")
    }

    func testEverySymbolLoadsFromTheBundledSVG() {
        XCTAssertEqual(ThingsSymbol.allCases.map(\.rawValue).sorted(),
                       ["anytime", "area", "deadline", "evening", "inbox", "logbook", "project", "repeat", "someday",
                        "today", "upcoming", "when"])
        for symbol in ThingsSymbol.allCases {
            let box = symbol.path.boundingBoxOfPath
            XCTAssertFalse(symbol.path.isEmpty, "\(symbol) has a path")
            XCTAssertGreaterThan(box.width, 18, "\(symbol) fills most of the 32×32 box: \(box)")
            XCTAssertGreaterThan(box.height, 18, "\(symbol): \(box)")
            XCTAssertGreaterThanOrEqual(box.minX, 0, "\(symbol): \(box)")
            XCTAssertLessThanOrEqual(box.maxX, 32, "\(symbol): \(box)")
            XCTAssertGreaterThanOrEqual(box.minY, 0, "\(symbol): \(box)")
            XCTAssertLessThanOrEqual(box.maxY, 32, "\(symbol): \(box)")
        }
    }

    func testThePathParserHandlesTheSVGShorthand() throws {
        // 相对坐标、省略的命令、紧挨的负号和小数点（「1.5-2」「.5.5」）、H / V / S。
        let path = try XCTUnwrap(SVGPath.parse("m2 2h10v10h-10z M20 20l4 0 0 4-4 0z m1.5.5c1 0 1 1 1 1s0 1-1 1"))
        let box = path.boundingBoxOfPath
        XCTAssertEqual(box.minX, 2, accuracy: 0.001)
        XCTAssertEqual(box.minY, 2, accuracy: 0.001)
        XCTAssertEqual(box.maxX, 24, accuracy: 0.001)
        XCTAssertEqual(box.maxY, 24, accuracy: 0.001)
        XCTAssertTrue(path.contains(CGPoint(x: 7, y: 7)))
        XCTAssertTrue(path.contains(CGPoint(x: 22, y: 22)))
        XCTAssertFalse(path.contains(CGPoint(x: 15, y: 15)))
        XCTAssertNil(SVGPath.parse("m 1 1 a 2 2 0 0 1 3 3"), "arcs are not in the Things symbols: refuse instead of guessing")
    }

    func testColourfulSymbolsUseTheirTokensAndTheMonochromeOnesAreTemplates() {
        let colourful: [(ThingsSymbol, NSColor)] = [
            (.inbox, Theme.listInbox), (.today, Theme.listToday), (.upcoming, Theme.listUpcoming),
            (.anytime, Theme.listAnytime), (.someday, Theme.listSomeday), (.logbook, Theme.listLogbook),
            (.evening, Theme.evening),
        ]
        for (symbol, token) in colourful {
            XCTAssertEqual(symbol.color, token, "\(symbol)")
            XCTAssertFalse(symbol.image(size: 16).isTemplate, "\(symbol) keeps its colour")
            XCTAssertNotEqual(srgb(token, .aqua), srgb(token, .darkAqua), "\(symbol) has a dark value")
        }
        for symbol in [ThingsSymbol.area, .project, .deadline, .repeat, .when] {
            XCTAssertNil(symbol.color, "\(symbol) is tinted where it is used")
            XCTAssertTrue(symbol.image(size: 16).isTemplate, "\(symbol): contentTintColor tints it")
        }
    }

    func testTheOfficialColoursInLightMode() {
        // docs/things-reference/README.md §「Official Things symbols」
        let official: [(NSColor, UInt32)] = [
            (Theme.listInbox, 0x1BADF8), (Theme.listToday, 0xFFD400), (Theme.listUpcoming, 0xFF3370),
            (Theme.listAnytime, 0x39A89D), (Theme.listSomeday, 0xCCBF7E), (Theme.listLogbook, 0x4CBF60),
            (Theme.evening, 0x80A4D6),
        ]
        for (token, hex) in official {
            XCTAssertEqual(srgb(token, .aqua), Theme.rgb(hex), "\(token)")
        }
    }

    func testAColourfulSymbolDrawsInTheColourOfTheCurrentAppearance() throws {
        for symbol in ThingsSymbol.allCases where symbol.color != nil {
            let (x, y) = try insidePoint(symbol)
            let image = symbol.image(size: 32)
            for appearance in [NSAppearance.Name.aqua, .darkAqua] {
                let pixel = render(image, appearance).colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
                let want = srgb(symbol.color!, appearance)
                XCTAssertGreaterThan(pixel.alphaComponent, 0.9, "\(symbol) is painted at \(x),\(y)")
                XCTAssertEqual(pixel.redComponent, want.redComponent, accuracy: 0.03, "\(symbol) \(appearance.rawValue)")
                XCTAssertEqual(pixel.greenComponent, want.greenComponent, accuracy: 0.03, "\(symbol) \(appearance.rawValue)")
                XCTAssertEqual(pixel.blueComponent, want.blueComponent, accuracy: 0.03, "\(symbol) \(appearance.rawValue)")
            }
        }
    }

    func testATintedImageDrawsInTheTokenOfTheCurrentAppearance() throws {
        let (x, y) = try insidePoint(.deadline)
        let image = ThingsSymbol.deadline.image(size: 32, tint: Theme.deadlineIcon)
        XCTAssertFalse(image.isTemplate)
        let light = render(image, .aqua).colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        let dark = render(image, .darkAqua).colorAt(x: x, y: y)!.usingColorSpace(.sRGB)!
        XCTAssertEqual(light.redComponent, srgb(Theme.deadlineIcon, .aqua).redComponent, accuracy: 0.03)
        XCTAssertEqual(dark.redComponent, srgb(Theme.deadlineIcon, .darkAqua).redComponent, accuracy: 0.03)
        XCTAssertNotEqual(light, dark)
        // 背景是透明的：角上没画
        XCTAssertLessThan(render(image, .aqua).colorAt(x: 0, y: 0)!.alphaComponent, 0.05)
    }

    func testImagesCarryTheirSymbolForTestsAndScreenReaders() {
        let image = ThingsSymbol.evening.image(size: 14)
        XCTAssertEqual(ThingsSymbol.symbol(of: image), .evening)
        XCTAssertEqual(image.size, NSSize(width: 14, height: 14))
        XCTAssertEqual(ThingsSymbol.symbol(of: ThingsSymbol.repeat.image(size: 12, tint: Theme.repeatArrow)), .repeat)
        XCTAssertNil(ThingsSymbol.symbol(of: NSImage(systemSymbolName: "star.fill", accessibilityDescription: nil)))
        XCTAssertNil(ThingsSymbol.symbol(of: nil))
    }

    func testSFSymbolNamesUsedByTheDatePanelMapToThingsSymbols() {
        XCTAssertEqual(ThingsSymbol(systemName: "star.fill"), .today)
        XCTAssertEqual(ThingsSymbol(systemName: "moon.fill"), .evening)
        XCTAssertEqual(ThingsSymbol(systemName: "archivebox.fill"), .someday)
        XCTAssertEqual(ThingsSymbol(systemName: "calendar"), .upcoming)
        XCTAssertEqual(ThingsSymbol(systemName: "flag.fill"), .deadline)
        XCTAssertEqual(ThingsSymbol(systemName: "tray.full"), .anytime)
        XCTAssertNil(ThingsSymbol(systemName: "chevron.left"), "arrows and + stay SF Symbols")
        XCTAssertNil(ThingsSymbol(systemName: "plus"))
    }
}
