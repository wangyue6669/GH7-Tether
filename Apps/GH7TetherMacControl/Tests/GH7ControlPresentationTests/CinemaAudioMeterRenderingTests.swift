import AppKit
import GH7MacControlKit
import GH7TetherCore
import SwiftUI
import XCTest
@testable import GH7ControlPresentation

final class CinemaAudioMeterRenderingTests: XCTestCase {
    @MainActor func testInactiveMacAudioFixtureLightsTheFirstSevenSegmentsInPNG() throws {
        let sample = GH7AudioLevel(leftLevel: 0, rightLevel: 0, leftPeak: 8, rightPeak: 6,
                                   leftDB: -15, rightDB: -18, scale: 25)
        let output = URL(fileURLWithPath: ProcessInfo.processInfo.environment["GH7_AUDIO_METER_PNG"]
                         ?? FileManager.default.temporaryDirectory.appendingPathComponent("gh7-mac-flow-audio.png").path)
        let inactive = try renderedFixture(sample, phase: .inactive)
        try XCTUnwrap(inactive.representation(using: .png, properties: [:])).write(to: output, options: .atomic)
        print("MAC_AUDIO_PNG=\(output.path)")
        try assertFirstSevenGreens(inactive, phase: "inactive")

        // Desktop phase can be stale even though the AppKit window is still visible.
        let background = try renderedFixture(sample, phase: .background)
        try assertFirstSevenGreens(background, phase: "background")
    }

    func testFlowDBSequenceAttacksInstantlyAndReleasesAtSixtySamplesPerSecond() throws {
        func sample(_ db: Int) -> Double {
            GH7AudioMeterBallistics.normalized(level: 0, peak: 0, db: db, scale: 25)
        }
        var meter = GH7AudioMeterBallistics(initialLevel: sample(-15))
        XCTAssertEqual(meter.level(at: 0), 33.0 / 48, accuracy: 1e-9)

        let quiet = try XCTUnwrap(meter.receive(sample(-28), at: 0.1))
        XCTAssertEqual(quiet.from, sample(-15), accuracy: 1e-9)
        XCTAssertEqual(quiet.to, 20.0 / 48, accuracy: 1e-9)
        XCTAssertEqual(meter.level(at: 0.2), sample(-15) - 0.12, accuracy: 1e-9)

        let attack = try XCTUnwrap(meter.receive(sample(-6), at: 0.25))
        XCTAssertEqual(attack.duration, 0)
        XCTAssertEqual(meter.level(at: 0.25), 42.0 / 48, accuracy: 1e-9)

        let release = try XCTUnwrap(meter.receive(sample(-48), at: 0.4))
        XCTAssertEqual(release.to, 0)
        let sequence = (0...60).map { meter.level(at: 0.4 + Double($0) / 60) }
        XCTAssertEqual(sequence[0], sample(-6))
        XCTAssertEqual(sequence[1], sample(-6) - 1.2 / 60, accuracy: 1e-9)
        XCTAssertTrue(zip(sequence, sequence.dropFirst()).allSatisfy { $0 >= $1 })
        XCTAssertEqual(sequence.last, 0)
    }

    @MainActor private func renderedFixture(_ sample: GH7AudioLevel, phase: ScenePhase) throws -> NSBitmapImageRep {
        let renderer = ImageRenderer(content: HStack(spacing: 12) {
            tile("AUDIO  ·  \(sample.decibels)", left: sample.leftMeterLevel, right: sample.rightMeterLevel)
            tile("静音参照", left: nil, right: nil)
        }
        .background(.black)
        .colorScheme(.dark)
        .environment(\.scenePhase, phase))
        renderer.scale = 2
        let image = try XCTUnwrap(renderer.cgImage)
        XCTAssertEqual(image.width, 672)
        XCTAssertEqual(image.height, 104)
        return NSBitmapImageRep(cgImage: image)
    }

    private func tile(_ title: String, left: Double?, right: Double?) -> some View {
        VStack(spacing: 4) {
            Text(title)
                .font(.system(size: 10, weight: .medium, design: .monospaced))
                .foregroundStyle(.white)
                .frame(height: 20)
            CinemaAudioMeterRows(left: left, right: right, rowSpacing: 4, rowHeight: 12, segmentSpacing: 3, labelColor: .white)
                .frame(height: 28)
        }
        .frame(width: 162)
    }

    private func assertFirstSevenGreens(_ bitmap: NSBitmapImageRep, phase: String) throws {
        for (channel, y) in [("L", 60), ("R", 92)] {
            let xCoordinates = (0..<7).map { 51 + 24 * $0 }
            let lit = try xCoordinates.map { try green(at: $0, y: y, in: bitmap) }
            let dim = try xCoordinates.map { try green(at: $0 + 348, y: y, in: bitmap) }
            let litMean = lit.reduce(0, +) / 7
            let dimMean = dim.reduce(0, +) / 7
            print(String(format: "MAC_AUDIO_PIXELS phase=%@ channel=%@ greenLit=%.3f greenDim=%.3f delta=%.3f",
                         phase, channel, litMean, dimMean, litMean - dimMean))
            XCTAssertGreaterThan(litMean - dimMean, 0.35)
            for (green, baseline) in zip(lit, dim) { XCTAssertGreaterThan(green - baseline, 0.35) }
        }
    }

    private func green(at x: Int, y: Int, in bitmap: NSBitmapImageRep) throws -> Double {
        let pixel = try XCTUnwrap(bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB))
        return Double(pixel.greenComponent)
    }
}
