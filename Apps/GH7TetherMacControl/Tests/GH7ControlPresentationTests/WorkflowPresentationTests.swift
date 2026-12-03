import CoreGraphics
import Foundation
import SwiftUI
import XCTest
import GH7MacControlKit
@testable import GH7ControlPresentation

final class WorkflowPresentationTests: XCTestCase {
    @MainActor func testMacWorkflowDrawersLeaveTheirOuterSurfaceToTheHost() throws {
        for drawer in [GH7WorkflowDrawer.tint, .body, .lut, .guides] {
            let view = GH7WorkflowPanel(drawer: drawer, state: nil, editable: false, clockButtonTitle: "同步 Mac 时间",
                restoreLUT: .constant(false), showLevel: .constant(false), swapAxes: .constant(false),
                flipRoll: .constant(false), flipPitch: .constant(false),
                guides: [], selectedGuide: 0, chooseGuide: { _ in }, perform: { _ in }, dismiss: {})
                .frame(width: 420)
            let renderer = ImageRenderer(content: view)
            renderer.isOpaque = false
            let image = try XCTUnwrap(renderer.cgImage)
            var pixel = [UInt8](repeating: 0, count: 4)
            try pixel.withUnsafeMutableBytes { bytes in
                let context = try XCTUnwrap(CGContext(data: bytes.baseAddress, width: 1, height: 1,
                    bitsPerComponent: 8, bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
                context.draw(image, in: CGRect(x: -3, y: -Double(image.height) / 2,
                                               width: Double(image.width), height: Double(image.height)))
            }
            XCTAssertEqual(pixel[3], 0, "\(drawer): Mac content must not add a second shell")
        }
    }

    func testLensReadoutHasNoWorkflowDrawerOrButton() {
        XCTAssertNil(GH7WorkflowDrawer(rawValue: "lens"))
        let readout = GH7WorkflowReadout(title: "镜头", value: "25mm", compact: false)
        XCTAssertEqual(readout.value, "25mm")
        XCTAssertFalse(String(reflecting: type(of: readout.body)).contains("Button"))
    }

    func testAppIconIsARealResourceOfTheMacAppTarget() throws {
        let appRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func readPlist(_ path: String) throws -> [String: Any] {
            let data = try Data(contentsOf: appRoot.appendingPathComponent(path))
            return try XCTUnwrap(PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any])
        }
        let info = try readPlist("Config/Info.plist")
        XCTAssertEqual(info["CFBundleIconFile"] as? String, "AppIcon")

        let project = try readPlist("GH7TetherMacControl.xcodeproj/project.pbxproj")
        let objects = try XCTUnwrap(project["objects"] as? [String: [String: Any]])
        let target = try XCTUnwrap(objects.values.first { $0["isa"] as? String == "PBXNativeTarget"
            && $0["name"] as? String == "GH7TetherMacControl" })
        let phases = try XCTUnwrap(target["buildPhases"] as? [String])
        let resources = try XCTUnwrap(phases.compactMap { objects[$0] }.first { $0["isa"] as? String == "PBXResourcesBuildPhase" })
        let files = try XCTUnwrap(resources["files"] as? [String])
        let mainGroup = try XCTUnwrap(objects.values.first { $0["isa"] as? String == "PBXProject" }?["mainGroup"] as? String)
        let resourceReferences = Set(files.compactMap { objects[$0]?["fileRef"] as? String })
        func resourcePaths(_ id: String, prefix: String = "") -> [String] {
            guard let object = objects[id] else { return [] }
            let path = object["path"] as? String ?? ""
            let resolved = [prefix, path].filter { !$0.isEmpty }.joined(separator: "/")
            if let children = object["children"] as? [String] {
                return children.flatMap { resourcePaths($0, prefix: resolved) }
            }
            return resourceReferences.contains(id) ? [resolved] : []
        }
        XCTAssertEqual(resourcePaths(mainGroup).filter { $0 == "Config/AppIcon.icns" }.count, 1)
        let icon = try Data(contentsOf: appRoot.appendingPathComponent("Config/AppIcon.icns"))
        XCTAssertGreaterThan(icon.count, 8)
        XCTAssertEqual(icon.prefix(4), Data("icns".utf8))
    }
}
