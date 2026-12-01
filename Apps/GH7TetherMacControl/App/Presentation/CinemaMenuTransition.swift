import Foundation

struct CinemaMenuTransition {
    struct Request: Equatable {
        let id = UUID()
        let opens: Bool
        let deadline: TimeInterval
        let previousLogID: UUID?
        var acknowledged = false
    }

    static let timeout: TimeInterval = 1.2
    private(set) var request: Request?
    var menuTransitioningTo: Bool? {
        guard let request, !request.acknowledged else { return nil }
        return request.opens
    }
    var presentationTarget: Bool? { request?.opens }

    @discardableResult mutating func begin(opens: Bool, at uptime: TimeInterval, previousLogID: UUID?) -> Bool {
        guard request == nil else { return false }
        request = Request(opens: opens, deadline: uptime + Self.timeout, previousLogID: previousLogID)
        return true
    }

    mutating func observe(menuIsOpen: Bool, frameIsMenu: Bool?, authoritative: Bool = false) {
        guard let pending = request else { return }
        if authoritative ? menuIsOpen == pending.opens : frameIsMenu == pending.opens {
            request = nil
        } else if menuIsOpen == pending.opens {
            request?.acknowledged = true
        }
    }

    mutating func reject(opens: Bool, logID: UUID) {
        guard let pending = request, pending.opens == opens, pending.previousLogID != logID else { return }
        request = nil
    }

    mutating func expire(id: UUID, at uptime: TimeInterval) {
        guard let pending = request, pending.id == id, uptime >= pending.deadline else { return }
        request = nil
    }

    mutating func reset() { request = nil }

    func canSendPreviewTap(menuIsOpen: Bool, frameIsMenu: Bool?, viewportMoving: Bool) -> Bool {
        request == nil && !viewportMoving && frameIsMenu == menuIsOpen
    }
}
