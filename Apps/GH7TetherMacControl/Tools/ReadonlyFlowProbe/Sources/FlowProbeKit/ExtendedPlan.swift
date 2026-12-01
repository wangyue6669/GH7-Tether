import Foundation

public enum FlowProbeProfile: String, Codable, Sendable {
    case baseline, extended
}

enum ExtendedBatch: CaseIterable {
    case live, idle, gallery, configuration, vendor, standard

    var group: String {
        switch self {
        case .live, .idle: return "A"
        case .gallery: return "B"
        case .configuration: return "C"
        case .vendor: return "D"
        case .standard: return "E"
        }
    }

    var context: String { self == .live ? "liveActive" : "idle" }

    var queries: [FlowCommand] {
        func variants(_ opcode: UInt16, _ options: [[UInt32]]) -> [FlowCommand] {
            options.map { FlowCommand(opcode, $0) }
        }
        let zero: [[UInt32]] = [[], [0]]
        let flowInfo = variants(0x9901, [[], [0], [1]])
        let stream = variants(0x9707, zero)
        switch self {
        case .live:
            return flowInfo + stream
        case .idle:
            return flowInfo + variants(0x9906, zero) + variants(0x9907, zero) + stream
                + variants(0x9709, [[], [0, 0, 0]])
        case .gallery:
            return variants(0x9912, [[], [0, 0, 0], [1, 0, 0], [2, 0, 0]])
                + variants(0x9913, [[], [0, 0, 0, 0, 0], [1, 0, 0, 0, 10]])
                + variants(0x9914, [[], [0, 0, 0]]) + variants(0x9915, [[], [0, 0, 0]])
                + [FlowCommand(0x9917)] + variants(0x9931, zero)
        case .configuration:
            return variants(0x9421, zero) + variants(0x9921, zero)
                + variants(0x9408, [[0x06000010], [0x06000030]])
                + variants(0x9417, [[], [0x0f000010]])
        case .vendor:
            return [FlowCommand(0x9104)] + variants(0x9105, [[], [0, 0, 0]])
                + variants(0x9106, [[], [0, 0, 0]]) + variants(0x9109, zero)
                + variants(0x910a, [[], [0, 0, 0]])
        case .standard:
            return [0x1020, 0x1021, 0x1023, 0x1024, 0x1025].map { FlowCommand($0) }
        }
    }

    static let allowedQueries = Set(allCases.flatMap(\.queries))

    static func objectQueries(for handles: [UInt32]) -> [FlowCommand] {
        handles.prefix(3).filter(FlowCommand.isObjectHandle).flatMap {
            [FlowCommand(0x1008, [$0]), FlowCommand(0x9110, [$0])]
        }
    }
}
