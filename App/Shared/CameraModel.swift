import AVFoundation
import ChawEffects
import Combine
import CoreGraphics
import CoreMedia
import Foundation

protocol FrameDestination: AnyObject {
    func send(_ buffer: CVPixelBuffer, time: CMTime)
    func close()
}

struct CaptureChoice: Identifiable, Equatable {
    let id: String
    let name: String
}

private struct PreviewSnapshot {
    let image: CGImage
    let phase: EffectPhase
    let message: String
}

private final class PreviewMailbox {
    private let lock = NSLock()
    private var latest: PreviewSnapshot?
    private var scheduled = false

    func publish(_ snapshot: PreviewSnapshot, delivery: @escaping (PreviewSnapshot) -> Void) {
        lock.lock()
        latest = snapshot
        let needsDelivery = !scheduled
        scheduled = true
        lock.unlock()
        guard needsDelivery else { return }
        DispatchQueue.main.async {
            self.lock.lock()
            let snapshot = self.latest
            self.latest = nil
            self.scheduled = false
            self.lock.unlock()
            if let snapshot { delivery(snapshot) }
        }
    }
}

final class CameraModel: NSObject, ObservableObject, AVCaptureVideoDataOutputSampleBufferDelegate {
    @Published private(set) var image: CGImage?
    @Published private(set) var phase: EffectPhase = .preparing
    @Published private(set) var status = "Starting camera…"
    @Published private(set) var choices: [CaptureChoice] = []
    @Published private(set) var selectedID = ""
    @Published private(set) var requestingPermission = false
    @Published private(set) var permissionDenied = false
    @Published private(set) var active = false
    @Published private(set) var subject: EffectSubject = .person
    @Published var gesturesEnabled = true {
        didSet {
            let enabled = gesturesEnabled
            UserDefaults.standard.set(enabled, forKey: "ChawGesturesEnabled")
            queue.async { self.processor?.gesturesEnabled = enabled }
        }
    }
    @Published var eyeTriggerEnabled = true {
        didSet {
            let enabled = eyeTriggerEnabled
            UserDefaults.standard.set(enabled, forKey: "ChawEyeTriggerEnabled")
            queue.async { self.processor?.eyeTriggerEnabled = enabled }
        }
    }
    @Published var eyeHoldTime = EyeHoldTime.standard {
        didSet {
            let holdTime = eyeHoldTime
            UserDefaults.standard.set(holdTime.rawValue, forKey: "ChawEyeHoldTime")
            queue.async { self.processor?.eyeHoldTime = holdTime }
        }
    }

    private let session = AVCaptureSession()
    private let output = AVCaptureVideoDataOutput()
    private let queue = DispatchQueue(label: "ChawCamera.frames", qos: .userInitiated)
    private let mailbox = PreviewMailbox()
    private var processor: VideoProcessor?
    private var destination: FrameDestination?
    private var framesFailed = false
    private var lastInputSize: VideoSize?
    private var observers: [NSObjectProtocol] = []
    private var shouldRun = false
    private var wantsCamera = false
    private var revision = 0
    private var captureRevision = 0

    override init() {
        super.init()
        gesturesEnabled = UserDefaults.standard.object(forKey: "ChawGesturesEnabled") as? Bool ?? true
        eyeTriggerEnabled = UserDefaults.standard.object(forKey: "ChawEyeTriggerEnabled") as? Bool ?? true
        eyeHoldTime = EyeHoldTime(rawValue: UserDefaults.standard.double(forKey: "ChawEyeHoldTime")) ?? .standard
        let center = NotificationCenter.default
        for name in [AVCaptureDevice.wasConnectedNotification, AVCaptureDevice.wasDisconnectedNotification] {
            observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                guard let self, self.wantsCamera else { return }
                self.refreshChoices()
                if !self.choices.contains(where: { $0.id == self.selectedID }) { self.start() }
            })
        }
        observers.append(center.addObserver(forName: AVCaptureSession.runtimeErrorNotification,
                                            object: session, queue: .main) { [weak self] _ in
            guard let self, self.wantsCamera else { return }
            self.status = "The camera stopped. Try opening it again."
            self.active = false
            self.queue.async { self.stopCapture() }
        })
    }

    deinit { for observer in observers { NotificationCenter.default.removeObserver(observer) } }

    private static func devices() -> [AVCaptureDevice] {
        #if os(macOS)
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera, .external, .continuityCamera]
        #else
        let types: [AVCaptureDevice.DeviceType] = [.builtInWideAngleCamera]
        #endif
        return AVCaptureDevice.DiscoverySession(deviceTypes: types, mediaType: .video, position: .unspecified)
            .devices.filter {
                $0.uniqueID.caseInsensitiveCompare(ChawIdentity.deviceID.uuidString) != .orderedSame
                    && $0.localizedName != ChawIdentity.cameraName && $0.localizedName != "OBS Virtual Camera"
            }
    }

    func refreshChoices() {
        choices = Self.devices().map { CaptureChoice(id: $0.uniqueID, name: $0.localizedName) }
    }

    func start() {
        wantsCamera = true
        let permission = AVCaptureDevice.authorizationStatus(for: .video)
        switch permission {
        case .authorized:
            permissionDenied = false
            refreshChoices()
            let saved = UserDefaults.standard.string(forKey: "ChawCameraID")
            #if os(iOS)
            let preferred = Self.devices().first(where: { $0.position == .front })?.uniqueID
            #else
            let preferred = Self.devices().first(where: { $0.deviceType == .builtInWideAngleCamera })?.uniqueID
            #endif
            guard let camera = choices.first(where: { $0.id == saved })?.id ?? preferred ?? choices.first?.id else {
                stop()
                wantsCamera = true
                status = "No camera is available. Connect a camera and try again."
                return
            }
            select(camera)
        case .notDetermined:
            guard !requestingPermission else { return }
            requestingPermission = true
            AVCaptureDevice.requestAccess(for: .video) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.requestingPermission = false
                    if self.wantsCamera { self.start() }
                }
            }
        default:
            permissionDenied = true
            status = "Allow camera access in Settings to open the preview."
        }
    }

    func select(_ id: String) {
        guard !id.isEmpty else { return }
        wantsCamera = true
        selectedID = id
        image = nil
        phase = .preparing
        active = false
        status = "Opening camera…"
        revision += 1
        let revision = revision
        let gesturesEnabled = gesturesEnabled
        let eyeTriggerEnabled = eyeTriggerEnabled
        let eyeHoldTime = eyeHoldTime
        let subject = subject
        queue.async {
            self.stopCapture()
            do {
                #if os(macOS)
                let size = VideoSize.landscape
                #else
                let size = VideoSize.portrait
                #endif
                guard let effect = try EffectCatalog.makeEffects().first else { throw EffectResourcesError.missingArt }
                self.processor = try VideoProcessor(effect: effect, size: size)
                self.processor?.gesturesEnabled = gesturesEnabled
                self.processor?.eyeTriggerEnabled = eyeTriggerEnabled
                self.processor?.eyeHoldTime = eyeHoldTime
                self.processor?.chooseSubject(subject)
                self.captureRevision = revision
                try self.configureCamera(id)
                self.shouldRun = true
                self.session.startRunning()
                guard self.session.isRunning else { throw CaptureError.unavailable }
                DispatchQueue.main.async {
                    guard self.revision == revision else { return }
                    UserDefaults.standard.set(id, forKey: "ChawCameraID")
                    self.active = true
                }
            } catch {
                self.stopCapture()
                DispatchQueue.main.async {
                    guard self.revision == revision else { return }
                    self.status = error.localizedDescription
                }
            }
        }
    }

    func vanish() { queue.async { self.processor?.requestVanish() } }

    func returnToLive() { queue.async { self.processor?.returnToLive() } }

    func chooseSubject(_ subject: EffectSubject) {
        self.subject = subject
        queue.async { self.processor?.chooseSubject(subject) }
    }

    func selectObject(at point: CGPoint) {
        guard subject == .object, !phase.animating else { return }
        queue.async { self.processor?.selectObject(at: point) }
    }

    func recapture() {
        phase = .preparing
        status = "Step out of frame and keep the camera still."
        queue.async { self.processor?.reset() }
    }

    func captureAfterCountdown() {
        phase = .preparing
        status = "Step out of frame. The room will be captured in three seconds."
        queue.async { self.processor?.captureAfterCountdown() }
    }

    func connect(_ destination: FrameDestination?) {
        queue.async {
            self.destination?.close()
            self.destination = destination
        }
    }

    func stop() {
        wantsCamera = false
        revision += 1
        active = false
        image = nil
        phase = .preparing
        status = "Camera off"
        queue.async { self.stopCapture() }
    }

    private func configureCamera(_ id: String) throws {
        guard let device = Self.devices().first(where: { $0.uniqueID == id }) else { throw CaptureError.unavailable }
        let input = try AVCaptureDeviceInput(device: device)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        session.inputs.forEach { session.removeInput($0) }
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        guard session.canAddInput(input) else { throw CaptureError.unavailable }
        session.addInput(input)
        if !session.outputs.contains(output) {
            output.alwaysDiscardsLateVideoFrames = true
            output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: Int(kCVPixelFormatType_32BGRA)]
            output.setSampleBufferDelegate(self, queue: queue)
            guard session.canAddOutput(output) else { throw CaptureError.unavailable }
            session.addOutput(output)
        }
        if let connection = output.connection(with: .video) {
            if connection.isVideoMirroringSupported {
                connection.automaticallyAdjustsVideoMirroring = false
                connection.isVideoMirrored = false
            }
            #if os(iOS)
            if connection.isVideoRotationAngleSupported(90) { connection.videoRotationAngle = 90 }
            #endif
        }
    }

    private func stopCapture() {
        shouldRun = false
        if session.isRunning { session.stopRunning() }
        processor = nil
        framesFailed = false
        lastInputSize = nil
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer,
                       from connection: AVCaptureConnection) {
        guard shouldRun, let processor, let buffer = CMSampleBufferGetImageBuffer(sample) else { return }
        let timestamp = CMSampleBufferGetPresentationTimeStamp(sample)
        let time = timestamp.seconds.isFinite ? timestamp.seconds : ProcessInfo.processInfo.systemUptime
        let size = VideoSize(CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer))
        if let lastInputSize, size != lastInputSize { processor.reset() }
        lastInputSize = size
        let revision = captureRevision
        do {
            let frame = try processor.frame(buffer, at: time)
            framesFailed = false
            destination?.send(frame.pixels, time: timestamp)
            if let image = frame.preview {
                mailbox.publish(PreviewSnapshot(image: image, phase: frame.phase, message: frame.message)) { [weak self] frame in
                    guard let self, self.revision == revision else { return }
                    self.image = frame.image
                    self.phase = frame.phase
                    self.status = frame.message
                }
            }
        } catch {
            if !framesFailed {
                framesFailed = true
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.revision == revision else { return }
                    self.status = "Tracking paused. Hold still while the camera recovers."
                }
            }
        }
    }
}

private enum CaptureError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Could not open that camera. Choose another camera or close the app using it." }
}
