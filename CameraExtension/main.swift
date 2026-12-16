import ChawEffects
import CoreImage
import CoreMedia
import CoreMediaIO
import Foundation
import Security
import os

private let logger = Logger(subsystem: ChawIdentity.extensionID, category: "video")

final class ChawStream: NSObject, CMIOExtensionStreamSource {
    weak var owner: ChawDevice?
    private let isSink: Bool
    let formats: [CMIOExtensionStreamFormat]
    var activeFormatIndex = 0

    lazy var stream = CMIOExtensionStream(localizedName: isSink ? "Chaw Camera Input" : "Chaw Camera",
                                         streamID: isSink ? ChawIdentity.sinkID : ChawIdentity.sourceID,
                                         direction: isSink ? .sink : .source, clockType: .hostTime, source: self)

    init(owner: ChawDevice, sink: Bool, format: CMIOExtensionStreamFormat) {
        self.owner = owner
        isSink = sink
        formats = [format]
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.streamActiveFormatIndex, .streamFrameDuration] }

    func streamProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionStreamProperties {
        let result = CMIOExtensionStreamProperties(dictionary: [:])
        if properties.contains(.streamActiveFormatIndex) { result.activeFormatIndex = activeFormatIndex }
        if properties.contains(.streamFrameDuration) { result.frameDuration = CMTime(value: 1, timescale: 30) }
        return result
    }

    func setStreamProperties(_ properties: CMIOExtensionStreamProperties) throws {
        if let index = properties.activeFormatIndex, index != 0 {
            throw NSError(domain: ChawIdentity.extensionID, code: 1)
        }
    }

    func authorizedToStartStream(for client: CMIOExtensionClient) -> Bool {
        !isSink || (owner?.authorizeSink(client) ?? false)
    }

    func startStream() throws { owner?.start(sink: isSink) }
    func stopStream() throws { owner?.stop(sink: isSink) }
}

final class ChawDevice: NSObject, CMIOExtensionDeviceSource {
    private let queue = DispatchQueue(label: "ChawCamera.extension")
    private let neutral: CVPixelBuffer
    private var sourceClients = 0
    private var sinkClient: CMIOExtensionClient?
    private var sinkStarted = false
    private var sinkGeneration = 0
    private var consuming = false
    private var timer: DispatchSourceTimer?
    private var latest: (buffer: CVPixelBuffer, time: Double)?
    private let format: CMIOExtensionStreamFormat
    private let writerRequirement: SecRequirement?
    lazy var source = ChawStream(owner: self, sink: false, format: format)
    lazy var sink = ChawStream(owner: self, sink: true, format: format)
    lazy var device = CMIOExtensionDevice(localizedName: ChawIdentity.cameraName, deviceID: ChawIdentity.deviceID,
                                         legacyDeviceID: ChawIdentity.deviceID.uuidString, source: self)

    override init() {
        do {
            let size = VideoSize.landscape
            neutral = try VideoBuffers(size: size).make()
            let background = CIImage(color: CIColor(red: 0.055, green: 0.043, blue: 0.060)).cropped(to: size.bounds)
            CIContext().render(background, to: neutral)
            let frame = try VideoBuffers.sample(neutral, time: .zero)
            guard let description = CMSampleBufferGetFormatDescription(frame) else { throw VideoError.buffer }
            let duration = CMTime(value: 1, timescale: 30)
            format = CMIOExtensionStreamFormat(formatDescription: description, maxFrameDuration: duration,
                                              minFrameDuration: duration, validFrameDurations: nil)
        } catch {
            fatalError("Could not initialize the Chaw Camera format.")
        }
        var ownCode: SecCode?
        var ownStaticCode: SecStaticCode?
        var signing: CFDictionary?
        var requirement: SecRequirement?
        if SecCodeCopySelf([], &ownCode) == errSecSuccess, let ownCode,
           SecCodeCopyStaticCode(ownCode, [], &ownStaticCode) == errSecSuccess, let ownStaticCode,
           SecCodeCopySigningInformation(ownStaticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &signing) == errSecSuccess,
           let team = (signing as? [String: Any])?[kSecCodeInfoTeamIdentifier as String] as? String,
           team.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber) }) {
            let expression = "anchor apple generic and identifier \"\(ChawIdentity.macAppID)\" and certificate leaf[subject.OU] = \"\(team)\""
            SecRequirementCreateWithString(expression as CFString, [], &requirement)
        }
        writerRequirement = requirement
        super.init()
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.deviceModel, .deviceTransportType] }

    func deviceProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionDeviceProperties {
        let result = CMIOExtensionDeviceProperties(dictionary: [:])
        if properties.contains(.deviceModel) { result.model = ChawIdentity.cameraName }
        if properties.contains(.deviceTransportType) { result.transportType = 0x76697274 }
        return result
    }

    func setDeviceProperties(_ properties: CMIOExtensionDeviceProperties) throws {}

    func authorizeSink(_ client: CMIOExtensionClient) -> Bool {
        guard let writerRequirement else { return false }
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid as String: client.pid] as CFDictionary,
                                             [], &code) == errSecSuccess,
              let code, SecCodeCheckValidity(code, [], writerRequirement) == errSecSuccess else { return false }
        return queue.sync {
            guard sinkClient == nil || sinkClient?.clientID == client.clientID else { return false }
            sinkClient = client
            return true
        }
    }

    func disconnect(_ client: CMIOExtensionClient) {
        queue.async {
            if self.sinkClient?.clientID == client.clientID { self.stopSink() }
        }
    }

    func start(sink isSink: Bool) {
        queue.async {
            if isSink { self.sinkStarted = true } else { self.sourceClients += 1 }
            self.updateTimer()
        }
    }

    func stop(sink isSink: Bool) {
        queue.async {
            if isSink { self.stopSink() } else { self.sourceClients = max(0, self.sourceClients - 1) }
            self.updateTimer()
        }
    }

    private func stopSink() {
        sinkStarted = false
        sinkGeneration += 1
        sinkClient = nil
        consuming = false
        latest = nil
        updateTimer()
    }

    private func updateTimer() {
        if sinkStarted || sourceClients > 0 {
            guard timer == nil else { return }
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .nanoseconds(33_333_333), leeway: .milliseconds(2))
            timer.setEventHandler { [weak self] in self?.tick() }
            self.timer = timer
            timer.resume()
        } else {
            timer?.cancel()
            timer = nil
        }
    }

    private func tick() {
        if let client = sinkClient, sinkStarted, !consuming {
            consuming = true
            let generation = sinkGeneration
            sink.stream.consumeSampleBuffer(from: client) { [weak self] sample, sequence, _, _, error in
                guard let self else { return }
                self.queue.async {
                    guard self.sinkGeneration == generation else { return }
                    self.consuming = false
                    if let sample {
                        if let image = CMSampleBufferGetImageBuffer(sample),
                           CVPixelBufferGetWidth(image) == 960, CVPixelBufferGetHeight(image) == 540,
                           CVPixelBufferGetPixelFormatType(image) == kCVPixelFormatType_32BGRA {
                            self.latest = (image, ProcessInfo.processInfo.systemUptime)
                        }
                        self.sink.stream.notifyScheduledOutputChanged(CMIOExtensionScheduledOutput(
                            sequenceNumber: sequence, hostTimeInNanoseconds: DispatchTime.now().uptimeNanoseconds
                        ))
                    } else if let error {
                        logger.debug("Waiting for host frames: \(error.localizedDescription, privacy: .public)")
                    }
                }
            }
        }
        if let latest, ProcessInfo.processInfo.systemUptime - latest.time >= 0.65 { self.latest = nil }
        guard sourceClients > 0 else { return }
        let now = CMClockGetTime(CMClockGetHostTimeClock())
        if let sample = try? VideoBuffers.sample(latest?.buffer ?? neutral, time: now) {
            source.stream.send(sample, discontinuity: [], hostTimeInNanoseconds: UInt64(max(0, now.seconds * 1e9)))
        }
    }
}

final class ChawProvider: NSObject, CMIOExtensionProviderSource {
    private let camera = ChawDevice()
    lazy var provider = CMIOExtensionProvider(source: self, clientQueue: nil)

    func register() throws {
        try camera.device.addStream(camera.source.stream)
        try camera.device.addStream(camera.sink.stream)
        try provider.addDevice(camera.device)
    }

    var availableProperties: Set<CMIOExtensionProperty> { [.providerManufacturer] }

    func providerProperties(forProperties properties: Set<CMIOExtensionProperty>) throws -> CMIOExtensionProviderProperties {
        let result = CMIOExtensionProviderProperties(dictionary: [:])
        if properties.contains(.providerManufacturer) { result.manufacturer = "Chaw Camera" }
        return result
    }

    func setProviderProperties(_ properties: CMIOExtensionProviderProperties) throws {}
    func connect(to client: CMIOExtensionClient) throws {}
    func disconnect(from client: CMIOExtensionClient) { camera.disconnect(client) }
}

let service = ChawProvider()
do {
    try service.register()
    CMIOExtensionProvider.startService(provider: service.provider)
    CFRunLoopRun()
} catch {
    logger.error("Could not register Chaw Camera: \(error.localizedDescription, privacy: .public)")
    exit(EXIT_FAILURE)
}
