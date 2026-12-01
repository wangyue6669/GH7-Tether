import Foundation
import AppKit
/// Executed only by explicit --offline-app-audit. No real approval is generated.
@MainActor public enum OfflineAppAudit {
    public private(set) static var started = false
    public static func run() async throws {
        guard !started else { return }; started = true
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("GH7MacLab-offline-app-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        guard MacUSBTransport.constructionCount == 0 else { throw LabError.rejected("Unexpected transport construction before offline audit") }
        try SigningPreflight.validateOwnExecutable()
        let value: [String:Any] = ["id":"11111111-1111-1111-1111-111111111111", "status":"UNAPPROVED", "plan":"mac-baseline-single-frame-v1", "expectedHostID":"OFFLINE_ONLY",
            "expectedModel":"DC-GH7", "expectedFirmware":"1.8", "expectedSerial":"000000000000000000XFR2409230005", "authorizationNote":"OFFLINE REJECTION TEST, NOT HARDWARE PERMISSION", "expiresAt":"1970-01-01T00:00:00Z", "totalSubmissionSeconds":30]
        let file=directory.appendingPathComponent("UNAPPROVED-test.json")
        try JSONSerialization.data(withJSONObject:value,options:[.prettyPrinted,.sortedKeys]).write(to:file)
        let runner=LabHardwareRunner();var rejection: String?
        do { try await runner.run(planURL:file,outputDirectory:directory,onImage:{_ in},onStatus:{_ in}) }
        catch { rejection=String(describing:error) }
        guard rejection != nil, MacUSBTransport.constructionCount == 0 else { throw LabError.rejected("Unapproved entry did not fail before hardware creation") }
        var previewValue=value
        previewValue["plan"]="mac-m2d-preview60-v1"
        previewValue["coldStartEvidenceSHA256"]=""
        previewValue["policy"]=["durationSeconds":60,"maximumRequests":600,"minimumRequestInterval":0.1,
            "maximumConsecutiveSoftFailures":10,"maximumSoftFailureSeconds":2]
        let previewFile=directory.appendingPathComponent("UNAPPROVED-preview.json")
        try JSONSerialization.data(withJSONObject:previewValue,options:[.prettyPrinted,.sortedKeys]).write(to:previewFile)
        let previewRunner=LabContinuousRunner(mailbox:PreviewMailbox());var previewRejected=false
        do { try await previewRunner.run(planURL:previewFile,outputDirectory:directory,onStatus:{_ in}) }
        catch { previewRejected=true }
        guard previewRejected, MacUSBTransport.constructionCount == 0 else { throw LabError.rejected("Unapproved preview reached hardware") }
        let bootIdentity=try LabMachine.bootSessionID()
        var comparisonValue=value
        comparisonValue["plan"]="mac-m2c2-aa2bc-single-frame-v1";comparisonValue["groupID"]="22222222-2222-2222-2222-222222222222"
        comparisonValue["stage"]="A";comparisonValue["expectedHostBootSessionID"]=bootIdentity
        comparisonValue["expectedAppSHA256"]=String(repeating:"a",count:64)
        comparisonValue["operatorConditionsConfirmed"]=false;comparisonValue["operatorColdStartConfirmed"]=false
        comparisonValue["operatorSameCameraPowerCycleConfirmed"]=false
        comparisonValue["targetFrameDelaySeconds"]=0.229;comparisonValue["maximumLatenessSeconds"]=0.030
        comparisonValue["idleWaitSeconds"]=0
        let comparisonFile=directory.appendingPathComponent("UNAPPROVED-comparison.json")
        try JSONSerialization.data(withJSONObject:comparisonValue,options:[.prettyPrinted,.sortedKeys]).write(to:comparisonFile)
        var comparisonRejected=false
        do { try await LabHardwareRunner().run(planURL:comparisonFile,outputDirectory:directory,onImage:{_ in},onStatus:{_ in}) }
        catch { comparisonRejected=true }
        guard comparisonRejected, MacUSBTransport.constructionCount == 0 else { throw LabError.rejected("Unapproved comparison reached hardware") }
        try await OfflineUISmoke.run(output:directory.appendingPathComponent("SYNTHETIC-UI"))
        try await OfflinePreviewSmoke.run(output:directory.appendingPathComponent("SYNTHETIC-CONTINUOUS"))
        let result: [String:Any] = ["origin":"SIGNED_APP_OFFLINE_AUDIT_NOT_CAMERA", "bundleID":Bundle.main.bundleIdentifier ?? "NONE",
            "pid":ProcessInfo.processInfo.processIdentifier, "signatureGatePassed":true, "unapprovedHardwareEntryRejected":true,
            "unapprovedContinuousEntryRejected":previewRejected,"twoSyntheticFramesOffscreenDrawn":true,
            "unapprovedComparisonEntryRejected":comparisonRejected,"hostBootIdentityReadable":!bootIdentity.isEmpty,
            "rejection":rejection!, "transportInstances":MacUSBTransport.constructionCount, "hardwareRequests":0,
            "nativeWindowCount":NSApplication.shared.windows.count, "photosAPIInvoked":false, "tccAuthorizationRequested":false,
            "photoUsageDescriptionPresent":Bundle.main.object(forInfoDictionaryKey:"NSPhotoLibraryUsageDescription") != nil]
        try JSONSerialization.data(withJSONObject:result,options:[.prettyPrinted,.sortedKeys]).write(to:directory.appendingPathComponent("app-audit.json"))
        print("SIGNED_APP_OFFLINE_AUDIT_PATH="+directory.path);fflush(stdout)
    }
}
