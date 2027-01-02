import XCTest
@testable import PocketCore

final class PocketWidgetTests: XCTestCase {
    private func parse(_ json: String) -> WidgetSpec? { PocketWidget.parse(json) }

    // MARK: Reading a block

    func testAChartIsReadWithItsLinesAndTheChoiceOfWhichToShow() {
        let spec = parse(#"{"title":"销量","type":"chart","series":[{"label":"一月","values":[1,2.5]},{"label":"二月","values":[3]}]}"#)
        XCTAssertEqual(spec?.type, "chart")
        XCTAssertEqual(spec?.title, "销量")
        XCTAssertEqual(spec?.series, [WidgetSeries(label: "一月", values: [1, 2.5]), WidgetSeries(label: "二月", values: [3])])
        XCTAssertEqual(spec?.fields, [WidgetField(name: "数据系列", kind: "choice", initial: "一月", options: ["一月", "二月"])])
        XCTAssertEqual(spec?.sample, "销量")
        XCTAssertNil(parse(#"{"title":"空","type":"chart"}"#))
        XCTAssertNil(parse(#"{"title":"九条","type":"chart","series":[{"label":"1","values":[1]},{"label":"2","values":[1]},{"label":"3","values":[1]},{"label":"4","values":[1]},{"label":"5","values":[1]},{"label":"6","values":[1]},{"label":"7","values":[1]},{"label":"8","values":[1]},{"label":"9","values":[1]}]}"#))
    }

    func testAFieldIsOnlyKeptWhereItsBoundsAndOptionsHold() {
        let spec = parse(#"{"title":"预算","type":"form","sample":"每月 {n} 元，{on}","fields":[{"label":"n","type":"slider","min":10,"max":20,"value":99},{"label":"on","type":"switch","value":"true"},{"label":"档","type":"choice","options":["低","高"],"value":"中"},{"label":"名","type":"text","value":"小王"}]}"#)
        XCTAssertEqual(spec?.fields, [
            WidgetField(name: "n", kind: "slider", initial: "20", min: 10, max: 20),
            WidgetField(name: "on", kind: "switch", initial: "true"),
            WidgetField(name: "档", kind: "choice", initial: "低", options: ["低", "高"]),
            WidgetField(name: "名", kind: "text", initial: "小王"),
        ])
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"n","type":"slider","min":10,"max":10}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"n","type":"slider","min":-100001,"max":10}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"n","type":"slider","min":0,"max":100001}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"n","type":"slider","value":"x"}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"n","type":"rating"}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":" ","type":"text"}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"a","type":"choice","options":["only"]}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"a","type":"choice","options":["x","x"]}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[{"label":"a","type":"text"},{"label":"a","type":"switch"}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[]}"#))
        let many = (0..<13).map { #"{"label":"f\#($0)","type":"switch"}"# }.joined(separator: ",")
        XCTAssertNil(parse(#"{"title":"t","type":"form","fields":[\#(many)]}"#))
        XCTAssertNotNil(parse(#"{"title":"t","type":"panel","fields":[{"label":"a","type":"switch"}]}"#))
        XCTAssertEqual(parse(#"{"title":"t","type":"panel","fields":[{"label":"a","type":"text","value":123}]}"#)?.fields.first?.initial, "123")
    }

    func testAnimationGetsItsFadeAndSpeedControlsOnlyWhenItHasNone() {
        let plain = parse(#"{"title":"打字","type":"animation","sample":"你好"}"#)
        XCTAssertEqual(plain?.fields, [
            WidgetField(name: "渐显时长", kind: "slider", initial: "300", min: 40, max: 600),
            WidgetField(name: "输出速度", kind: "slider", initial: "42", min: 5, max: 120),
        ])
        XCTAssertEqual(plain?.sample, "你好")
        let own = parse(#"{"title":"打字","type":"animation","fields":[{"label":"速度","type":"slider","min":1,"max":10}]}"#)
        XCTAssertEqual(own?.fields, [WidgetField(name: "速度", kind: "slider", initial: "1", min: 1, max: 10)])
        XCTAssertEqual(own?.sample, "打字")
    }

    func testCompareAndWebAndVersionAreHeldToTheirRules() {
        let image = "data:image/png;base64,AAAA"
        XCTAssertNotNil(parse(#"{"title":"对比","type":"compare","images":["\#(image)","\#(image)"]}"#))
        XCTAssertNil(parse(#"{"title":"对比","type":"compare","images":["\#(image)"]}"#))
        XCTAssertNotNil(parse(#"{"title":"对比","type":"compare","fields":[{"label":"看","type":"choice","options":["前","后"]}]}"#))
        XCTAssertNil(parse(#"{"title":"对比","type":"compare"}"#))
        XCTAssertNil(parse(#"{"title":"图","type":"compare","images":["https://example.com/a.png","\#(image)"]}"#))
        XCTAssertNotNil(parse(#"{"title":"页","type":"web","html":"<p>hi</p>"}"#))
        XCTAssertNil(parse(#"{"title":"页","type":"web","html":"  "}"#))
        XCTAssertNil(parse(#"{"title":"页","type":"web","html":"<p>hi</p>","version":"2"}"#))
        XCTAssertNotNil(parse(#"{"title":"页","type":"web","html":"<p>hi</p>","version":1}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"plot"}"#))
        XCTAssertNil(parse("[]"))
        XCTAssertNil(parse("x"))
        XCTAssertNil(parse(#"{"title":"t","type":"web","html":"<p>"}"# + String(repeating: " ", count: 96_000)))
        let long = String(repeating: "a", count: 101)
        XCTAssertNil(parse(#"{"title":"\#(long)","type":"web","html":"x"}"#))
        XCTAssertNotNil(parse(#"{"title":"\#(String(repeating: "a", count: 100))","type":"web","html":"x"}"#))
    }

    func testSampleIsCutAt1024AndSeriesNumbersMustBeFiniteAndBounded() {
        let long = String(repeating: "字", count: 2000)
        XCTAssertEqual(parse(#"{"title":"t","type":"web","html":"x","sample":"\#(long)"}"#)?.sample.count, 1024)
        XCTAssertNil(parse(#"{"title":"t","type":"chart","series":[{"label":"A","values":[1,1e16]}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"chart","series":[{"label":"A","values":[]}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"chart","series":[{"label":"A","values":["x"]}]}"#))
        XCTAssertNil(parse(#"{"title":"t","type":"chart","series":[{"label":"","values":[1]}]}"#))
        let many = (0..<129).map { _ in "1" }.joined(separator: ",")
        XCTAssertNil(parse(#"{"title":"t","type":"chart","series":[{"label":"A","values":[\#(many)]}]}"#))
    }

    // MARK: Values and caption

    func testValuesKeepSavedChoicesWhereTheyStillHoldAndStayInBounds() {
        let spec = WidgetSpec(type: "form", title: "t", fields: [
            WidgetField(name: "n", kind: "slider", initial: "20", min: 10, max: 20),
            WidgetField(name: "on", kind: "switch", initial: "true"),
            WidgetField(name: "档", kind: "choice", initial: "低", options: ["低", "高"]),
            WidgetField(name: "名", kind: "text", initial: "小王"),
        ])
        XCTAssertEqual(spec.values(stored: nil), ["n": "20", "on": "true", "档": "低", "名": "小王"])
        XCTAssertEqual(spec.values(stored: ["n": "15", "on": "false", "档": "高", "名": "小李"]), ["n": "15", "on": "false", "档": "高", "名": "小李"])
        XCTAssertEqual(spec.values(stored: ["n": "99", "档": "中"]), ["n": "20", "on": "true", "档": "低", "名": "小王"])
        XCTAssertEqual(spec.values(stored: ["n": "x"]), ["n": "20", "on": "true", "档": "低", "名": "小王"])
    }

    func testCaptionListsTheTitleEachControlAndTheLineShown() {
        let chart = parse(#"{"title":"销量","type":"chart","series":[{"label":"一月","values":[1,2.5]},{"label":"二月","values":[3]}]}"#)!
        XCTAssertEqual(chart.caption(["数据系列": "二月"]), "销量\n数据系列: 二月\n3.0")
        let form = WidgetSpec(type: "form", title: "预算", fields: [
            WidgetField(name: "n", kind: "slider", initial: "20", min: 10, max: 20),
            WidgetField(name: "on", kind: "switch", initial: "true"),
        ])
        XCTAssertEqual(form.caption(["n": "15", "on": "false"]), "预算\nn: 15\non: false")
        XCTAssertEqual(form.caption(["n": "15"]), "预算\nn: 15\non: true")
    }

    func testKeyIsThePlaceThreadMessageAndIndexOfTheWidgetAsJson() {
        let owner = WidgetOwner(location: "/work/a", thread: ThreadKey(computer: "c1", store: "s1", thread: "t1"), message: "m1")
        XCTAssertEqual(owner.key(0), #"["/work/a","[\"c1\",\"s1\",\"t1\"]","m1","0"]"#)
        XCTAssertEqual(owner.key(2), #"["/work/a","[\"c1\",\"s1\",\"t1\"]","m1","2"]"#)
    }
}
