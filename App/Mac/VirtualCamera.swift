import ChawEffects
import CoreMedia
import CoreMediaIO
import Foundation
import SystemExtensions

final class VirtualCamera: FrameDestination {
    private let update: (String) -> Void
    private var device: CMIODeviceID?
    private var stream: CMIOStreamID?
    private var bufferQueue: CMSimpleQueue?
    private var lastAttempt = -Double.infinity
    private var lastStatus = ""
    private var reportedLive = false
    private var fullSince: Double?

    init(update: @escaping (String) -> Void) { self.update = update }

    func send(_ buffer: CVPixelBuffer, time: CMTime) {
        if bufferQueue == nil {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastAttempt >= 0.8 else { return }
            lastAttempt = now
            open()
        }
        guard let bufferQueue else { return }
        if CMSimpleQueueGetCount(bufferQueue) >= min(2, CMSimpleQueueGetCapacity(bufferQueue)) {
            let now = ProcessInfo.processInfo.systemUptime
            if fullSince == nil { fullSince = now }
            if let fullSince, now - fullSince > 1 {
                close()
                report("Chaw Camera disconnected. Reconnecting…")
            }
            return
        }
        fullSince = nil
        guard let sample = try? VideoBuffers.sample(buffer, time: CMClockGetTime(CMClockGetHostTimeClock())) else { return }
        let retained = Unmanaged.passRetained(sample)
        if CMSimpleQueueEnqueue(bufferQueue, element: retained.toOpaque()) != noErr {
            retained.release()
            close()
            report("The virtual camera stopped. Reconnecting…")
        } else if !reportedLive {
            reportedLive = true
            report("Ready in Zoom and Meet as Chaw Camera.")
        }
    }

    private func open() {
        let devices = Self.ids(object: CMIOObjectID(kCMIOObjectSystemObject),
                               selector: CMIOObjectPropertySelector(kCMIOHardwarePropertyDevices))
        guard let target = devices.first(where: { id in
            Self.uid(id)?.caseInsensitiveCompare(ChawIdentity.deviceID.uuidString) == .orderedSame
        }) else {
            report("Enable Chaw Camera in System Settings to send video.")
            return
        }
        let streams = Self.ids(object: target, selector: CMIOObjectPropertySelector(kCMIODevicePropertyStreams),
                               scope: CMIOObjectPropertyScope(kCMIODevicePropertyScopeOutput))
        let candidates = streams.isEmpty
            ? Self.ids(object: target, selector: CMIOObjectPropertySelector(kCMIODevicePropertyStreams))
            : streams
        guard let output = candidates.first(where: { Self.direction($0) == 0 }) else {
            report("The Chaw Camera output stream is unavailable.")
            return
        }
        var queue: Unmanaged<CMSimpleQueue>?
        guard CMIOStreamCopyBufferQueue(output, { _, _, _ in }, nil, &queue) == noErr, let queue else {
            report("Could not connect to the Chaw Camera output stream.")
            return
        }
        let copied = queue.takeRetainedValue()
        guard CMIODeviceStartStream(target, output) == noErr else {
            report("Could not start Chaw Camera. Check that its extension is enabled.")
            var ignored: Unmanaged<CMSimpleQueue>?
            CMIOStreamCopyBufferQueue(output, nil, nil, &ignored)
            ignored?.release()
            return
        }
        device = target
        stream = output
        bufferQueue = copied
        reportedLive = false
        fullSince = nil
    }

    func close() {
        if let device, let stream {
            CMIODeviceStopStream(device, stream)
            var ignored: Unmanaged<CMSimpleQueue>?
            CMIOStreamCopyBufferQueue(stream, nil, nil, &ignored)
            ignored?.release()
        }
        device = nil
        stream = nil
        bufferQueue = nil
        reportedLive = false
        fullSince = nil
    }

    private func report(_ text: String) {
        guard text != lastStatus else { return }
        lastStatus = text
        DispatchQueue.main.async { [update] in update(text) }
    }

    private static func address(_ selector: CMIOObjectPropertySelector,
                                scope: CMIOObjectPropertyScope = CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal))
        -> CMIOObjectPropertyAddress {
        CMIOObjectPropertyAddress(mSelector: selector, mScope: scope,
                                  mElement: CMIOObjectPropertyElement(kCMIOObjectPropertyElementMain))
    }

    private static func ids(object: CMIOObjectID, selector: CMIOObjectPropertySelector,
                            scope: CMIOObjectPropertyScope = CMIOObjectPropertyScope(kCMIOObjectPropertyScopeGlobal))
        -> [CMIOObjectID] {
        var property = address(selector, scope: scope)
        var bytes: UInt32 = 0
        guard CMIOObjectGetPropertyDataSize(object, &property, 0, nil, &bytes) == noErr, bytes > 0 else { return [] }
        var values = [CMIOObjectID](repeating: 0, count: Int(bytes) / MemoryLayout<CMIOObjectID>.stride)
        var used: UInt32 = 0
        let result = values.withUnsafeMutableBytes {
            CMIOObjectGetPropertyData(object, &property, 0, nil, bytes, &used, $0.baseAddress)
        }
        return result == noErr ? Array(values.prefix(Int(used) / MemoryLayout<CMIOObjectID>.stride)) : []
    }

    private static func uid(_ device: CMIODeviceID) -> String? {
        var property = address(CMIOObjectPropertySelector(kCMIODevicePropertyDeviceUID))
        var value: Unmanaged<CFString>?
        var used: UInt32 = 0
        let size = UInt32(MemoryLayout.size(ofValue: value))
        guard CMIOObjectGetPropertyData(device, &property, 0, nil, size, &used, &value) == noErr,
              let value else { return nil }
        return value.takeRetainedValue() as String
    }

    private static func direction(_ stream: CMIOStreamID) -> UInt32? {
        var property = address(CMIOObjectPropertySelector(kCMIOStreamPropertyDirection))
        var value: UInt32 = 0
        var used: UInt32 = 0
        return CMIOObjectGetPropertyData(stream, &property, 0, nil, 4, &used, &value) == noErr ? value : nil
    }
}

final class CameraExtensionActivation: NSObject, ObservableObject, OSSystemExtensionRequestDelegate {
    @Published private(set) var status = ""
    @Published private(set) var pending = false

    func activate() {
        pending = true
        status = "Requesting camera activation…"
        let request = OSSystemExtensionRequest.activationRequest(forExtensionWithIdentifier: ChawIdentity.extensionID,
                                                                 queue: .main)
        request.delegate = self
        OSSystemExtensionManager.shared.submitRequest(request)
    }

    func requestNeedsUserApproval(_ request: OSSystemExtensionRequest) {
        pending = false
        status = "Approve Chaw Camera in System Settings → General → Login Items & Extensions → Camera Extensions."
    }

    func request(_ request: OSSystemExtensionRequest, didFinishWithResult result: OSSystemExtensionRequest.Result) {
        pending = false
        status = result == .completed ? "Camera extension enabled." : "Restart your Mac to finish enabling Chaw Camera."
    }

    func request(_ request: OSSystemExtensionRequest, didFailWithError error: Error) {
        pending = false
        let code = (error as NSError).code
        if code == OSSystemExtensionError.Code.unsupportedParentBundleLocation.rawValue {
            status = "Move Chaw Camera to Applications and open it there to enable video output."
        } else {
            status = "Could not enable Chaw Camera. \(error.localizedDescription)"
        }
    }

    func request(_ request: OSSystemExtensionRequest, actionForReplacingExtension existing: OSSystemExtensionProperties,
                 withExtension replacement: OSSystemExtensionProperties) -> OSSystemExtensionRequest.ReplacementAction {
        .replace
    }
}
