import Foundation
import GH7TetherCore
import XCTest
@testable import GH7MacLabKit

final class M4RecipeTests: XCTestCase {
    private let templateNames = ["M4-R1-readonly-probe", "M4-C1-menu-open-close", "M4-C2-focus-drive"]
    private var package: URL {
        URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
    }
    private var round3: URL {
        package.deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Docs/GH7_TETHER_REAL_RUN_2026-11-26/round3-captured/extracted")
    }
    private func templateData(_ name: String) throws -> Data {
        try Data(contentsOf: package.appendingPathComponent("Recipes/\(name).json"))
    }
    private func template(_ name: String) throws -> RecipePlan {
        try LabJSON.decoder().decode(RecipePlan.self, from: templateData(name))
    }

    func testM4TemplatesShareColdStartAndRejectHardwareAuthorization() throws {
        let plans = try templateNames.map(template)
        let e4 = try template("E4")
        XCTAssertEqual(Set(plans.map(\.id)).count, plans.count)
        for plan in plans {
            try plan.validateTemplateShape()
            XCTAssertEqual(plan.status, e4.status)
            XCTAssertEqual(plan.expectedHostID, e4.expectedHostID)
            XCTAssertEqual(plan.expectedModel, e4.expectedModel)
            XCTAssertEqual(plan.expectedFirmware, e4.expectedFirmware)
            XCTAssertEqual(plan.expectedSerial, e4.expectedSerial)
            XCTAssertEqual(plan.expiresAt, e4.expiresAt)
            XCTAssertNotEqual(plan.id, e4.id)
            XCTAssertFalse(plan.stopOnFirstFrame)
            XCTAssertThrowsError(try plan.validateHardwareAuthorization(hostID: plan.expectedHostID,
                now: plan.expiresAt.addingTimeInterval(-120)))
            XCTAssertEqual(try LabJSON.encoder().encode(Array(plan.steps.prefix(5))),
                           try LabJSON.encoder().encode(Array(e4.steps.prefix(5))))
            XCTAssertEqual(try LabJSON.encoder().encode(Array(plan.steps.suffix(2))),
                           try LabJSON.encoder().encode(Array(e4.steps.suffix(2))))
        }
    }

    func testM4BudgetsAndCleanupsAreBoundedWithoutChangingM3BudgetRules() throws {
        func edited(_ name: String, _ update: (inout [String: Any]) -> Void) throws -> RecipePlan {
            var object = try XCTUnwrap(JSONSerialization.jsonObject(with: templateData(name)) as? [String: Any])
            update(&object)
            return try LabJSON.decoder().decode(RecipePlan.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let name = templateNames[0]
        try edited(name) {
            $0["totalSubmissionSeconds"] = 45
            $0["maxOrdinaryExchanges"] = 64
            $0["timeWindowMs"] = 30_000
        }.validateTemplateShape()
        for (key, value) in [("totalSubmissionSeconds", 46), ("maxOrdinaryExchanges", 65), ("timeWindowMs", 30_001)] {
            XCTAssertThrowsError(try edited(name) { $0[key] = value }.validateTemplateShape(), key)
        }
        XCTAssertThrowsError(try edited(name) { $0["experiment"] = "E4" }.validateTemplateShape())
        XCTAssertThrowsError(try edited(name) {
            var steps = $0["steps"] as! [[String: Any]]
            steps.swapAt(steps.count - 1, steps.count - 2)
            $0["steps"] = steps
        }.validateTemplateShape())
        for offset in [3, -2, -1] {
            XCTAssertThrowsError(try edited(name) {
                var steps = $0["steps"] as! [[String: Any]]
                steps[offset < 0 ? steps.count + offset : offset]["outPayloadHex"] = "00"
                $0["steps"] = steps
            }.validateTemplateShape())
        }
        XCTAssertNoThrow(try edited("E4") {
            $0["maxOrdinaryExchanges"] = 65
            $0["timeWindowMs"] = 30_001
        }.validateTemplateShape())
        XCTAssertThrowsError(try edited("E4") { $0["totalSubmissionSeconds"] = 31 }.validateTemplateShape())
    }

    func testM4OrdinaryControlBytesMatchSharedRecipesAndRequireIdentity() throws {
        let menu = try template(templateNames[1])
        let focus = try template(templateNames[2])
        let commands = try [GH7CommandRecipes.menu(open: true), GH7CommandRecipes.menu(open: false),
                            GH7CommandRecipes.focus(.nearSlow), GH7CommandRecipes.focus(.stop)]
        for (index, plan) in [menu, focus].enumerated() {
            var gate = RecipeCommandGate(plan: plan)
            let writes = plan.steps.filter { $0.opcode == 0x9416 }
            XCTAssertEqual(writes.count, 2)
            let first = try XCTUnwrap(writes.first)
            let command = try PTPCodec.command(opcode: 0x9416, transactionID: 2, parameters: first.parameters)
            XCTAssertThrowsError(try gate.admit(command: command, outData: first.outPayload()))
            let stop = try PTPCodec.command(opcode: 0x9412, transactionID: 3, parameters: [0x0d000011])
            XCTAssertThrowsError(try gate.admit(command: stop, outData: nil, cleanup: true))

            let identity = try PTPCodec.command(opcode: 0x1001, transactionID: 1)
            try gate.admit(command: identity, outData: nil)
            let info = try Data(contentsOf: round3.appendingPathComponent("blob-28-exchange-otherData.bin"))
            let ack = Data([12, 0, 0, 0, 3, 0, 1, 0x20, 1, 0, 0, 0])
            try gate.observe(command: identity, response: ack, inData: info, plan: plan.transportIdentityPlan)
            for (step, reference) in zip(writes, commands[(index * 2)..<(index * 2 + 2)]) {
                let payload = try XCTUnwrap(step.outPayload())
                XCTAssertEqual(step.parameters, reference.parameters)
                XCTAssertEqual(payload, reference.outData)
                let wire = try PTPCodec.command(opcode: 0x9416, transactionID: 2, parameters: step.parameters)
                XCTAssertThrowsError(try gate.admit(command: wire, outData: nil))
                XCTAssertThrowsError(try gate.admit(command: wire, outData: payload + Data([0])))
                XCTAssertThrowsError(try gate.admit(command: wire, outData: payload, cleanup: true))
                try gate.admit(command: wire, outData: payload)
                XCTAssertThrowsError(try gate.admit(command: wire, outData: payload))
            }
            XCTAssertNoThrow(try gate.admit(command: stop, outData: nil, cleanup: true))
        }
    }

    @MainActor func testM4SimulationsExportManifestBackedTLVAndEachJPEG() async throws {
        for name in templateNames {
            let plan = try template(name)
            let output = FileManager.default.temporaryDirectory.appendingPathComponent("m4-test-\(UUID())")
            defer { try? FileManager.default.removeItem(at: output) }
            let result = try await RecipeRunner.runSimulated(plan: plan,
                transport: SimulatedRecipeTransport(round3Root: round3), output: output)
            XCTAssertTrue(result.coverageComplete, "\(name): \(result.issues)")
            XCTAssertTrue(result.firstFrameDetected)
            XCTAssertTrue(result.stopConfirmed)
            XCTAssertEqual(result.requestAttempts, plan.steps.count)
            let manifest = try JSONDecoder().decode([String: String].self,
                from: Data(contentsOf: output.appendingPathComponent("SHA256.json")))
            var firstJPEG: Data?
            for (offset, step) in plan.steps.enumerated() {
                let index = offset + 1
                if let payload = try step.outPayload() {
                    let file = "request-\(index)-outData.bin"
                    let wire = try Data(contentsOf: output.appendingPathComponent(file))
                    XCTAssertEqual(try PTPCodec.uint32(wire, at: 0), UInt32(12 + payload.count))
                    XCTAssertEqual(try PTPCodec.uint16(wire, at: 4), 2)
                    XCTAssertEqual(try PTPCodec.uint16(wire, at: 6), 0x9416)
                    XCTAssertEqual(try PTPCodec.uint32(wire, at: 8), UInt32(index))
                    XCTAssertEqual(wire.dropFirst(12), payload)
                    XCTAssertEqual(manifest[file], LabJSON.sha(wire))
                }
                if step.opcode == 0x9706 {
                    let file = "request-\(index)-declared-image.jpg"
                    let image = try Data(contentsOf: output.appendingPathComponent(file))
                    let raw = try Data(contentsOf: output.appendingPathComponent("request-\(index)-inData.bin"))
                    XCTAssertEqual(image, LiveViewFrameParser.inspect(raw).frame?.imageData)
                    XCTAssertEqual(manifest[file], LabJSON.sha(image))
                    if firstJPEG == nil { firstJPEG = image }
                }
            }
            XCTAssertEqual(try Data(contentsOf: output.appendingPathComponent("declared-image.jpg")), firstJPEG)
            if plan.experiment == "M4-R1" {
                let probes = plan.steps.dropFirst(5).dropLast(2)
                XCTAssertTrue(probes.allSatisfy { [0x9706, 0x9402, 0x9414, 0x9107, 0x9108].contains($0.opcode) })
                XCTAssertFalse(manifest.keys.contains { $0.hasSuffix("-outData.bin") })
            }
        }
    }
}
