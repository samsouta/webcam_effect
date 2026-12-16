import CoreGraphics
import Foundation

public enum EffectPhase: Equatable {
    case preparing, ready, revealing, disappearing

    public var animating: Bool { self == .revealing || self == .disappearing }
    public var obscuresPresenter: Bool { animating }
}

public enum EffectSubject: String, CaseIterable {
    case person = "Person"
    case object = "Object"
}

public struct EffectState {
    public private(set) var phase: EffectPhase = .preparing
    public private(set) var transitionStart = 0.0
    private var clearSince: Double?
    private var gestureArmed = true
    private var releaseSince: Double?

    public init() {}

    public mutating func observeRoom(time: Double, empty: Bool, steady: Bool) -> Bool {
        guard phase == .preparing else { return false }
        guard empty, steady else {
            clearSince = nil
            return false
        }
        if clearSince == nil { clearSince = time }
        guard let clearSince, time - clearSince >= 1 else { return false }
        self.clearSince = nil
        phase = .ready
        return true
    }

    public mutating func gesture(touching: Bool, time: Double) -> Bool {
        if touching {
            releaseSince = nil
            guard gestureArmed else { return false }
            gestureArmed = false
            return true
        }
        if releaseSince == nil { releaseSince = time }
        if let releaseSince, time - releaseSince >= 0.25 { gestureArmed = true }
        return false
    }

    public mutating func beginReveal(time: Double) -> Bool {
        guard phase == .ready else { return false }
        phase = .revealing
        transitionStart = time
        return true
    }

    public mutating func beginVanish(time: Double) -> Bool {
        guard phase == .ready || phase == .revealing else { return false }
        phase = .disappearing
        transitionStart = time
        return true
    }

    public mutating func endEffect() {
        guard phase.animating else { return }
        phase = .ready
        transitionStart = 0
    }

    public mutating func confirmEmptyRoom() {
        guard phase == .preparing else { return }
        clearSince = nil
        phase = .ready
    }

    public mutating func reset() { self = EffectState() }
}

public struct HandPose {
    public let wrist: CGPoint
    public let palm: [CGPoint]
    public let contacts: [CGPoint]

    public init(wrist: CGPoint, palm: [CGPoint], contacts: [CGPoint]) {
        self.wrist = wrist
        self.palm = palm
        self.contacts = contacts
    }
}

public enum ItachiGesture {
    public static func touching(_ hands: [HandPose], presenter: CGRect) -> Bool {
        guard hands.count == 2, !presenter.isEmpty,
              hands.allSatisfy({ $0.palm.count >= 3 && !$0.contacts.isEmpty }) else { return false }
        let palms = hands.map { hand in
            hand.palm.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
                .scaled(1 / CGFloat(hand.palm.count))
        }
        let scales = zip(hands, palms).map { $0.wrist.distance(to: $1) }
        guard let small = scales.min(), let large = scales.max(), small >= 0.012,
              large <= small * 2.5 else { return false }
        let center = CGPoint(x: (palms[0].x + palms[1].x) / 2, y: (palms[0].y + palms[1].y) / 2)
        let torso = CGRect(x: presenter.midX - presenter.width * 0.31,
                           y: presenter.minY + presenter.height * 0.19,
                           width: presenter.width * 0.62, height: presenter.height * 0.54)
        guard torso.contains(center), palms[0].distance(to: palms[1]) <= large * 2.9 else { return false }
        return hands[0].contacts.contains { first in
            hands[1].contacts.contains { first.distance(to: $0) <= large * 0.83 }
        }
    }
}

private extension CGPoint {
    func scaled(_ scale: CGFloat) -> CGPoint { CGPoint(x: x * scale, y: y * scale) }
    func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
}
