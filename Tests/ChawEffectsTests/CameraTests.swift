import CoreImage
import XCTest
@testable import ChawEffects

final class CameraTests: XCTestCase {
    func testCalibrationRequiresOneSteadySecondWithoutPresenter() {
        var state = EffectState()
        XCTAssertFalse(state.observeRoom(time: 0, empty: true, steady: true))
        XCTAssertFalse(state.observeRoom(time: 0.7, empty: false, steady: true))
        XCTAssertFalse(state.observeRoom(time: 1, empty: true, steady: true))
        XCTAssertFalse(state.observeRoom(time: 1.5, empty: true, steady: false))
        XCTAssertFalse(state.observeRoom(time: 2, empty: true, steady: true))
        XCTAssertFalse(state.observeRoom(time: 2.9, empty: true, steady: true))
        XCTAssertTrue(state.observeRoom(time: 3, empty: true, steady: true))
        XCTAssertEqual(state.phase, .ready)
        state.reset()
        XCTAssertEqual(state.phase, .preparing)
    }

    func testOverlappingTriggersCannotRestartAnAnimation() {
        var state = EffectState()
        XCTAssertFalse(state.beginVanish(time: 0))
        state.confirmEmptyRoom()
        XCTAssertTrue(state.gesture(touching: true, time: 1))
        XCTAssertTrue(state.beginReveal(time: 1))
        XCTAssertFalse(state.beginReveal(time: 1))
        XCTAssertTrue(state.beginVanish(time: 2.25))
        XCTAssertFalse(state.beginVanish(time: 2.30))
        state.endEffect()
        XCTAssertEqual(state.phase, .ready)
    }

    func testSharinganIgnoresBlinksAndTriggersAfterOneAndAHalfSeconds() {
        var gate = EyeClosureGate()
        for tick in 0..<5 {
            XCTAssertFalse(gate.update(.closed, time: Double(tick) / 10))
        }
        XCTAssertFalse(gate.update(.open, time: 0.5))
        for tick in 0..<14 {
            XCTAssertFalse(gate.update(.closed, time: 2 + Double(tick) / 10))
        }
        XCTAssertFalse(gate.update(.open, time: 3.4))
        for tick in 0..<15 {
            XCTAssertFalse(gate.update(.closed, time: 5 + Double(tick) / 10))
        }
        XCTAssertTrue(gate.update(.open, time: 6.5))
        XCTAssertFalse(gate.update(.open, time: 6.6))

        XCTAssertFalse(gate.update(.closed, time: 10))
        XCTAssertFalse(gate.update(.unavailable, time: 10.4))
        XCTAssertFalse(gate.update(.closed, time: 13.0))
        XCTAssertFalse(gate.update(.open, time: 13.1))
    }

    func testChangingEyeHoldTimeRestartsTheCurrentHold() {
        var gate = EyeClosureGate()
        for tick in 0..<15 {
            XCTAssertFalse(gate.update(.closed, time: Double(tick) / 10))
        }
        gate.holdTime = .oneSecond
        XCTAssertFalse(gate.update(.open, time: 1.5))
        for tick in 0..<10 {
            XCTAssertFalse(gate.update(.closed, time: 3 + Double(tick) / 10))
        }
        XCTAssertTrue(gate.update(.open, time: 4))
        XCTAssertEqual(gate.holdTime, .oneSecond)
    }

    func testHandsMustTouchNearTorso() {
        let body = CGRect(x: 0.25, y: 0.1, width: 0.5, height: 0.8)
        func hand(x: CGFloat, y: CGFloat, side: CGFloat) -> HandPose {
            HandPose(wrist: CGPoint(x: x, y: y - 0.06),
                     palm: [CGPoint(x: x - 0.01, y: y), CGPoint(x: x, y: y + 0.01), CGPoint(x: x + 0.01, y: y)],
                     contacts: [CGPoint(x: x + side * 0.035, y: y + 0.02)])
        }
        XCTAssertTrue(ItachiGesture.touching([hand(x: 0.46, y: 0.50, side: 1), hand(x: 0.54, y: 0.50, side: -1)],
                                              presenter: body))
        XCTAssertFalse(ItachiGesture.touching([hand(x: 0.42, y: 0.90, side: 1), hand(x: 0.58, y: 0.90, side: -1)],
                                               presenter: body))
        XCTAssertFalse(ItachiGesture.touching([hand(x: 0.25, y: 0.50, side: 1), hand(x: 0.75, y: 0.50, side: -1)],
                                               presenter: body))
    }

    func testChangingLiveBackgroundRemainsVisibleDuringItachi() throws {
        let extent = CGRect(x: 0, y: 0, width: 160, height: 90)
        let silhouette = CGRect(x: 55, y: 15, width: 50, height: 60)
        let corner = CGRect(x: 8, y: 8, width: 12, height: 12)
        let reference = CIImage(color: .blue).cropped(to: extent)
        let live = CIImage(color: .red).cropped(to: extent)
        let moved = CIImage(color: .green).cropped(to: corner).composited(over: live)
        let mask = CIImage(color: .white).cropped(to: silhouette)
            .composited(over: CIImage(color: .black).cropped(to: extent))
        let room = FrameCompositor.cleanRoom(live: live, reference: reference, personMask: mask)
        let changedRoom = FrameCompositor.cleanRoom(live: moved, reference: reference, personMask: mask)
        XCTAssertEqual(pixel(room, x: 70, y: 40), pixel(reference, x: 70, y: 40))
        XCTAssertEqual(pixel(room, x: 10, y: 10), pixel(live, x: 10, y: 10))
        XCTAssertEqual(pixel(changedRoom, x: 10, y: 10), pixel(moved, x: 10, y: 10))

        let effects = try EffectCatalog.makeEffects()
        XCTAssertEqual(effects.map(\.id), ["itachi"])
        let effect = try XCTUnwrap(effects.first)
        XCTAssertEqual(effect.duration, 2.5)
        let animation = effect.start(subject: live, mask: mask, bounds: silhouette, silhouette: [])
        let first = animation.render(room: room, elapsed: 0)
        let middle = animation.render(room: room, elapsed: 1.1)
        let changed = animation.render(room: changedRoom, elapsed: 1.1)
        let end = animation.render(room: changedRoom, elapsed: 4)
        XCTAssertEqual(pixel(first, x: 70, y: 40), pixel(live, x: 70, y: 40))
        XCTAssertEqual(pixel(middle, x: 10, y: 10), pixel(live, x: 10, y: 10))
        XCTAssertEqual(pixel(changed, x: 10, y: 10), pixel(moved, x: 10, y: 10))
        XCTAssertEqual(pixel(end, x: 10, y: 10), pixel(moved, x: 10, y: 10))

        let isolatedFlock = effect.start(subject: live, mask: mask, bounds: silhouette, silhouette: [])
            .render(room: live, elapsed: 0.23)
        let bodyRed = pixel(live, x: 80, y: 70)[0]
        XCTAssertLessThan((75...87).map { pixel(isolatedFlock, x: $0, y: 70)[0] }.min() ?? 255, bodyRed - 20)
        XCTAssertEqual(pixel(isolatedFlock, x: 10, y: 10), pixel(live, x: 10, y: 10))
    }

    func testObjectSelectionUsesOnlyTheTappedMaskLabel() throws {
        let size = VideoSize(160, 100)
        let labels = try makeMask(size: size)
        fillLabels(labels, rectangle: CGRect(x: 20, y: 10, width: 30, height: 20), value: 7)
        fillLabels(labels, rectangle: CGRect(x: 90, y: 50, width: 25, height: 30), value: 8)
        let selected = try XCTUnwrap(SubjectMask(buffer: labels, videoBounds: size.bounds,
                                                 selecting: CGPoint(x: 0.20, y: 0.80)))
        XCTAssertTrue(selected.isUsable(for: .object))
        XCTAssertTrue(selected.points.allSatisfy { (20..<50).contains(Int($0.x)) && (70..<90).contains(Int($0.y)) })
        XCTAssertGreaterThan(pixel(selected.image, x: 34, y: 80)[0], 240)
        XCTAssertEqual(pixel(selected.image, x: 100, y: 30)[0], 0)
        XCTAssertNil(SubjectMask(buffer: labels, videoBounds: size.bounds, selecting: CGPoint(x: 0.02, y: 0.02)))
    }

    func testSharinganOverlaysBothIrisesAndOnlyOneEyeBleeds() throws {
        let extent = CGRect(x: 0, y: 0, width: 240, height: 160)
        let live = CIImage(color: CIColor(red: 0.70, green: 0.58, blue: 0.45)).cropped(to: extent)
        func eye(x: CGFloat) throws -> EyeGeometry {
            try XCTUnwrap(EyeGeometry(outline: [
                CGPoint(x: x - 19, y: 90), CGPoint(x: x - 7, y: 96), CGPoint(x: x + 7, y: 96),
                CGPoint(x: x + 19, y: 90), CGPoint(x: x + 7, y: 84), CGPoint(x: x - 7, y: 84)
            ], pupil: CGPoint(x: x, y: 90)))
        }
        let eyes = TrackedEyes(eyes: [try eye(x: 86), try eye(x: 149)])
        let early = SharinganOverlay.composite(over: live, tracking: eyes, elapsed: 0.08)
        let late = SharinganOverlay.composite(over: live, tracking: eyes, elapsed: 1.1)
        func difference(_ image: CIImage, x: Int, y: Int) -> Int {
            zip(pixel(image, x: x, y: y), pixel(live, x: x, y: y)).map { abs(Int($0) - Int($1)) }.max() ?? 0
        }
        XCTAssertGreaterThan(difference(early, x: 86, y: 90), 20)
        XCTAssertGreaterThan(difference(early, x: 149, y: 90), 20)
        XCTAssertLessThanOrEqual((71...109).map { difference(early, x: $0, y: 71) }.max() ?? 0, 1)
        XCTAssertGreaterThan((71...109).map { difference(late, x: $0, y: 71) }.max() ?? 0, 20)
        XCTAssertLessThanOrEqual((134...172).map { difference(late, x: $0, y: 71) }.max() ?? 0, 1)
        XCTAssertLessThanOrEqual(difference(late, x: 86, y: 105), 1)
        XCTAssertLessThanOrEqual(difference(late, x: 16, y: 16), 1)
    }

    func testOutputReturnsToFullCurrentVideoWhenVanishFinishes() throws {
        let size = VideoSize(160, 90)
        let pool = try VideoBuffers(size: size)
        let context = CIContext()
        let empty = try makeMask(size: size)
        let subject = try makeMask(size: size)
        fillLabels(subject, rectangle: CGRect(x: 52, y: 12, width: 56, height: 70), value: 255)
        var presenter = false
        let effect = try ItachiEffect()
        let processor = try VideoProcessor(effect: effect, size: size, personMaskProvider: { _ in
            presenter ? subject : empty
        })
        processor.gesturesEnabled = false
        processor.eyeTriggerEnabled = false
        func frame(_ color: CIColor) throws -> CVPixelBuffer {
            let buffer = try pool.make()
            context.render(CIImage(color: color).cropped(to: size.bounds), to: buffer)
            return buffer
        }
        let room = try frame(.blue)
        _ = try processor.frame(room, at: 0)
        _ = try processor.frame(room, at: 0.2)
        XCTAssertEqual(try processor.frame(room, at: 1.3).phase, .ready)
        presenter = true
        processor.requestVanish()
        XCTAssertEqual(try processor.frame(frame(.red), at: 1.5).phase, .disappearing)
        let green = try frame(.green)
        let output = try processor.frame(green, at: 1.5 + effect.duration + 0.03)
        XCTAssertEqual(output.phase, .ready)
        XCTAssertEqual(pixel(CIImage(cvPixelBuffer: output.pixels), x: 80, y: 45),
                       pixel(CIImage(cvPixelBuffer: green), x: 80, y: 45))
    }

    func testVisionProcessorCanManuallyCaptureWithSyntheticVideo() throws {
        let size = VideoSize(160, 90)
        let context = CIContext()
        let pixels = try VideoBuffers(size: size).make()
        let image = CIImage(color: CIColor(red: 0.36, green: 0.34, blue: 0.31)).cropped(to: size.bounds)
        context.render(image, to: pixels)
        let processor = try VideoProcessor(effect: ItachiEffect(), size: size)
        processor.gesturesEnabled = false
        XCTAssertEqual(try processor.frame(pixels, at: 0).phase, .preparing)
        processor.captureAfterCountdown()
        XCTAssertEqual(try processor.frame(pixels, at: 0.1).phase, .preparing)
        XCTAssertEqual(try processor.frame(pixels, at: 2).phase, .preparing)
        XCTAssertEqual(try processor.frame(pixels, at: 3.2).phase, .ready)
        processor.reset()
        XCTAssertEqual(try processor.frame(pixels, at: 3.3).phase, .preparing)
    }

    private func makeMask(size: VideoSize) throws -> CVPixelBuffer {
        var pixels: CVPixelBuffer?
        XCTAssertEqual(CVPixelBufferCreate(kCFAllocatorDefault, size.width, size.height,
                                           kCVPixelFormatType_OneComponent8, nil, &pixels), kCVReturnSuccess)
        let mask = try XCTUnwrap(pixels)
        fillLabels(mask, rectangle: size.bounds, value: 0)
        return mask
    }

    private func fillLabels(_ mask: CVPixelBuffer, rectangle: CGRect, value: UInt8) {
        CVPixelBufferLockBaseAddress(mask, [])
        defer { CVPixelBufferUnlockBaseAddress(mask, []) }
        let bytes = CVPixelBufferGetBaseAddress(mask)!.assumingMemoryBound(to: UInt8.self)
        let stride = CVPixelBufferGetBytesPerRow(mask)
        for row in Int(rectangle.minY)..<Int(rectangle.maxY) {
            for col in Int(rectangle.minX)..<Int(rectangle.maxX) {
                bytes[row * stride + col] = value
            }
        }
    }

    private func pixel(_ image: CIImage, x: Int, y: Int) -> [UInt8] {
        let context = CIContext(options: [.useSoftwareRenderer: true])
        let color = CGColorSpace(name: CGColorSpace.sRGB)!
        var bytes = [UInt8](repeating: 0, count: 4)
        bytes.withUnsafeMutableBytes { bytes in
            context.render(image, toBitmap: bytes.baseAddress!, rowBytes: 4,
                           bounds: CGRect(x: x, y: y, width: 1, height: 1), format: .RGBA8, colorSpace: color)
        }
        return bytes
    }
}
