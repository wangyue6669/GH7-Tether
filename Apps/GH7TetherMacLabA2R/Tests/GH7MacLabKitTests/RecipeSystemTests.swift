import XCTest
import Foundation
import GH7TetherCore
@testable import GH7MacLabKit

final class RecipeSystemTests:XCTestCase{
 func recipes()->URL{URL(fileURLWithPath:#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Recipes")}
 func plan(_ n:String)throws->RecipePlan{try LabJSON.decoder().decode(RecipePlan.self,from:Data(contentsOf:recipes().appendingPathComponent(n+".json")))}
 func tmp(_ n:String)->URL{FileManager.default.temporaryDirectory.appendingPathComponent("m3-recipe-"+n+UUID().uuidString)}
 func testTemplatesParseAndAreNeverApproved()throws{
  for n in ["E2","E3","E4","E5","E6"]{
   let p=try plan(n);try p.validateTemplateShape();XCTAssertNotEqual(p.status,"HUMAN_APPROVED");XCTAssertLessThan(p.expiresAt,Date())
   XCTAssertEqual(p.expectedHostID,"REPLACE_WITH_HOST_ID");XCTAssertThrowsError(try p.validateHardwareAuthorization(hostID:"ANY"))
  }
 }
 @MainActor func testE6SimulatedRound3FirstFrameAndJournal()async throws{
  let root=URL(fileURLWithPath:(ProcessInfo.processInfo.environment["GH7_CAPTURE_ROOT"] ?? ""))
  let out=tmp("e6");let r=try await RecipeRunner.runSimulated(plan:plan("E6"),transport:SimulatedRecipeTransport(round3Root:root),output:out)
  XCTAssertTrue(r.firstFrameDetected);XCTAssertEqual(r.requestAttempts,11)
  let obs=try JSONSerialization.jsonObject(with:Data(contentsOf:out.appendingPathComponent("observation.json"))) as![String:Any]
  XCTAssertEqual(obs["coverageComplete"] as? Bool,true)
  XCTAssertTrue(FileManager.default.fileExists(atPath:out.appendingPathComponent("SHA256.json").path))
  let r1=try JSONSerialization.jsonObject(with:Data(contentsOf:out.appendingPathComponent("request-1.json"))) as![String:Any]
  XCTAssertEqual(r1["responseCode"] as? Int,0x201e)
  let r7=try JSONSerialization.jsonObject(with:Data(contentsOf:out.appendingPathComponent("request-7.json"))) as![String:Any]
  let r9=try JSONSerialization.jsonObject(with:Data(contentsOf:out.appendingPathComponent("request-9.json"))) as![String:Any]
  let startToGet=(r9["submittedUptime"] as! Double)-(r7["sdkEntryUptime"] as! Double)
  XCTAssertEqual(startToGet,0.426,accuracy:0.030)
  let r4=try JSONSerialization.jsonObject(with:Data(contentsOf:out.appendingPathComponent("request-4.json"))) as![String:Any]
  XCTAssertEqual(r4["responseParameters"] as? [Int],[0x00010001])
  XCTAssertEqual(try Data(contentsOf:out.appendingPathComponent("request-4-response.bin")).count,16)
 }
 @MainActor func testBudgetExhaustionRejectsOrdinaryButCleanupCompletes()async throws{
  var obj=try JSONSerialization.jsonObject(with:Data(contentsOf:recipes().appendingPathComponent("E6.json"))) as![String:Any]
  obj["maxOrdinaryExchanges"]=3;let data=try JSONSerialization.data(withJSONObject:obj)
  let p=try LabJSON.decoder().decode(RecipePlan.self,from:data)
  let root=URL(fileURLWithPath:(ProcessInfo.processInfo.environment["GH7_CAPTURE_ROOT"] ?? ""))
  let out=tmp("budget");let r=try await RecipeRunner.runSimulated(plan:p,transport:SimulatedRecipeTransport(round3Root:root),output:out)
  XCTAssertEqual(r.requestAttempts,5)
  XCTAssertFalse(r.firstFrameDetected)
  XCTAssertTrue(r.stopConfirmed)
  let c4=try Data(contentsOf:out.appendingPathComponent("request-4-command.bin"));let c5=try Data(contentsOf:out.appendingPathComponent("request-5-command.bin"))
  XCTAssertEqual(try PTPCodec.uint16(c4,at:6),0x9412);XCTAssertEqual(try PTPCodec.uint32(c4,at:12),0x0d000011)
  XCTAssertEqual(try PTPCodec.uint16(c5,at:6),0x9705);XCTAssertEqual(try PTPCodec.uint32(c5,at:12),0x800500f1)
  let names=try FileManager.default.contentsOfDirectory(atPath:out.path)
  XCTAssertTrue(names.contains("request-4-response.bin"));XCTAssertTrue(names.contains("request-5-response.bin"))
  XCTAssertTrue(names.contains("SHA256.json"));XCTAssertFalse(names.contains("request-6-command.bin"))
  let logs=names.filter{$0.hasPrefix("log-")}.sorted().compactMap{try? JSONSerialization.jsonObject(with:Data(contentsOf:out.appendingPathComponent($0))) as? [String:Any]}
  XCTAssertTrue(logs.contains{$0["phase"] as? String=="recipe.budgetExhausted"})
  XCTAssertTrue(logs.contains{$0["phase"] as? String=="session.close.confirmed"})
  XCTAssertEqual(logs.last?["phase"] as? String,"terminal")
  let terminalFields=logs.last?["fields"] as? [String:String]
  XCTAssertEqual(terminalFields?["frameworkClosed"],"true");XCTAssertEqual(terminalFields?["physicalPending"],"false")
 }
 func testRecipeGateKeepsCleanupAdmissibleAfterIdentityFailure()throws{
  let p=try plan("E4");var gate=RecipeCommandGate(plan:p)
  let vendor=try PTPCodec.command(opcode:0x9102,transactionID:1,parameters:[0x00010001])
  XCTAssertThrowsError(try gate.admit(command:vendor,outData:nil))
  let stop=try PTPCodec.command(opcode:0x9412,transactionID:2,parameters:[0x0d000011])
  let off=try PTPCodec.command(opcode:0x9705,transactionID:3,parameters:[0x800500f1])
  XCTAssertThrowsError(try gate.admit(command:stop,outData:nil))
  XCTAssertThrowsError(try gate.admit(command:off,outData:nil))
  XCTAssertNoThrow(try gate.admit(command:stop,outData:nil,cleanup:true))
  XCTAssertNoThrow(try gate.admit(command:off,outData:nil,cleanup:true))
  XCTAssertThrowsError(try gate.admit(command:off,outData:nil,cleanup:true))
  XCTAssertThrowsError(try gate.admit(command:off,outData:Data([1]),cleanup:true))
 }

 @MainActor func testE4TemplateReplaysWinningTimingAndCleanup() async throws {
  let p = try plan("E4")
  let frames = p.steps.filter { $0.opcode == 0x9706 }
  XCTAssertEqual(p.steps[4].delayBeforeMs, 500)
  XCTAssertEqual(frames.first?.delayBeforeMs, 426)
  XCTAssertFalse(frames.dropFirst().isEmpty)
  XCTAssertTrue(frames.dropFirst().allSatisfy { $0.delayBeforeMs == 250 })
  XCTAssertTrue(frames.allSatisfy { $0.expectedResponseCodes == [0x2001, 0x2019] })
  XCTAssertTrue(p.steps[1...3].allSatisfy { $0.failurePolicy == .skip && !$0.cleanupStep })
  let root = recipes().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
   .appendingPathComponent("Docs/GH7_TETHER_REAL_RUN_2026-11-26/round3-captured/extracted")
  let out = tmp("e4")
  defer { try? FileManager.default.removeItem(at: out) }
  let result = try await RecipeRunner.runSimulated(plan: p, transport: SimulatedRecipeTransport(round3Root: root), output: out)
  XCTAssertTrue(result.firstFrameDetected)
  XCTAssertTrue(result.stopConfirmed)
  XCTAssertTrue(result.coverageComplete)
  XCTAssertEqual(result.requestAttempts, 8)
 }

 @MainActor func testE4DelayRespectsRecipeTimeWindowAndCooperativeStop() async throws {
  let root = recipes().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
   .appendingPathComponent("Docs/GH7_TETHER_REAL_RUN_2026-11-26/round3-captured/extracted")
  var object = try XCTUnwrap(JSONSerialization.jsonObject(
   with: Data(contentsOf: recipes().appendingPathComponent("E4.json"))) as? [String: Any])
  object["timeWindowMs"] = 100
  let bounded = try LabJSON.decoder().decode(RecipePlan.self, from: JSONSerialization.data(withJSONObject: object))
  let timedOut = tmp("e4-window"), stopped = tmp("e4-stop")
  defer {
   try? FileManager.default.removeItem(at: timedOut)
   try? FileManager.default.removeItem(at: stopped)
  }
  let result = try await RecipeRunner.runSimulated(plan: bounded, transport: SimulatedRecipeTransport(round3Root: root), output: timedOut)
  XCTAssertLessThan(result.ordinarySubmissions, 5)
  XCTAssertTrue(result.stopConfirmed)
  XCTAssertFalse(result.firstFrameDetected)

  var stopRequested = false
  let signal = Task { @MainActor in
   while !FileManager.default.fileExists(atPath: stopped.appendingPathComponent("request-4.json").path) {
    do { try await Task.sleep(for: .milliseconds(5)) } catch { return }
   }
   stopRequested = true
  }
  defer { signal.cancel() }
  let stoppedResult = try await RecipeRunner.runSimulated(plan: plan("E4"),
   transport: SimulatedRecipeTransport(round3Root: root), output: stopped, shouldStop: { stopRequested })
  XCTAssertEqual(stoppedResult.ordinarySubmissions, 4)
  XCTAssertEqual(stoppedResult.requestAttempts, 6)
  XCTAssertTrue(stoppedResult.stopConfirmed)
  XCTAssertTrue(stoppedResult.aborted)
  XCTAssertFalse(stoppedResult.firstFrameDetected)
 }

 @MainActor func testUnexpectedResponseAbortSkipsOrdinaryButCleanupRuns()async throws{
  var obj=try JSONSerialization.jsonObject(with:Data(contentsOf:recipes().appendingPathComponent("E2.json"))) as![String:Any]
  var steps=obj["steps"] as![[String:Any]];steps[1]["expectedResponseCodeHexes"]=["2002"];obj["steps"]=steps
  let p=try LabJSON.decoder().decode(RecipePlan.self,from:JSONSerialization.data(withJSONObject:obj))
  let root=URL(fileURLWithPath:(ProcessInfo.processInfo.environment["GH7_CAPTURE_ROOT"] ?? ""))
  let out=tmp("unexpected");let r=try await RecipeRunner.runSimulated(plan:p,transport:SimulatedRecipeTransport(round3Root:root),output:out)
  XCTAssertEqual(r.requestAttempts,4);XCTAssertFalse(r.firstFrameDetected);XCTAssertTrue(r.stopConfirmed);XCTAssertTrue(r.aborted);XCTAssertEqual(r.issues.count,1)
  let c3=try Data(contentsOf:out.appendingPathComponent("request-3-command.bin"))
  XCTAssertEqual(try PTPCodec.uint16(c3,at:6),0x9412)
 }

 @MainActor func testCancellationDuringDelayStillRunsCleanup()async throws{
  var obj=try JSONSerialization.jsonObject(with:Data(contentsOf:recipes().appendingPathComponent("E2.json"))) as![String:Any]
  var steps=obj["steps"] as![[String:Any]];steps[2]["delayBeforeMs"]=1000;obj["steps"]=steps
  let p=try LabJSON.decoder().decode(RecipePlan.self,from:JSONSerialization.data(withJSONObject:obj))
  let root=URL(fileURLWithPath:(ProcessInfo.processInfo.environment["GH7_CAPTURE_ROOT"] ?? ""))
  let out=tmp("cancel")
  let task=Task{@MainActor in try await RecipeRunner.runSimulated(plan:p,transport:SimulatedRecipeTransport(round3Root:root),output:out)}
  try await Task.sleep(for:.milliseconds(150));task.cancel()
  let r=try await task.value
  XCTAssertFalse(r.firstFrameDetected)
  XCTAssertTrue(r.stopConfirmed,"stop \(r.stopConfirmed) requests \(r.requestAttempts) issues \(r.issues)")
  XCTAssertTrue(r.aborted,"aborted \(r.aborted) requests \(r.requestAttempts) issues \(r.issues)")
  XCTAssertEqual(r.requestAttempts,4)
  XCTAssertTrue(r.issues.contains{$0.contains("cancelled")},"issues \(r.issues)")
 }

 @MainActor func testCleanupTransportFailureIsRecordedWithoutFabricatingStopSuccess()async throws{
  let root=URL(fileURLWithPath:(ProcessInfo.processInfo.environment["GH7_CAPTURE_ROOT"] ?? ""))
  let transport=try SimulatedRecipeTransport(round3Root:root);transport.failingRequestNumbers=[10]
  let r=try await RecipeRunner.runSimulated(plan:plan("E6"),transport:transport,output:tmp("cleanup-failure"))
  XCTAssertEqual(r.requestAttempts,11)
  XCTAssertFalse(r.stopConfirmed)
  XCTAssertTrue(r.issues.contains{$0.contains("request 10 failed")},"issues \(r.issues)")
 }

 @MainActor func testOutPayloadIsAdmittedAndExportedAsWireDataContainer()async throws{
  var obj=try JSONSerialization.jsonObject(with:Data(contentsOf:recipes().appendingPathComponent("E2.json"))) as![String:Any]
  var steps=obj["steps"] as![[String:Any]];steps[0]["outPayloadHex"]="01020304";obj["steps"]=steps
  let p=try LabJSON.decoder().decode(RecipePlan.self,from:JSONSerialization.data(withJSONObject:obj))
  var gate=RecipeCommandGate(plan:p);let cmd=try PTPCodec.command(opcode:0x1001,transactionID:1)
  XCTAssertNoThrow(try gate.admit(command:cmd,outData:Data([1,2,3,4])))
  let root=URL(fileURLWithPath:(ProcessInfo.processInfo.environment["GH7_CAPTURE_ROOT"] ?? ""))
  let out=tmp("outpayload");_=try await RecipeRunner.runSimulated(plan:p,transport:SimulatedRecipeTransport(round3Root:root),output:out)
  let wire=try Data(contentsOf:out.appendingPathComponent("request-1-outData.bin"))
  XCTAssertEqual(wire.count,16);XCTAssertEqual(try PTPCodec.uint16(wire,at:4),2);XCTAssertEqual(try PTPCodec.uint16(wire,at:6),0x1001)
  XCTAssertEqual(wire.suffix(4),Data([1,2,3,4]))
 }

}
