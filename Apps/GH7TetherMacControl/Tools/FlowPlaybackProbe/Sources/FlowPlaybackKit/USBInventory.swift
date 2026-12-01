import Foundation
import IOKit

struct USBInventory: Codable {
    @MainActor static private(set) var scans = 0
    struct Device: Codable {
        struct Interface: Codable, Equatable {
            let number: Int?
            let interfaceClass: String?
            let subclass: String?
            let protocolCode: String?
            let ptpClass: Bool

            init(number: Int?, interfaceClass: String?, subclass: String?, protocolCode: String?) {
                self.number = number
                self.interfaceClass = interfaceClass
                self.subclass = subclass
                self.protocolCode = protocolCode
                ptpClass = interfaceClass == "0x06"
            }
        }

        let vendorID: String
        let productID: String
        let expectedModeForPID: String
        let productName: String
        let locationID: String?
        let speedCode: Int?
        let speed: String?
        let interfaces: [Interface]
    }

    let devices: [Device]
    let error: String?

    static func mode(for id: UInt16) -> String {
        switch id {
        case 0x2382: return "PC(Tether)"
        case 0x2384: return "LUMIX Flow"
        case 0x2387: return "Lab"
        default: return "其他 Panasonic USB 模式"
        }
    }

    @MainActor static func scan() -> Self {
        scans += 1
        var iterator: io_iterator_t = 0
        let status = IOServiceGetMatchingServices(kIOMainPortDefault, IOServiceMatching("IOUSBHostDevice"), &iterator)
        guard status == KERN_SUCCESS else {
            return Self(devices: [], error: "IOKit 枚举失败（\(hex(UInt32(bitPattern: status)))）。")
        }
        defer { IOObjectRelease(iterator) }
        var devices: [Device] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            let props = properties(service)
            guard number(props["idVendor"]) == 0x04da,
                  let id = number(props["idProduct"]), let pid = UInt16(exactly: id) else { continue }
            let speed = number(props["Device Speed"]) ?? number(props["USBSpeed"]) ?? number(props["USB Speed"])
            let speeds = [0: "Low-Speed · 1.5 Mb/s", 1: "Full-Speed · 12 Mb/s", 2: "High-Speed · 480 Mb/s",
                          3: "SuperSpeed · 5 Gb/s", 4: "SuperSpeedPlus"]
            let location = (props["locationID"] as? NSNumber)?.uint32Value
            devices.append(Device(vendorID: "0x04DA", productID: hex(pid), expectedModeForPID: mode(for: pid),
                                  productName: props["USB Product Name"] as? String
                                      ?? props["kUSBProductString"] as? String ?? "Panasonic USB",
                                  locationID: location.map(hex), speedCode: speed,
                                  speed: speed.flatMap { speeds[$0] }, interfaces: interfaces(service)))
        }
        return Self(devices: devices.sorted { ($0.locationID ?? "") < ($1.locationID ?? "") }, error: nil)
    }

    private static func interfaces(_ parent: io_service_t) -> [Device.Interface] {
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(parent, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively),
                                            &iterator) == KERN_SUCCESS else { return [] }
        defer { IOObjectRelease(iterator) }
        var result: [Device.Interface] = []
        while case let service = IOIteratorNext(iterator), service != 0 {
            defer { IOObjectRelease(service) }
            guard IOObjectConformsTo(service, "IOUSBHostInterface") != 0 else { continue }
            let props = properties(service)
            func byte(_ key: String) -> String? {
                guard let raw = number(props[key]), UInt8(exactly: raw) != nil else { return nil }
                return String(format: "0x%02X", raw)
            }
            let row = Device.Interface(number: number(props["bInterfaceNumber"]), interfaceClass: byte("bInterfaceClass"),
                                       subclass: byte("bInterfaceSubClass"), protocolCode: byte("bInterfaceProtocol"))
            if !result.contains(row) { result.append(row) }
        }
        return result.sorted { ($0.number ?? -1) < ($1.number ?? -1) }
    }

    private static func properties(_ service: io_service_t) -> [String: Any] {
        var reference: Unmanaged<CFMutableDictionary>?
        guard IORegistryEntryCreateCFProperties(service, &reference, kCFAllocatorDefault, 0) == KERN_SUCCESS else { return [:] }
        return reference?.takeRetainedValue() as? [String: Any] ?? [:]
    }

    private static func number(_ value: Any?) -> Int? { (value as? NSNumber)?.intValue }
}
