import Metal
import XCTest

final class MobileMetalContractTests: XCTestCase {
    func testOfflineShaderLibraryContainsGenieWaveformPeakingAndOpticalReveal() throws {
        guard let filename = ProcessInfo.processInfo.environment["GH7_OFFLINE_METAL_TEST_LIBRARY"] else {
            throw XCTSkip("Requires the offline verification library")
        }
        let device = try XCTUnwrap(MTLCreateSystemDefaultDevice())
        let library = try device.makeLibrary(URL: URL(fileURLWithPath: filename))
        XCTAssertEqual(Set(library.functionNames), [
            "menuGenie", "menuGenieSnapshot", "waveformAccumulate", "waveformResolve",
            "focusPeaking", "focusPeakingSnapshot", "cinemaOpticalReveal"
        ])
        XCTAssertNotNil(library.makeFunction(name: "cinemaOpticalReveal"))
        for name in ["menuGenieSnapshot", "waveformAccumulate", "waveformResolve", "focusPeakingSnapshot"] {
            let function = try XCTUnwrap(library.makeFunction(name: name))
            XCTAssertNoThrow(try device.makeComputePipelineState(function: function))
        }
    }
}
