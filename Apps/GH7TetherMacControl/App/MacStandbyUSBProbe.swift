import Combine
import Foundation
import IOKit

@MainActor
final class MacStandbyUSBProbe: ObservableObject {
    static private(set) var scans = 0
    @Published private(set) var cameraPresent = false
    private(set) var productID: UInt16?
    @Published private(set) var productName: String?

    private let enabled: Bool
    private var pollingTask: Task<Void, Never>?

    init(enabled: Bool) {
        let process = ProcessInfo.processInfo
        self.enabled = enabled && process.environment["GH7_CONTROL_OFFLINE"] != "1"
            && !process.arguments.contains("--offline")
            && !process.arguments.contains("--offline-app-audit")
            && !process.arguments.contains("--offline-ui-showcase")
    }

    deinit { pollingTask?.cancel() }

    func start() {
        guard enabled, pollingTask == nil else { return }
        applyScan()
        pollingTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(750)) } catch { return }
                guard let self, !Task.isCancelled else { return }
                self.applyScan()
            }
        }
    }

    func stop() {
        pollingTask?.cancel()
        pollingTask = nil
        cameraPresent = false
        productID = nil
        productName = nil
    }

    private func applyScan() {
        let result = Self.scan()
        productID = result.productID
        if result.productName != productName { productName = result.productName }
        if result.present != cameraPresent { cameraPresent = result.present }
    }

    // A registry read acquires no camera or PTP session.
    private static func scan() -> (present: Bool, productID: UInt16?, productName: String?) {
        scans += 1
        guard let matching = IOServiceMatching("IOUSBHostDevice") else { return (false, nil, nil) }
        var iterator: io_iterator_t = 0
        guard IOServiceGetMatchingServices(kIOMainPortDefault, matching, &iterator) == KERN_SUCCESS else { return (false, nil, nil) }
        defer { IOObjectRelease(iterator) }

        var panasonicDevices = 0
        var productID: UInt16?
        var productName: String?
        while case let device = IOIteratorNext(iterator), device != 0 {
            let vendor = IORegistryEntryCreateCFProperty(device, "idVendor" as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? NSNumber
            if vendor?.uint16Value == 0x04DA {
                panasonicDevices += 1
                let product = IORegistryEntryCreateCFProperty(device, "idProduct" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? NSNumber
                productID = product?.uint16Value
                let name = IORegistryEntryCreateCFProperty(device, "USB Product Name" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? String
                productName = CinemaCameraIdentity.modelLabel(name)
            }
            IOObjectRelease(device)
        }
        return (panasonicDevices > 0, panasonicDevices == 1 ? productID : nil, panasonicDevices == 1 ? productName : nil)
    }
}
