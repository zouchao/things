// N42b：小组件的配置意图。appintentsmetadataprocessor 明确要求 WidgetConfigurationIntent 的
// 每个 @Parameter 都是可选类型（非可选它会警告，系统按可选解码）；这里把这条规则和
// 「没选过就画今天、不筛标签」一起钉住。

import AppIntents
import Foundation
import ErrandStore
import XCTest
@testable import ErrandWidgets

@available(macOS 14.0, *)
final class WidgetConfigurationTests: XCTestCase {
    /// 没设过的参数读出 nil；非可选的实体参数一读就 trap，所以类型必须是 `IntentParameter<Optional<…>>`。
    /// `plus` 是带编译期默认值的枚举，读出来永远是 .inbox，不在此列（下一个测试钉住）。
    func testTheListAndTagParametersAreOptional() {
        let config = ErrandWidgetConfiguration()
        let params = Dictionary(uniqueKeysWithValues: Mirror(reflecting: config).children
            .compactMap { child in child.label.map { ($0.trimmingCharacters(in: CharacterSet(charactersIn: "_")), child.value) } })
        XCTAssertEqual(Set(params.keys), ["list", "tag", "plus"])
        for name in ["list", "tag"] {
            let type = String(describing: type(of: params[name]!))
            XCTAssertTrue(type.contains("Optional<"),
                          "\(name) 是 \(type)；WidgetConfigurationIntent 的实体参数必须是可选的")
        }
    }

    func testAFreshConfigurationShowsTodayWithoutATagFilter() {
        let config = ErrandWidgetConfiguration()
        XCTAssertEqual(config.selection.key, WidgetSelection.standard.key)
        XCTAssertEqual(config.selection.view, .today)
        XCTAssertNil(config.selection.tag)
        XCTAssertEqual(config.plus, .inbox)
    }

    func testTheChosenListAndTagBecomeTheSelection() {
        let config = ErrandWidgetConfiguration()
        config.list = WidgetListEntity(id: "project:p1", title: "Pack")
        config.tag = WidgetTagEntity(id: "t1", title: "Errands")
        XCTAssertEqual(config.selection.view.description, "project:p1")
        XCTAssertEqual(config.selection.tag, "t1")
        XCTAssertEqual(config.selection.key, "project:p1#t1")
    }

    func testTheNoFilterTagMeansNoFilter() {
        let config = ErrandWidgetConfiguration()
        config.list = WidgetListEntity(id: "upcoming", title: "Upcoming")
        config.tag = .noFilter
        XCTAssertEqual(config.selection.view, .upcoming)
        XCTAssertNil(config.selection.tag)
    }

    func testAnUnknownListKeyFallsBackToToday() {
        let config = ErrandWidgetConfiguration()
        config.list = WidgetListEntity(id: "project:deleted", title: "project:deleted")
        XCTAssertEqual(config.selection.view, ViewID(key: "project:deleted") ?? .today)
        config.list = WidgetListEntity(id: "nonsense", title: "nonsense")
        XCTAssertEqual(config.selection.view, .today)
    }

    func testThePlusChoiceMapsToTheButton() {
        let config = ErrandWidgetConfiguration()
        config.plus = .hidden
        XCTAssertEqual(config.plus.button, .hidden)
        config.plus = .list
        XCTAssertEqual(config.plus.button, .list)
    }
}