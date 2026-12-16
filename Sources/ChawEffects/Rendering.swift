import CoreGraphics
import CoreImage
import Foundation

public enum FrameCompositor {
    public static func cleanRoom(live: CIImage, reference: CIImage, personMask: CIImage) -> CIImage {
        reference.applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: live,
            kCIInputMaskImageKey: personMask
        ]).cropped(to: live.extent)
    }

    public static func fitted(_ input: CIImage, to size: CGSize) -> CIImage {
        let extent = input.extent
        let scale = min(size.width / extent.width, size.height / extent.height)
        let scaled = input.transformed(by: CGAffineTransform(translationX: -extent.minX, y: -extent.minY))
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let shifted = scaled.transformed(by: CGAffineTransform(
            translationX: (size.width - scaled.extent.width) / 2,
            y: (size.height - scaled.extent.height) / 2
        ))
        let bounds = CGRect(origin: .zero, size: size)
        return shifted.composited(over: CIImage(color: .black).cropped(to: bounds)).cropped(to: bounds)
    }

    public static func softenedMask(_ input: CIImage, to bounds: CGRect) -> CIImage {
        let scaled = input.transformed(by: CGAffineTransform(
            scaleX: bounds.width / input.extent.width, y: bounds.height / input.extent.height
        ))
        return scaled.applyingFilter("CIColorClamp", parameters: [
            "inputMinComponents": CIVector(x: 0, y: 0, z: 0, w: 0),
            "inputMaxComponents": CIVector(x: 1, y: 1, z: 1, w: 1)
        ]).clampedToExtent().applyingFilter("CIMorphologyMaximum", parameters: [kCIInputRadiusKey: 2])
            .applyingGaussianBlur(sigma: 1.5).cropped(to: bounds)
    }
}

public protocol EffectAnimation {
    func render(room: CIImage, elapsed: Double) -> CIImage
    func render(room: CIImage, subject: CIImage, mask: CIImage?, elapsed: Double) -> CIImage
}

public extension EffectAnimation {
    func render(room: CIImage, subject: CIImage, mask: CIImage?, elapsed: Double) -> CIImage {
        render(room: room, elapsed: elapsed)
    }
}

public protocol CameraEffect {
    var id: String { get }
    var name: String { get }
    var duration: Double { get }
    func isGesture(_ hands: [HandPose], presenter: CGRect) -> Bool
    func start(subject: CIImage, mask: CIImage, bounds: CGRect, silhouette: [CGPoint]) -> any EffectAnimation
}

public enum EffectCatalog {
    public static func makeEffects() throws -> [any CameraEffect] { [try ItachiEffect()] }
}

public enum EffectResourcesError: LocalizedError {
    case missingArt
    case missingAsset(String)

    public var errorDescription: String? {
        switch self {
        case .missingArt: "Chaw Camera could not load the Itachi artwork."
        case .missingAsset(let name): "Chaw Camera could not load Itachi artwork \(name)."
        }
    }
}

public final class ItachiEffect: CameraEffect {
    public let id = "itachi"
    public let name = "Itachi"
    public var duration: Double { flock.duration }
    private let flock: AnimationFrames

    public init() throws { flock = try ItachiArtwork.bundled.get().crows }

    public func isGesture(_ hands: [HandPose], presenter: CGRect) -> Bool {
        ItachiGesture.touching(hands, presenter: presenter)
    }

    public func start(subject: CIImage, mask: CIImage, bounds: CGRect, silhouette: [CGPoint]) -> any EffectAnimation {
        let preferred = CGPoint(x: bounds.midX, y: bounds.minY + bounds.height * 0.90)
        let origin = silhouette.min { first, second in
            hypot(first.x - preferred.x, first.y - preferred.y) < hypot(second.x - preferred.x, second.y - preferred.y)
        } ?? preferred
        return ItachiAnimation(flock: flock, subject: subject, mask: mask, bounds: bounds, origin: origin)
    }
}

struct ItachiAnimation: EffectAnimation {
    let flock: AnimationFrames
    let subject: CIImage
    let mask: CIImage
    let bounds: CGRect
    let origin: CGPoint

    private func crowLayer(frame: CGImage) -> CIImage {
        let artwork = CGSize(width: frame.width, height: frame.height)
        // Fit the early flock to the subject and leave space for its outward flight.
        let scale = min(bounds.width / (artwork.width * 0.45), bounds.height / (artwork.height * 0.50))
        let width = artwork.width * scale
        let height = artwork.height * scale
        // The first visible birds are centered one quarter of the way down the artwork.
        return CIImage(cgImage: frame)
            .transformed(by: CGAffineTransform(scaleX: scale, y: scale))
            .transformed(by: CGAffineTransform(translationX: origin.x - width * 0.50,
                                               y: origin.y - height * 0.75))
    }

    func render(room: CIImage, elapsed: Double) -> CIImage {
        render(room: room, subject: subject, mask: mask, elapsed: elapsed)
    }

    func render(room: CIImage, subject: CIImage, mask: CIImage?, elapsed: Double) -> CIImage {
        guard elapsed < flock.duration else { return room }
        let crows = crowLayer(frame: flock.frame(at: elapsed))
        guard elapsed < 0.95, let mask else {
            return crows.composited(over: room).cropped(to: room.extent)
        }
        let remaining = bodyMask(mask, in: room.extent, elapsed: elapsed)
        let body = crowShadow(crows).composited(over: subject).applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: room, kCIInputMaskImageKey: remaining
        ]).cropped(to: room.extent)

        // The lower-right flight path passes behind the remaining silhouette.
        let inFront = gradient(from: CGPoint(x: bounds.maxX, y: bounds.midY - bounds.height * 0.16),
                               to: CGPoint(x: bounds.midX, y: bounds.midY + bounds.height * 0.22))
        let visibleCrows = inFront.cropped(to: room.extent).applyingFilter("CIMaximumCompositing", parameters: [
            kCIInputBackgroundImageKey: remaining.applyingFilter("CIColorInvert")
        ])
        return crows.composited(over: body).applyingFilter("CIBlendWithMask", parameters: [
            kCIInputBackgroundImageKey: body, kCIInputMaskImageKey: visibleCrows
        ]).cropped(to: room.extent)
    }

    private func bodyMask(_ mask: CIImage, in extent: CGRect, elapsed: Double) -> CIImage {
        guard elapsed > 0.15 else { return mask }
        let progress = (elapsed - 0.15) / 0.80
        let softEdge = max(2, bounds.height * 0.18)
        let edge = bounds.maxY + softEdge / 2 - progress * (bounds.height + softEdge)
        return gradient(from: CGPoint(x: bounds.midX, y: edge + softEdge / 2),
                        to: CGPoint(x: bounds.midX, y: edge - softEdge / 2))
            .cropped(to: extent).applyingFilter("CIMultiplyBlendMode", parameters: [
                kCIInputBackgroundImageKey: mask
            ])
    }

    private func crowShadow(_ crows: CIImage) -> CIImage {
        let zero = CIVector(x: 0, y: 0, z: 0, w: 0)
        return crows.applyingFilter("CIColorMatrix", parameters: [
            "inputRVector": zero, "inputGVector": zero, "inputBVector": zero,
            "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0.28)
        ]).applyingGaussianBlur(sigma: max(1, bounds.height * 0.015))
            .transformed(by: CGAffineTransform(translationX: bounds.height * 0.014,
                                              y: -bounds.height * 0.028))
    }

    private func gradient(from dark: CGPoint, to light: CGPoint) -> CIImage {
        CIFilter(name: "CILinearGradient", parameters: [
            "inputPoint0": CIVector(cgPoint: dark), "inputPoint1": CIVector(cgPoint: light),
            "inputColor0": CIColor.black, "inputColor1": CIColor.white
        ])?.outputImage ?? CIImage(color: .white)
    }
}
