import CoreImage
import CoreVideo
import Vision

enum EyeReading {
    case open, closed, between, unavailable
}

public enum EyeHoldTime: Double, CaseIterable {
    case oneSecond = 1
    case oneAndAHalfSeconds = 1.5
    case twoSeconds = 2
    case threeSeconds = 3

    public static let standard = EyeHoldTime.oneAndAHalfSeconds

    public var label: String { rawValue.formatted(.number.precision(.fractionLength(0...1))) + " s" }
}

struct EyeClosureGate {
    var holdTime = EyeHoldTime.standard {
        didSet { if holdTime != oldValue { reset() } }
    }
    private var closedSince: Double?
    private var lastClosed: Double?

    mutating func update(_ reading: EyeReading, time: Double) -> Bool {
        if let lastClosed, time < lastClosed || time - lastClosed > 0.28 {
            reset()
        }
        switch reading {
        case .closed:
            if closedSince == nil { closedSince = time }
            lastClosed = time
        case .open:
            let activated = closedSince.map { time - $0 >= holdTime.rawValue } ?? false
            reset()
            return activated
        case .between, .unavailable:
            break
        }
        return false
    }

    func elapsed(at time: Double) -> Double? {
        guard let closedSince, let lastClosed, time - lastClosed <= 0.28 else { return nil }
        return time - closedSince
    }

    mutating func reset() {
        closedSince = nil
        lastClosed = nil
    }
}

struct EyeGeometry {
    let outline: [CGPoint]
    let pupil: CGPoint
    let width: CGFloat
    let openness: CGFloat

    init?(outline: [CGPoint], pupil: CGPoint? = nil) {
        guard outline.count >= 4 else { return nil }
        var ends = (outline[0], outline[1])
        var lengthSquared: CGFloat = 0
        for (index, first) in outline.enumerated() {
            for second in outline.dropFirst(index + 1) {
                let dx = second.x - first.x
                let dy = second.y - first.y
                let squared = dx * dx + dy * dy
                if squared > lengthSquared {
                    ends = (first, second)
                    lengthSquared = squared
                }
            }
        }
        let width = sqrt(lengthSquared)
        guard width >= 7 else { return nil }
        let nx = (ends.0.y - ends.1.y) / width
        let ny = (ends.1.x - ends.0.x) / width
        let distances = outline.map { ($0.x - ends.0.x) * nx + ($0.y - ends.0.y) * ny }
        self.outline = outline
        self.width = width
        openness = ((distances.max() ?? 0) - (distances.min() ?? 0)) / width
        let center = outline.reduce(CGPoint.zero) { CGPoint(x: $0.x + $1.x, y: $0.y + $1.y) }
        let fallback = CGPoint(x: center.x / CGFloat(outline.count), y: center.y / CGFloat(outline.count))
        let path = CGMutablePath()
        path.addLines(between: outline)
        path.closeSubpath()
        self.pupil = pupil.flatMap { path.contains($0) ? $0 : nil } ?? fallback
    }
}

struct TrackedEyes {
    let eyes: [EyeGeometry]
    var openness: [CGFloat] { eyes.map(\.openness) }
}

final class EyeTracker {
    private let request = VNDetectFaceLandmarksRequest()
    private var previousFace: CGRect?
    private var openReference: [CGFloat]?

    func eyes(in buffer: CVPixelBuffer, size: CGSize) throws -> (TrackedEyes?, EyeReading, changedFace: Bool) {
        try VNImageRequestHandler(cvPixelBuffer: buffer).perform([request])
        let faces = request.results ?? []
        let face: VNFaceObservation?
        if let previousFace {
            face = faces.max { overlap($0.boundingBox, previousFace) < overlap($1.boundingBox, previousFace) }
        } else {
            face = faces.max { $0.boundingBox.width < $1.boundingBox.width }
        }
        guard let face else { return (nil, .unavailable, false) }
        let changed = previousFace.map { overlap($0, face.boundingBox) < 0.24 } ?? false
        previousFace = face.boundingBox
        if changed { openReference = nil }
        let landmarks = face.landmarks
        let regions = [(landmarks?.leftEye, landmarks?.leftPupil), (landmarks?.rightEye, landmarks?.rightPupil)]
        func point(_ normalized: CGPoint) -> CGPoint {
            CGPoint(x: (face.boundingBox.minX + normalized.x * face.boundingBox.width) * size.width,
                    y: (face.boundingBox.minY + normalized.y * face.boundingBox.height) * size.height)
        }
        let eyes = regions.compactMap { eye, pupil in
            eye.flatMap { EyeGeometry(outline: $0.normalizedPoints.map(point),
                                      pupil: pupil?.normalizedPoints.first.map(point)) }
        }.sorted { $0.pupil.x < $1.pupil.x }
        guard eyes.count == 2 else { return (nil, .unavailable, changed) }
        let tracked = TrackedEyes(eyes: eyes)
        let opening = tracked.openness
        if openReference == nil, opening.allSatisfy({ $0 >= 0.12 }) { openReference = opening }
        let reference = openReference ?? [0.22, 0.22]
        let closed = zip(opening, reference).allSatisfy { $0 < max(0.060, min(0.14, $1 * 0.57)) }
        let open = zip(opening, reference).allSatisfy { $0 >= max(0.108, $1 * 0.72) }
        if open {
            openReference = zip(reference, opening).map { $0 * 0.95 + $1 * 0.05 }
        }
        return (tracked, closed ? .closed : open ? .open : .between, changed)
    }

    private func overlap(_ first: CGRect, _ second: CGRect) -> CGFloat {
        let shared = first.intersection(second)
        guard !shared.isNull else { return 0 }
        return shared.width * shared.height / max(0.0001, min(first.width * first.height, second.width * second.height))
    }
}

enum SharinganOverlay {
    static let duration = 1.25
    private static let bleedDelay = 0.16

    static func composite(over frame: CIImage, tracking: TrackedEyes, elapsed: Double) -> CIImage {
        let bounds = frame.extent
        guard let artwork = try? ItachiArtwork.bundled.get(),
              let canvas = CGContext(data: nil, width: Int(bounds.width), height: Int(bounds.height),
                                     bitsPerComponent: 8, bytesPerRow: 0,
                                     space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                     bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return frame }
        if elapsed >= bleedDelay,
           let bleedingEye = tracking.eyes.min(by: { $0.pupil.x < $1.pupil.x }),
           bleedingEye.openness >= 0.10 {
            let frame = artwork.blood.frame(at: elapsed - bleedDelay)
            drawBlood(frame, in: canvas, eye: bleedingEye, elapsed: elapsed - bleedDelay)
        }
        for eye in tracking.eyes where eye.openness >= 0.10 {
            drawIris(artwork.iris, in: canvas, eye: eye, opacity: min(0.93, 0.54 + elapsed * 5))
        }
        guard let image = canvas.makeImage() else { return frame }
        return CIImage(cgImage: image).composited(over: frame).cropped(to: bounds)
    }

    private static func drawIris(_ image: CGImage, in canvas: CGContext, eye: EyeGeometry, opacity: CGFloat) {
        canvas.saveGState()
        defer { canvas.restoreGState() }
        let contour = CGMutablePath()
        contour.addLines(between: eye.outline)
        contour.closeSubpath()
        canvas.addPath(contour)
        canvas.clip()
        let radius = max(1.3, eye.width * 0.225)
        canvas.translateBy(x: eye.pupil.x, y: eye.pupil.y)
        canvas.scaleBy(x: radius, y: radius)
        canvas.setAlpha(opacity)
        let iris = CGRect(x: -1, y: -1, width: 2, height: 2)
        canvas.addEllipse(in: iris)
        canvas.clip()
        canvas.draw(image, in: iris)
        canvas.setFillColor(CGColor(gray: 1, alpha: 0.60))
        canvas.fillEllipse(in: CGRect(x: -0.28, y: 0.16, width: 0.16, height: 0.12))
    }

    private static func drawBlood(_ image: CGImage, in canvas: CGContext, eye: EyeGeometry, elapsed: Double) {
        let width = eye.width
        let tearX = eye.pupil.x + width * 0.10
        let outline = eye.outline + [eye.outline[0]]
        let intersections = zip(outline, outline.dropFirst()).compactMap { first, second -> CGFloat? in
            let dx = second.x - first.x
            guard abs(dx) > 0.001, (min(first.x, second.x)...max(first.x, second.x)).contains(tearX)
            else { return nil }
            return first.y + (tearX - first.x) / dx * (second.y - first.y)
        }
        guard let lowerY = intersections.min() else { return }
        // Transparent padding places the top of the liquid at 80% of the frame height.
        let side = width * 1.22
        let placement = CGRect(x: tearX - side * 0.50, y: lowerY - side * 0.80,
                               width: side, height: side)
        canvas.saveGState()
        canvas.setAlpha(min(0.96, 0.35 + elapsed * 7))
        canvas.draw(image, in: placement)
        canvas.restoreGState()
    }
}
