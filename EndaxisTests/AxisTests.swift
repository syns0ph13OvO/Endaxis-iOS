import XCTest
@testable import Endaxis

final class AxisTests: XCTestCase {
    func testPowerAndExactEventAdvanceInOrder() {
        var engine = AxisEngine(
            names: ["甲", "乙", "丙", "丁"],
            steps: [.power(1), .action(.skill, slot: 0)]
        )
        XCTAssertEqual(engine.update(power: 0).current, "需 1 格技力")
        XCTAssertEqual(engine.update(power: 1).current, "甲·技能")

        let wrong = engine.update(events: [DetectionEvent(kind: .skill, slot: 1)], power: 1)
        XCTAssertEqual(wrong.current, "甲·技能")
        XCTAssertEqual(wrong.status, "非当前操作，未推进")

        let complete = engine.update(events: [DetectionEvent(kind: .skill, slot: 0)], power: 1)
        XCTAssertTrue(engine.isComplete)
        XCTAssertEqual(complete.current, "本轮完成")
    }

    func testCompletionIgnoresLaterEvents() {
        var engine = AxisEngine(names: ["甲", "乙", "丙", "丁"], steps: [.action(.link, slot: 0)])
        _ = engine.update(events: [DetectionEvent(kind: .link, slot: 0)], power: nil)
        let state = engine.update(events: [DetectionEvent(kind: .skill, slot: 0)], power: 3)
        XCTAssertEqual(state.current, "本轮完成")
        XCTAssertEqual(state.progress, "完成")
    }

    func testShareRoundTripAndTamperDetection() throws {
        let names = ["甲", "乙", "丙", "丁"]
        let steps = [AxisStep.power(2), .action(.ultimate, slot: 0)]
        let code = try ShareCodec.encode(names: names, steps: steps)
        let decoded = try ShareCodec.decode(code)
        XCTAssertEqual(decoded.names, names)
        XCTAssertEqual(decoded.steps.map(\.kind), steps.map(\.kind))
        XCTAssertEqual(decoded.steps.map(\.amount), steps.map(\.amount))

        let tampered = String(code.dropLast()) + (code.last == "a" ? "b" : "a")
        XCTAssertThrowsError(try ShareCodec.decode(tampered))
    }
}
