import GH7TetherCore
import CoreGraphics
import Foundation
import XCTest
@testable import GH7MobilePresentation

final class MobileCinemaLayoutTests: XCTestCase {
    func testLandscapeRailsAndCameraSafeArea() {
        let phone = MobileCinemaLayout(tablet: false, leadingInset: 59, trailingInset: 59)
        XCTAssertEqual([phone.leadingInset, phone.bezelWidth, phone.hudHeight, phone.dockHeight,
                        phone.cameraRailWidth, phone.navigatorRailWidth], [59, 30, 40, 48, 48, 44])
        let pad = MobileCinemaLayout(tablet: true)
        XCTAssertEqual([pad.bezelWidth, pad.hudHeight, pad.dockHeight, pad.cameraRailWidth, pad.navigatorRailWidth],
                       [30, 48, 60, 54, 50])
    }

    func testFittedFrameExcludesLetterboxingFromFocus() throws {
        let layout = MobileCinemaLayout(tablet: false)
        let fit = layout.fittedImage(in: CGSize(width: 640, height: 400), frame: CGSize(width: 1280, height: 720))
        XCTAssertEqual(fit, CGRect(x: 0, y: 20, width: 640, height: 360))
        XCTAssertNil(layout.focus(at: CGPoint(x: 40, y: 10), in: fit))
        let center = try XCTUnwrap(layout.focus(at: CGPoint(x: 320, y: 200), in: fit))
        XCTAssertEqual(center.x, 500)
        XCTAssertEqual(center.y, 500)
    }

    func testFourDistinctHeroEndpointsAndMinimalLinkValue() {
        XCTAssertEqual(Set(MobileCinemaHero.allCases.map(\.rawValue)),
                       ["redOrb", "cameraGlyph", "connectBattery", "transport"])
        XCTAssertEqual(MobileCinemaTransport.cable.symbol, "cable.connector")
        XCTAssertEqual(MobileCinemaTransport.wifi.symbol, "wifi")
        XCTAssertEqual([960, 720, 544, 360].map { MobileCinemaTransport.quality(forHeight: $0) },
                       ["720p", "720p", "540p", "360p"])
        XCTAssertEqual(MobileCinemaTransport.latency(35.7), "36 ms")
        XCTAssertEqual(MobileCinemaTransport.latency(.infinity), "—")
    }

    func testFormatIdentityIgnoresVideoAndTelemetryChanges() {
        typealias Identity = MobileFormatPanelIdentity<[UInt16], UInt32>
        func presentation(frameNumber: Int, fps: Double, filter: UInt32 = 2_997) -> Identity {
            let snapshot = (jpegBytes: 16_000 + frameNumber, fps: fps, catalog: [UInt16(145)], filter: filter)
            return Identity(catalog: snapshot.catalog, filter: snapshot.filter, switching: false,
                            notice: nil, summary: "5.8K", recording: false)
        }
        let initial = presentation(frameNumber: 0, fps: 29.9)
        for frame in 1...30 {
            XCTAssertEqual(initial, presentation(frameNumber: frame, fps: 29 + Double(frame) / 30))
        }
        XCTAssertNotEqual(initial, presentation(frameNumber: 31, fps: 30, filter: .max))
    }

    func testShutterReadoutMechanicalDetentsAndHonestMeter() {
        XCTAssertEqual(MobileCinemaText.shutterSpeed(100_000), "1/100")
        XCTAssertEqual(MobileCinemaText.shutterSpeed(0x8000_0000 | 1_500), "1.5″")
        XCTAssertEqual(MobileCinemaText.shutterSpeed(.max), "—")

        let choices: [UInt32] = [18, 20, 24, 28, 35]
        let dial = CinemaExposureDial(choices: choices, selected: 24)
        var motion = CinemaBarrelMotion(index: dial.index(of: 24))
        motion.preview(3.3, count: choices.count)
        XCTAssertEqual(motion.snap(using: dial), 28)
        XCTAssertEqual(CinemaBarrelMotion.projection(delta: 1.5).y, 0)
        XCTAssertEqual(dial.step(.previous), 20)
        XCTAssertEqual(MobileLinkHealth.litSegments(pressure: 0.36), 4)
        XCTAssertEqual(MobileLinkHealth.litSegments(pressure: .nan), 0)
        XCTAssertEqual(MobileLinkHealth.reserves(remaining: 400, reference: 800), 0.5)
    }
}

extension MobileCinemaLayoutTests {
    func testPhoneUsesCompactDialWithoutChangingTabletDimensions() {
        let compact = MobileDialDimensions(compact: true)
        XCTAssertEqual([compact.maximumWidth, compact.opticalGauge, compact.divider, compact.track,
                        compact.labelType, compact.baseline, compact.needle],
                       [376, 40, 34, 54, 22, 42, 13])
        let tablet = MobileDialDimensions(compact: false)
        XCTAssertEqual([tablet.maximumWidth, tablet.opticalGauge, tablet.divider, tablet.track],
                       [492, 54, 46, 74])
    }

    func testLaserPathsRunFromRightThroughBothCornersToLeftMidpoint() {
        let box = CGRect(x: 10, y: 20, width: 100, height: 40)
        let paths = MobileLaserGeometry.vertices(in: box)
        XCTAssertEqual(paths, [
            [.init(x: 108.75, y: 40), .init(x: 108.75, y: 21.25),
             .init(x: 11.25, y: 21.25), .init(x: 11.25, y: 40)],
            [.init(x: 108.75, y: 40), .init(x: 108.75, y: 58.75),
             .init(x: 11.25, y: 58.75), .init(x: 11.25, y: 40)]
        ])
    }

    func testGenieUsesShaderOnlyBetweenSettledEndpointsAndWithFullMotion() {
        XCTAssertEqual(MobileGenieTiming.duration(opening: true), 0.48)
        XCTAssertEqual(MobileGenieTiming.duration(opening: false), 0.42)
        XCTAssertTrue(MobileGenieTiming.usesShader(progress: MobileGenieTiming.showcase, reducedMotion: false))
        XCTAssertFalse(MobileGenieTiming.usesShader(progress: MobileGenieTiming.showcase, reducedMotion: true))
        XCTAssertFalse(MobileGenieTiming.usesShader(progress: 0, reducedMotion: false))
        XCTAssertFalse(MobileGenieTiming.usesShader(progress: 1, reducedMotion: false))
    }
}

extension MobileCinemaLayoutTests {
    func testDialGlideBoundsFlingAndCompressesOvershoot() throws {
        for origin in [12.0, 12.2, 12.5, 12.9] {
            for projected in [-2400.0, 2400.0] {
                let coast = try XCTUnwrap(CinemaBarrelMotion.glideTravel(from: origin, projectedPoints: projected))
                let position = CinemaBarrelMotion.glidePosition(start: origin, projectedTravel: coast, elapsed: 2)
                XCTAssertLessThanOrEqual(abs(position - origin), 2.5)
                XCTAssertLessThanOrEqual(abs(position.rounded() - origin), 2.5)
            }
        }
        XCTAssertNil(CinemaBarrelMotion.glideTravel(from: 12.2, projectedPoints: 43.9))
        XCTAssertEqual(CinemaBarrelMotion.rubberBand(8, maximum: 12), 8)
        let one = CinemaBarrelMotion.rubberBand(13, maximum: 12) - 12
        let ten = CinemaBarrelMotion.rubberBand(22, maximum: 12) - 12
        XCTAssertLessThan(one, ten)
        XCTAssertLessThan(ten, 0.66)
        XCTAssertEqual(CinemaBarrelMotion.rubberBand(-10, maximum: 12), -ten, accuracy: 1e-12)
    }
}

extension MobileCinemaLayoutTests {
    func testFramingGuideCyclesThroughFourModes() {
        let guide = CinemaGuide.off
        XCTAssertEqual(guide.next, .thirds)
        XCTAssertEqual(guide.next.next, .scope)
        XCTAssertEqual(guide.next.next.next, .safe)
        XCTAssertEqual(guide.next.next.next.next, .off)
    }

    func testFramingGuideAreasPreserveCenterAndCreateCorrectCurtains() {
        let frame = CGRect(x: 20, y: 30, width: 160, height: 90)
        let scope = CinemaGuide.scope.area(in: frame)
        XCTAssertEqual(scope.width, frame.width, accuracy: 1e-10)
        XCTAssertEqual(scope.width / scope.height, 2.39, accuracy: 1e-10)
        XCTAssertEqual(scope.midY, frame.midY, accuracy: 1e-10)
        XCTAssertEqual(scope.minY - frame.minY, frame.maxY - scope.maxY, accuracy: 1e-10)
        XCTAssertGreaterThan(scope.minY, frame.minY)

        let wider = CGRect(x: 10, y: 20, width: 300, height: 90)
        let pillarboxed = CinemaGuide.scope.area(in: wider)
        XCTAssertEqual(pillarboxed.height, wider.height, accuracy: 1e-10)
        XCTAssertEqual(pillarboxed.width / pillarboxed.height, 2.39, accuracy: 1e-10)
        XCTAssertEqual(pillarboxed.midX, wider.midX, accuracy: 1e-10)
        XCTAssertGreaterThan(pillarboxed.minX, wider.minX)

        let safe = CinemaGuide.safe.area(in: frame)
        XCTAssertEqual(safe, CGRect(x: 28, y: 34.5, width: 144, height: 81))
        XCTAssertEqual(CinemaGuide.thirds.area(in: frame), frame)
    }

    func testReceiverAvatarDoesNotOfferDisconnectMenu() {
        XCTAssertFalse(MobileWirelessAvatarRole.receiving.offersDisconnectMenu)
        XCTAssertTrue(MobileWirelessAvatarRole.transmitting.offersDisconnectMenu)
    }

    func testDockMeterUsesTwoRowsWithCommonLabelAndLampDimensions() {
        XCTAssertEqual(MobileDockMeterFace.link.rowLabels, ["ms", "fps"])
        XCTAssertEqual(MobileDockMeterFace.audio.rowLabels, ["L", "R"])
        XCTAssertEqual(MobileDockMeterFace.titleHeight, 12)
        XCTAssertEqual(MobileDockMeterFace.labelWidth, 18)
        XCTAssertEqual(MobileDockMeterFace.rowHeight, 8)
        XCTAssertEqual(MobileDockMeterFace.lampHeight, 3.5)
        XCTAssertEqual(MobileDockMeterFace.lampCount, 12)
    }
}

extension MobileCinemaLayoutTests {
    func testWakePolicyOnlyHoldsForEnabledForegroundProductionActivity() {
        for action in 0..<3 {
            XCTAssertTrue(MobileDisplayWakePolicy.shouldHold(enabled: true, offline: false, foreground: true,
                monitoring: action == 0, recording: action == 1, transmitting: action == 2))
        }
        for (enabled, offline, foreground) in [(false, false, true), (true, true, true), (true, false, false)] {
            XCTAssertFalse(MobileDisplayWakePolicy.shouldHold(enabled: enabled, offline: offline, foreground: foreground,
                monitoring: true, recording: true, transmitting: true))
        }
        XCTAssertFalse(MobileDisplayWakePolicy.shouldHold(enabled: true, offline: false, foreground: true,
            monitoring: false, recording: false, transmitting: false))
    }

    func testPeakingPaletteAndCleanFullscreenRestore() {
        XCTAssertEqual(MobilePeakingColor.allCases.map(\.rawValue), ["红", "黄", "蓝", "绿", "白"])
        for color in MobilePeakingColor.allCases {
            let tint = color.rgba
            XCTAssertTrue([tint.x, tint.y, tint.z, tint.w].allSatisfy { (0...1).contains($0) })
        }
        XCTAssertGreaterThan(MobilePeakingColor.red.rgba.x, MobilePeakingColor.red.rgba.y)
        XCTAssertGreaterThan(MobilePeakingColor.blue.rgba.z, MobilePeakingColor.blue.rgba.x)
        XCTAssertEqual(MobilePeakingColor.white.rgba, SIMD4<Float>(1, 1, 1, 0.89))
        var presentation = MobileMonitorPresentation()
        XCTAssertTrue(presentation.showsChrome)
        XCTAssertFalse(presentation.showsRestore)
        presentation.clean.toggle()
        XCTAssertFalse(presentation.showsChrome)
        XCTAssertTrue(presentation.showsRestore)
        presentation.clean.toggle()
        XCTAssertEqual(presentation, MobileMonitorPresentation())
    }
}

extension MobileCinemaLayoutTests {
    func testDockAndRailsFitIPadPortraitAndNarrowWindows() {
        for width: CGFloat in [320, 480, 620, 750, 1032, 1376] {
            let layout = MobileCinemaLayout(tablet: true, size: CGSize(width: width, height: 1376))
            XCTAssertLessThanOrEqual(layout.dock(expanded: true).minimumWidth, layout.monitorWidth + 0.001)
            XCTAssertEqual(layout.monitorWidth + layout.cameraRailWidth + layout.navigatorRailWidth, width)
            XCTAssertEqual(layout.twoRowHUD, layout.monitorWidth < 590)
        }
    }

    func testExpandedWaveformKeepsIndependentCardHeightAndRetainsRulerSpace() {
        for tablet in [false, true] {
            let layout = MobileCinemaLayout(tablet: tablet, size: CGSize(width: tablet ? 1032 : 744, height: 405))
            let compact = layout.dock(expanded: false)
            let expanded = layout.dock(expanded: true)
            XCTAssertEqual(compact.cardHeight, tablet ? 60 : 48)
            XCTAssertEqual(expanded.cardHeight, compact.cardHeight)
            XCTAssertEqual(expanded.waveformHeight, tablet ? 154 : 96)
            XCTAssertEqual(expanded.storageWidth, compact.storageWidth)
            XCTAssertEqual(expanded.linkWidth, compact.linkWidth)
            XCTAssertGreaterThan(expanded.waveformWidth, 70)
        }
    }

    func testFullscreenRestoreRespectsLandscapeSafeInsets() {
        let layout = MobileCinemaLayout(tablet: false, leadingInset: 62, trailingInset: 62, topInset: 1)
        XCTAssertEqual(layout.restoreTopPadding, 12)
        XCTAssertEqual(layout.restoreTrailingPadding, 62)
    }

    func testLocalMediaReturnLeavesNeitherMonitorNorConnectionRail() {
        XCTAssertTrue(MobileMediaRoute.showsMonitor(connected: false, showcaseLive: false, mediaOpen: true))
        XCTAssertFalse(MobileMediaRoute.showsConnectionRail(connected: false, showcaseLive: false))
        XCTAssertFalse(MobileMediaRoute.showsMonitor(connected: false, showcaseLive: false, mediaOpen: false))
        XCTAssertTrue(MobileMediaRoute.showsConnectionRail(connected: true, showcaseLive: false))
    }

    func testChineseRecordingDateAndEmptyCache() throws {
        let utc = try XCTUnwrap(TimeZone(secondsFromGMT: 0))
        let date = try XCTUnwrap(ISO8601DateFormatter().date(from: "2026-11-28T08:00:00Z"))
        XCTAssertEqual(MobileCacheLabels.recordedAt(date, timeZone: utc), "11月28日 08:00")
        XCTAssertEqual(MobileCacheLabels.size(0), "0 KB")
    }

    func testMonitorKeyboardBlocksWritesAndBlockedOverlays() {
        XCTAssertFalse(MobileMonitorKey.space.allowed(canWrite: true, menuOpen: true, overlayOpen: false))
        XCTAssertFalse(MobileMonitorKey.record.allowed(canWrite: false, menuOpen: false, overlayOpen: false))
        XCTAssertFalse(MobileMonitorKey.menu.allowed(canWrite: true, menuOpen: false, overlayOpen: true))
        XCTAssertTrue(MobileMonitorKey.menu.allowed(canWrite: true, menuOpen: true, overlayOpen: false))
        XCTAssertTrue(MobileMonitorKey.guides.allowed(canWrite: false, menuOpen: false, overlayOpen: false))
    }
}

extension MobileCinemaLayoutTests {
    func testBarrelFocusIsContinuousAndMonotonicAcrossHalfDetents() {
        for delta in [-0.5, 0.5] {
            let left = CinemaBarrelMotion.projection(delta: delta - 0.0001)
            let right = CinemaBarrelMotion.projection(delta: delta + 0.0001)
            XCTAssertEqual(left.scale, right.scale, accuracy: 0.001)
            XCTAssertEqual(left.opacity, right.opacity, accuracy: 0.001)
        }
        let center = CinemaBarrelMotion.projection(delta: 0)
        let neighbor = CinemaBarrelMotion.projection(delta: 1)
        let edge = CinemaBarrelMotion.projection(delta: 2)
        XCTAssertGreaterThan(center.scale, neighbor.scale)
        XCTAssertGreaterThan(neighbor.scale, edge.scale)
        XCTAssertGreaterThan(neighbor.opacity, edge.opacity)
    }
}

extension MobileCinemaLayoutTests {
    func testZoomApertureBetweenDescendingDetentsKeepsWideEndReference() {
        let choices: [UInt32] = [220, 200, 180, 160, 140, 130, 110, 100, 90, 80, 71, 63, 56, 50, 45, 40, 35, 32, 28]
        let dial = CinemaExposureDial(choices: choices, selected: 31, domain: .aperture)
        let index = dial.index(of: 31)
        XCTAssertEqual(index, choices.count - 2)
        XCTAssertEqual(dial.step(.next), 28)
        XCTAssertEqual(dial.step(.previous), 35)
        XCTAssertEqual(CinemaExposureDial(choices: [220, 32, 28], selected: 30, domain: .aperture).index(of: 30), 2)

        var motion = CinemaBarrelMotion(index: index)
        XCTAssertEqual(motion.position, Double(choices.count - 2))
        motion.synchronize(index: nil, count: choices.count)
        XCTAssertEqual(motion.detent(count: choices.count), index)
        motion.synchronize(index: dial.index(of: 31), count: choices.count)
        XCTAssertEqual(motion.detent(count: choices.count), index)
        motion.reset(index: nil, count: 3)
        XCTAssertEqual(motion.position, 2)

        var unknown = CinemaBarrelMotion(index: nil)
        unknown.preview(0.1, count: choices.count)
        XCTAssertFalse(unknown.hasReference)
        XCTAssertNil(unknown.snap(using: dial))
        unknown.synchronize(index: index, count: choices.count)
        XCTAssertTrue(unknown.hasReference)
        XCTAssertEqual(unknown.detent(count: choices.count), index)

        let opening = GH7DialValueDomain.apertureOpening(value: 31, choices: choices)
        XCTAssertGreaterThan(opening, 0.95)
        XCTAssertGreaterThan(opening, GH7DialValueDomain.apertureOpening(value: 32, choices: choices))
        XCTAssertLessThan(opening, GH7DialValueDomain.apertureOpening(value: 28, choices: choices))
    }

    func testDialUsesPhysicalDistancesAndKeepsSentinelsOutOfApproximation() {
        let shutter = CinemaExposureDial(choices: [0, 1_000, 0x8000_07d0, .max], selected: 0x8000_05dc,
                                         domain: .shutterSpeed)
        XCTAssertEqual(shutter.index(of: shutter.selected), 2) // 1.5s is closer to 2s than to 1s in log space.
        XCTAssertEqual(shutter.index(of: 800), 1) // 1.25s is closer to 1s in the same domain.
        XCTAssertNil(shutter.index(of: 0x8000_0000))
        XCTAssertEqual(shutter.index(of: .max), 3)

        let iso = CinemaExposureDial(choices: [.max, 320, 400, 500], selected: 430, domain: .iso)
        XCTAssertEqual(iso.index(of: 430), 2)
        XCTAssertEqual(iso.index(of: .max), 0)
        XCTAssertNil(CinemaExposureDial(choices: [320, 400], selected: .max, domain: .iso).index(of: .max))
        let kelvin = CinemaExposureDial(choices: [0x8010, 2_500, 5_600, 10_000], selected: 5_710, domain: .colorTemperature)
        XCTAssertEqual(kelvin.index(of: 5_710), 2)
        XCTAssertNil(kelvin.index(of: 0x8011))
        XCTAssertEqual(CinemaExposureDial(choices: [0, 17_000, 18_000], selected: 17_800, domain: .shutterAngle).index(of: 17_800), 2)
        XCTAssertEqual(GH7DialValueDomain.exposureCompensation.nearestIndex(to: UInt32(bitPattern: -70),
            in: [UInt32(bitPattern: -100), UInt32(UInt16(bitPattern: -50)), 0]), 1)
        XCTAssertNil(CinemaExposureDial(choices: [2, 4], selected: 3, domain: .discrete).index(of: 3))
    }
}

extension MobileCinemaLayoutTests {
    func testLensClampWaitsForReadbackLeaseThenReanchorsNearWideEnd() {
        let choices: [UInt32] = [220, 180, 35, 32, 28]
        let dial = CinemaExposureDial(choices: choices, selected: 31, domain: .aperture)
        var motion = CinemaBarrelMotion(index: dial.index(of: 28))
        let lease = GH7DialReadbackLease(value: 28, at: 7)
        XCTAssertFalse(lease.permits(confirmed: 31, at: 7.449, acknowledge: true))
        XCTAssertEqual(motion.position, 4)
        XCTAssertTrue(lease.permits(confirmed: 31, at: 7.450, acknowledge: false))
        motion.synchronize(index: dial.index(of: 31), count: choices.count)
        XCTAssertEqual(motion.position, 3)
    }
}

final class MobileCinemaDemoLaunchTests: XCTestCase {
    func testLaunchFlagAndEnvironmentAreExplicitOptIns() {
        XCTAssertTrue(MobileCinemaDemoLaunch.requested(arguments: ["GH7TetherMobile", "--demo"], environment: [:]))
        XCTAssertTrue(MobileCinemaDemoLaunch.requested(arguments: [], environment: ["GH7_CONTROL_DEMO": "1"]))
        XCTAssertFalse(MobileCinemaDemoLaunch.requested(arguments: ["--offline"], environment: ["GH7_CONTROL_DEMO": "0"]))
    }

    func testDemoEntryRequiresDisconnectedSession() {
        XCTAssertTrue(MobileCinemaDemoLaunch.canEnter(usbIdle: true, wirelessActive: false, awaitingConnection: false))
        XCTAssertFalse(MobileCinemaDemoLaunch.canEnter(usbIdle: false, wirelessActive: false, awaitingConnection: false))
        XCTAssertFalse(MobileCinemaDemoLaunch.canEnter(usbIdle: true, wirelessActive: true, awaitingConnection: false))
        XCTAssertFalse(MobileCinemaDemoLaunch.canEnter(usbIdle: true, wirelessActive: false, awaitingConnection: true))
    }

    func testStandbyLabelUsesDetectedModelWithGenericFallback() {
        XCTAssertEqual(MobileCinemaDemoLaunch.cameraName("Panasonic LUMIX DC-GH7"), "DC-GH7")
        XCTAssertEqual(MobileCinemaDemoLaunch.cameraName(" dc-g9m2 "), "DC-G9M2")
        XCTAssertEqual(MobileCinemaDemoLaunch.cameraName(nil), "相机")
        XCTAssertEqual(MobileCinemaDemoLaunch.cameraName("LUMIX"), "相机")
    }
}
