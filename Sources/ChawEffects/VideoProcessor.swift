import CoreImage
import CoreMedia
import CoreVideo
import Foundation
import Vision

public struct VideoSize: Equatable {
    public let width: Int
    public let height: Int
    public init(_ width: Int, _ height: Int) {
        self.width = width
        self.height = height
    }

    public var cgSize: CGSize { CGSize(width: width, height: height) }
    public var bounds: CGRect { CGRect(origin: .zero, size: cgSize) }
    public static let landscape = VideoSize(960, 540)
    public static let portrait = VideoSize(540, 960)
}

public final class VideoBuffers {
    private let pool: CVPixelBufferPool

    public init(size: VideoSize) throws {
        var made: CVPixelBufferPool?
        let attributes: [String: Any] = [
            kCVPixelBufferWidthKey as String: size.width,
            kCVPixelBufferHeightKey as String: size.height,
            kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA),
            kCVPixelBufferIOSurfacePropertiesKey as String: [:],
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        let result = CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attributes as CFDictionary, &made)
        guard result == kCVReturnSuccess, let made else { throw VideoError.buffer }
        pool = made
    }

    public func make() throws -> CVPixelBuffer {
        var video: CVPixelBuffer?
        guard CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, pool, &video) == kCVReturnSuccess,
              let video else { throw VideoError.buffer }
        return video
    }

    public static func sample(_ buffer: CVPixelBuffer, time: CMTime) throws -> CMSampleBuffer {
        var format: CMVideoFormatDescription?
        guard CMVideoFormatDescriptionCreateForImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescriptionOut: &format
        ) == noErr, let format else { throw VideoError.buffer }
        var timing = CMSampleTimingInfo(
            duration: CMTime(value: 1, timescale: 30), presentationTimeStamp: time, decodeTimeStamp: .invalid
        )
        var sample: CMSampleBuffer?
        guard CMSampleBufferCreateReadyWithImageBuffer(
            allocator: kCFAllocatorDefault, imageBuffer: buffer, formatDescription: format,
            sampleTiming: &timing, sampleBufferOut: &sample
        ) == noErr, let sample else { throw VideoError.buffer }
        return sample
    }
}

public enum VideoError: LocalizedError {
    case buffer
    public var errorDescription: String? { "Chaw Camera could not allocate a video frame." }
}

public struct ProcessedVideo {
    public let pixels: CVPixelBuffer
    public let preview: CGImage?
    public let phase: EffectPhase
    public let message: String
}

public final class VideoProcessor {
    public let effect: any CameraEffect
    public let size: VideoSize
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private let buffers: VideoBuffers
    private let segmentation = VNGeneratePersonSegmentationRequest()
    private let foreground = VNGenerateForegroundInstanceMaskRequest()
    private let handPose = VNDetectHumanHandPoseRequest()
    private let personMaskProvider: ((CVPixelBuffer) throws -> CVPixelBuffer?)?
    private var sequence = VNSequenceRequestHandler()
    private var eyeTracker = EyeTracker()
    private var eyeGate = EyeClosureGate()
    private var eyes: TrackedEyes?
    private var lastEyeCheck = -Double.infinity
    private var state = EffectState()
    private var reference: CIImage?
    private var referenceSamples: [Int]?
    private var frameSamples: [Int]?
    private var movementSince: Double?
    private var manualCaptureTime: Double?
    private var manualCaptureRequested = false
    private var animation: (any EffectAnimation)?
    private var requestedVanish = false
    private var lastHandCheck = -Double.infinity
    private var lastPreview = -Double.infinity
    private var lastPersonCheck = -Double.infinity
    private var lastObjectCheck = -Double.infinity
    private var person: SubjectMask?
    private var object: SubjectMask?
    private var objectPoint: CGPoint?
    private var objectBounds: CGRect?
    public private(set) var subject: EffectSubject = .person
    public var gesturesEnabled = true
    public var eyeTriggerEnabled = true {
        didSet { eyeGate.reset() }
    }
    public var eyeHoldTime: EyeHoldTime {
        get { eyeGate.holdTime }
        set { eyeGate.holdTime = newValue }
    }

    public convenience init(effect: any CameraEffect, size: VideoSize) throws {
        try self.init(effect: effect, size: size, personMaskProvider: nil)
    }

    init(effect: any CameraEffect, size: VideoSize,
         personMaskProvider: ((CVPixelBuffer) throws -> CVPixelBuffer?)?) throws {
        self.effect = effect
        self.size = size
        self.personMaskProvider = personMaskProvider
        buffers = try VideoBuffers(size: size)
        segmentation.qualityLevel = .balanced
        segmentation.outputPixelFormat = kCVPixelFormatType_OneComponent8
        handPose.maximumHandCount = 2
    }

    public func requestVanish() {
        if state.phase == .ready { requestedVanish = true }
    }

    public func returnToLive() {
        state.endEffect()
        animation = nil
        requestedVanish = false
        eyeGate.reset()
    }

    public func chooseSubject(_ subject: EffectSubject) {
        guard self.subject != subject else { return }
        returnToLive()
        self.subject = subject
        object = nil
        objectPoint = nil
        objectBounds = nil
        lastObjectCheck = -.infinity
    }

    public func selectObject(at point: CGPoint) {
        guard subject == .object, !state.phase.animating else { return }
        object = nil
        objectBounds = nil
        objectPoint = point
        lastObjectCheck = -.infinity
    }

    public func captureAfterCountdown() {
        guard !state.phase.animating else { return }
        reset()
        manualCaptureRequested = true
    }

    public func reset() {
        returnToLive()
        state.reset()
        reference = nil
        referenceSamples = nil
        frameSamples = nil
        movementSince = nil
        manualCaptureRequested = false
        manualCaptureTime = nil
        person = nil
        object = nil
        objectPoint = nil
        objectBounds = nil
        eyes = nil
        lastHandCheck = -.infinity
        lastPersonCheck = -.infinity
        lastObjectCheck = -.infinity
        lastEyeCheck = -.infinity
        lastPreview = -.infinity
        eyeTracker = EyeTracker()
        sequence = VNSequenceRequestHandler()
    }

    public func frame(_ input: CVPixelBuffer, at time: Double) throws -> ProcessedVideo {
        let pixels = try buffers.make()
        let fitted = FrameCompositor.fitted(CIImage(cvPixelBuffer: input), to: size.cgSize)
        context.render(fitted, to: pixels, bounds: size.bounds, colorSpace: colorSpace)
        let live = CIImage(cvPixelBuffer: pixels)

        // Restore the full live image as soon as the last birds leave.
        if state.phase == .disappearing, time - state.transitionStart >= effect.duration {
            returnToLive()
            return finishFrame(pixels, time: time, message: "Ready • Live")
        }

        let samples = brightness(of: pixels)
        let steady = frameSamples.map { previous in
            zip(samples, previous).reduce(0) { $0 + abs($1.0 - $1.1) } < samples.count * 6
        } ?? false
        frameSamples = samples

        if subject == .person || state.phase == .preparing {
            refreshPerson(in: pixels, time: time, interval: state.phase == .disappearing ? 0.045 : 0.12)
        } else if objectPoint != nil && (lastObjectCheck == -.infinity || state.phase == .disappearing) {
            refreshObject(in: pixels, time: time, interval: 0.15)
        }

        var message = "Step out of frame and keep the camera still."
        if manualCaptureRequested {
            manualCaptureRequested = false
            manualCaptureTime = time + 3
        }
        if let manualCaptureTime {
            if manualCaptureTime <= time {
                state.confirmEmptyRoom()
                reference = live
                referenceSamples = samples
                self.manualCaptureTime = nil
            } else {
                message = "Capturing the empty room in \(Int(ceil(manualCaptureTime - time)))…"
            }
        } else if state.observeRoom(time: time, empty: person.map { $0.coverage < 0.012 } ?? false, steady: steady) {
            reference = live
            referenceSamples = samples
        }

        if state.phase == .ready {
            if subject == .person {
                message = eyeTriggerEnabled ? "Ready • Close both eyes for \(eyeHoldTime.label) to use Sharingan." : "Ready"
            } else {
                message = object == nil ? "Click or tap the object to select it." : "Object selected"
            }
            if let referenceSamples, (person?.coverage ?? 0) < 0.35 {
                let changed = zip(samples, referenceSamples).filter { abs($0 - $1) > 27 }.count
                if changed > samples.count * 2 / 3 {
                    if movementSince == nil { movementSince = time }
                    if let movementSince, time - movementSince > 0.7 {
                        reset()
                        return finishFrame(pixels, time: time, message: "Room changed. Step out of frame to recapture.")
                    }
                } else {
                    movementSince = nil
                }
            }
        }

        if subject == .person, ((eyeTriggerEnabled && state.phase == .ready) || state.phase == .revealing),
           time - lastEyeCheck >= 0.075 {
            lastEyeCheck = time
            if let (tracked, reading, changedFace) = try? eyeTracker.eyes(in: pixels, size: size.cgSize) {
                eyes = tracked
                if changedFace { eyeGate.reset() }
                if state.phase == .ready, eyeGate.update(reading, time: time),
                   person?.isUsable(for: .person) == true {
                    _ = state.beginReveal(time: time)
                }
            } else {
                eyes = nil
                eyeGate.reset()
            }
        }

        var handTriggered = false
        if gesturesEnabled, subject == .person, state.phase == .ready, time - lastHandCheck >= 0.11 {
            lastHandCheck = time
            let aspect = size.cgSize.width / size.cgSize.height
            let hands = (try? readHands(in: pixels, aspect: aspect)) ?? []
            let presenter = person?.bounds.applying(CGAffineTransform(scaleX: aspect, y: 1)) ?? .zero
            handTriggered = state.gesture(touching: effect.isGesture(hands, presenter: presenter), time: time)
        }

        if state.phase == .ready {
            if requestedVanish || handTriggered {
                if startBirds(in: pixels, source: live, time: time) {
                    message = "Vanishing…"
                } else {
                    message = subject == .person ? "Step into view to use Itachi." : "Select a clearly visible object."
                }
            } else if eyeTriggerEnabled, subject == .person, let elapsed = eyeGate.elapsed(at: time) {
                message = elapsed >= eyeHoldTime.rawValue
                    ? "Open your eyes for Sharingan."
                    : "Keep both eyes closed…"
            }
        }
        requestedVanish = false

        if state.phase == .revealing {
            let elapsed = time - state.transitionStart
            if elapsed >= SharinganOverlay.duration {
                if !startBirds(in: pixels, source: live, time: time) {
                    returnToLive()
                    return finishFrame(pixels, time: time, message: "Step into view to use Itachi.")
                }
            } else {
                let reveal: CIImage
                if let eyes, time - lastEyeCheck < 0.25 {
                    reveal = SharinganOverlay.composite(over: live, tracking: eyes, elapsed: elapsed)
                } else {
                    reveal = live
                }
                return try renderFrame(reveal, time: time, message: "Sharingan")
            }
        }

        if state.phase == .disappearing, let animation, let reference {
            let latestMask = (subject == .person ? person : object)?.image
            let room = latestMask.map { FrameCompositor.cleanRoom(live: live, reference: reference, personMask: $0) }
                ?? live
            let effectFrame = animation.render(room: room, subject: live, mask: latestMask,
                                               elapsed: time - state.transitionStart)
            return try renderFrame(effectFrame, time: time, message: "Vanishing…")
        }
        return finishFrame(pixels, time: time, message: message)
    }

    private func startBirds(in pixels: CVPixelBuffer, source: CIImage, time: Double) -> Bool {
        if subject == .person {
            refreshPerson(in: pixels, time: time, interval: 0)
        } else {
            refreshObject(in: pixels, time: time, interval: 0)
        }
        let selected = subject == .person ? person : object
        guard let selected, selected.isUsable(for: subject), !selected.points.isEmpty, state.beginVanish(time: time)
        else { return false }
        let bounds = selected.bounds.applying(CGAffineTransform(scaleX: size.cgSize.width, y: size.cgSize.height))
        animation = effect.start(subject: source, mask: selected.image, bounds: bounds, silhouette: selected.points)
        eyeGate.reset()
        return true
    }

    private func refreshPerson(in pixels: CVPixelBuffer, time: Double, interval: Double) {
        guard time > lastPersonCheck, time - lastPersonCheck >= interval else { return }
        lastPersonCheck = time
        do {
            let mask: CVPixelBuffer?
            if let personMaskProvider {
                mask = try personMaskProvider(pixels)
            } else {
                try sequence.perform([segmentation], on: pixels)
                mask = segmentation.results?.first?.pixelBuffer
            }
            person = mask.flatMap { SubjectMask(buffer: $0, videoBounds: size.bounds) }
        } catch {
            person = nil
        }
    }

    private func refreshObject(in pixels: CVPixelBuffer, time: Double, interval: Double) {
        guard let objectPoint, time > lastObjectCheck, time - lastObjectCheck >= interval else { return }
        lastObjectCheck = time
        do {
            let handler = VNImageRequestHandler(cvPixelBuffer: pixels)
            try handler.perform([foreground])
            let mask = foreground.results?.first.flatMap {
                SubjectMask(buffer: $0.instanceMask, videoBounds: size.bounds, selecting: objectPoint)
            }
            guard let mask, mask.isUsable(for: .object) else {
                object = nil
                return
            }
            if let objectBounds {
                let overlap = objectBounds.intersection(mask.bounds)
                guard !overlap.isNull, overlap.width * overlap.height >= mask.bounds.width * mask.bounds.height * 0.25
                else { object = nil; return }
            }
            object = mask
            objectBounds = mask.bounds
            let center = CGPoint(x: mask.bounds.midX * size.cgSize.width, y: mask.bounds.midY * size.cgSize.height)
            if let point = mask.points.min(by: { hypot($0.x - center.x, $0.y - center.y) <
                                                hypot($1.x - center.x, $1.y - center.y) }) {
                self.objectPoint = CGPoint(x: point.x / size.cgSize.width, y: point.y / size.cgSize.height)
            }
        } catch {
            object = nil
        }
    }

    private func renderFrame(_ image: CIImage, time: Double, message: String) throws -> ProcessedVideo {
        let output = try buffers.make()
        context.render(image, to: output, bounds: size.bounds, colorSpace: colorSpace)
        return finishFrame(output, time: time, message: message)
    }

    private func finishFrame(_ pixels: CVPixelBuffer, time: Double, message: String) -> ProcessedVideo {
        var preview: CGImage?
        if time - lastPreview >= 0.032 {
            preview = context.createCGImage(CIImage(cvPixelBuffer: pixels), from: size.bounds)
            lastPreview = time
        }
        return ProcessedVideo(pixels: pixels, preview: preview, phase: state.phase, message: message)
    }

    private func brightness(of buffer: CVPixelBuffer) -> [Int] {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let bytes = CVPixelBufferGetBaseAddress(buffer)?.assumingMemoryBound(to: UInt8.self) else { return [] }
        let stride = CVPixelBufferGetBytesPerRow(buffer)
        return (0..<12).flatMap { y in
            (0..<16).map { x in
                let i = ((y * 2 + 1) * size.height / 24) * stride + ((x * 2 + 1) * size.width / 32) * 4
                let blue = Int(bytes[i]), green = Int(bytes[i + 1]), red = Int(bytes[i + 2])
                return (29 * blue + 150 * green + 77 * red) >> 8
            }
        }
    }

    private func readHands(in pixels: CVPixelBuffer, aspect: CGFloat) throws -> [HandPose] {
        try sequence.perform([handPose], on: pixels)
        let palm: [VNHumanHandPoseObservation.JointName] = [.indexMCP, .middleMCP, .ringMCP, .littleMCP]
        let contacts: [VNHumanHandPoseObservation.JointName] = [
            .thumbTip, .thumbIP, .indexTip, .indexMCP, .middleTip, .middlePIP, .ringTip, .littleTip, .littleMCP
        ]
        return (handPose.results ?? []).compactMap { observation in
            func point(_ name: VNHumanHandPoseObservation.JointName) -> CGPoint? {
                guard let found = try? observation.recognizedPoint(name), found.confidence >= 0.25 else { return nil }
                return CGPoint(x: found.location.x * aspect, y: found.location.y)
            }
            guard let wrist = point(.wrist) else { return nil }
            return HandPose(wrist: wrist, palm: palm.compactMap(point), contacts: contacts.compactMap(point))
        }
    }
}
