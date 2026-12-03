import XCTest
@testable import GH7MacControlKit

final class GH7AIResponseParserTests: XCTestCase {
    private let allowed: [GH7AIParameter: [UInt32]] = [.iso: [320, 400], .peaking: [0, 1]]

    func testPlainAndFencedJSONProduceSameTypedAdjustment() throws {
        let json = """
        {"items":[{"index":1,"severity":"high","title":"高光过曝","advice":"调低补光。",
          "region":{"x":0.125,"y":0.25,"width":0.5,"height":0.25},"cameraAction":{"parameter":"iso","value":400}}]}
        """
        let plain = try GH7AIResponseParser.parse(json, allowedValues: allowed)
        let fenced = try GH7AIResponseParser.parse("```json\n\(json)\n```", allowedValues: allowed)
        XCTAssertEqual(plain, fenced)
        let item = try XCTUnwrap(plain.items.first)
        XCTAssertEqual(item.region, GH7AINormalizedBox(x: 0.125, y: 0.25, width: 0.5, height: 0.25))
        XCTAssertEqual(item.cameraAction, GH7AICameraAdjustment(parameter: .iso, value: 400))
    }

    func testClampsAndDropsInvalidRegionsAndStopsAtThreeUniqueItems() throws {
        let json = """
        {"items":[
          {"index":0,"severity":"high","title":"无效","advice":"忽略"},
          {"index":2,"severity":"medium","title":"这一段很长很长很长很长绝对超过十六个中文字符","advice":"调光。",
            "region":{"x":-0.125,"y":0.75,"width":0.5,"height":0.5}},
          {"index":2,"severity":"low","title":"重复","advice":"忽略"},
          {"index":1,"severity":"low","title":"构图","advice":"移机。",
            "region":{"x":0.5,"y":0.25,"width":0.0001,"height":0.5}},
          {"index":3,"severity":"high","title":"布光","advice":"收窄主光。",
            "region":{"x":true,"y":0,"width":1,"height":1}},
          {"index":4,"severity":"high","title":"越限","advice":"忽略"}]}
        """
        let result = try GH7AIResponseParser.parse(json, allowedValues: allowed)
        XCTAssertEqual(result.items.map(\.index), [1, 2, 3])
        XCTAssertNil(result.items[0].region)
        XCTAssertEqual(result.items[1].region, GH7AINormalizedBox(x: 0, y: 0.75, width: 0.375, height: 0.25))
        XCTAssertNil(result.items[2].region)
        XCTAssertEqual(result.items[1].title.count, 16)
    }

    func testUnsafeActionsDropWithoutDiscardingAdvice() throws {
        let rejected = [
            #"{"parameter":"formatCard","value":1}"#,
            #"{"parameter":"record","value":1}"#,
            #"{"parameter":"powerOff","value":1}"#,
            #"{"parameter":"iso","value":10000}"#,
            #"{"parameter":"iso","value":"400"}"#,
            #"{"parameter":"iso","value":-1}"#,
            #"{"parameter":"iso","value":400.1}"#,
            #"{"parameter":"iso","value":400,"opcode":4107}"#,
            #"{"parameter":"peaking","value":true}"#,
            #"{"parameter":"peaking","value":2}"#
        ]
        for action in rejected {
            let json = """
            {"items":[{"index":1,"severity":"high","title":"高光","advice":"调低补光。","cameraAction":\(action)}]}
            """
            let item = try XCTUnwrap(GH7AIResponseParser.parse(json, allowedValues: allowed).items.first)
            XCTAssertNil(item.cameraAction, action)
            XCTAssertEqual(item.advice, "调低补光。")
        }
        XCTAssertThrowsError(try GH7AIResponseParser.parse("not JSON", allowedValues: allowed))
        XCTAssertTrue(try GH7AIResponseParser.parse(#"{"items":[]}"#, allowedValues: allowed).items.isEmpty)
    }
}
