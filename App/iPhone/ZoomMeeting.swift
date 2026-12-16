import Accelerate
import AuthenticationServices
import AVFoundation
import ChawEffects
import CoreImage
import CryptoKit
import Foundation
import Security
import SwiftUI
import UIKit

struct JoinDetails: Equatable {
    let number: String
    let password: String

    init(_ input: String, password explicit: String) throws {
        let input = input.trimmingCharacters(in: .whitespacesAndNewlines)
        var number = input.filter { !$0.isWhitespace && $0 != "-" }
        var password = explicit
        if let url = URLComponents(string: input), url.scheme?.lowercased() == "https",
           let host = url.host?.lowercased(), host == "zoom.us" || host.hasSuffix(".zoom.us") {
            number = url.path.split(separator: "/").last.map(String.init) ?? ""
            if password.isEmpty { password = url.queryItems?.first(where: { $0.name == "pwd" })?.value ?? "" }
        }
        guard number.range(of: #"^[0-9]{9,11}$"#, options: .regularExpression) != nil else {
            throw ZoomFlowError("Enter a Zoom meeting ID or a zoom.us meeting link.")
        }
        self.number = number
        self.password = password
    }
}

struct ZoomFlowError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

@MainActor
final class ZoomSession: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    @Published private(set) var state: ChawMeetingState = .idle
    @Published private(set) var status = ""
    @Published private(set) var signedIn = false
    @Published private(set) var busy = false
    @Published private(set) var audioMuted = true
    @Published private(set) var videoMuted = true
    @Published private(set) var speakerAvailable = false
    let bridge = ChawZoomBridge()
    private var session: String?
    private var authBrowser: ASWebAuthenticationSession?
    private lazy var urlSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 15
        return URLSession(configuration: config)
    }()

    override init() {
        super.init()
        bridge.onState = { [weak self] state, message in
            Task { @MainActor in
                self?.state = state
                self?.status = message
            }
        }
        bridge.onMediaState = { [weak self] audioMuted, videoMuted in
            Task { @MainActor in
                self?.audioMuted = audioMuted
                self?.videoMuted = videoMuted
            }
        }
        bridge.onSpeakerAvailable = { [weak self] available in
            Task { @MainActor in self?.speakerAvailable = available }
        }
    }

    func signIn(origin: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let base = try Self.originURL(origin)
            let verifier = try Self.verifier()
            let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
            var start = URLComponents(url: base.appendingPathComponent("oauth/start"), resolvingAgainstBaseURL: false)!
            start.queryItems = [.init(name: "challenge", value: challenge)]
            guard let url = start.url else { throw ZoomFlowError("The sign-in URL is invalid.") }
            let callback = try await authorize(url)
            guard let result = URLComponents(url: callback, resolvingAgainstBaseURL: false),
                  result.scheme == "chawcamera", result.host == "zoom-auth" else {
                throw ZoomFlowError("The Zoom sign-in response was invalid.")
            }
            if let error = result.queryItems?.first(where: { $0.name == "error" })?.value {
                throw ZoomFlowError(error)
            }
            guard let code = result.queryItems?.first(where: { $0.name == "code" })?.value else {
                throw ZoomFlowError("The Zoom sign-in did not return a session.")
            }
            let response: [String: String] = try await post("oauth/exchange", base: base,
                                                            data: ["code": code, "verifier": verifier])
            guard let session = response["session"] else { throw ZoomFlowError("The server returned no session.") }
            self.session = session
            signedIn = true
            status = "Signed in to Zoom."
        } catch { status = error.localizedDescription }
    }

    func join(origin: String, meeting: String, name: String, password: String) async {
        guard !busy, state == .idle || state == .failed else { return }
        busy = true
        defer { busy = false }
        do {
            guard let session else { throw ZoomFlowError("Sign in to Zoom first.") }
            let details = try JoinDetails(meeting, password: password)
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw ZoomFlowError("Enter your display name.") }
            let base = try Self.originURL(origin)
            status = "Authorizing meeting…"
            let response: [String: String] = try await post("meeting-credentials", base: base,
                                                            data: ["meetingNumber": details.number], session: session)
            guard let jwt = response["jwt"], let zak = response["zak"] else {
                throw ZoomFlowError("The server returned incomplete meeting credentials.")
            }
            state = .joining
            bridge.joinNumber(details.number, name: name, password: details.password, jwt: jwt, zak: zak)
        } catch { status = error.localizedDescription }
    }

    func signOut(origin: String) async {
        let currentSession = session
        session = nil
        signedIn = false
        status = "Signed out."
        if let currentSession, let base = try? Self.originURL(origin) {
            let _: [String: String]? = try? await post("session/end", base: base, data: [:], session: currentSession)
        }
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    func toggleMicrophone() {
        if !audioMuted { bridge.setMicrophoneMuted(true); return }
        AVAudioApplication.requestRecordPermission { granted in
            Task { @MainActor in
                guard self.state == .joined else { return }
                if granted {
                    self.bridge.setMicrophoneMuted(false)
                } else {
                    self.status = "Allow microphone access in Settings to unmute."
                }
            }
        }
    }

    func toggleVideo(cameraActive: Bool) {
        if videoMuted && !cameraActive {
            status = "Open the camera preview before turning on video."
            return
        }
        bridge.setCameraMuted(!videoMuted)
    }

    func pauseVideo() { if state == .joined { bridge.setCameraMuted(true) } }

    private func authorize(_ url: URL) async throws -> URL {
        defer { authBrowser = nil }
        return try await withCheckedThrowingContinuation { continuation in
            let browser = ASWebAuthenticationSession(url: url, callbackURLScheme: "chawcamera") { callback, error in
                if let callback { continuation.resume(returning: callback) }
                else { continuation.resume(throwing: error ?? ZoomFlowError("Sign-in was canceled.")) }
            }
            browser.presentationContextProvider = self
            authBrowser = browser
            if !browser.start() { continuation.resume(throwing: ZoomFlowError("The Zoom sign-in window could not open.")) }
        }
    }

    private func post<Result: Decodable>(_ route: String, base: URL, data: [String: String],
                                          session: String? = nil) async throws -> Result {
        var request = URLRequest(url: base.appendingPathComponent(route))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        if let session { request.setValue("Bearer " + session, forHTTPHeaderField: "Authorization") }
        request.httpBody = try JSONEncoder().encode(data)
        let (bytes, reply) = try await urlSession.data(for: request)
        guard let reply = reply as? HTTPURLResponse else { throw ZoomFlowError("The authentication server did not reply.") }
        guard (200...299).contains(reply.statusCode) else {
            if reply.statusCode == 401 {
                self.session = nil
                signedIn = false
            }
            let message = (try? JSONDecoder().decode([String: String].self, from: bytes))?["error"]
            throw ZoomFlowError(message ?? "Zoom authorization failed. Try again.")
        }
        return try JSONDecoder().decode(Result.self, from: bytes)
    }

    private static func originURL(_ text: String) throws -> URL {
        guard let parts = URLComponents(string: text.trimmingCharacters(in: .whitespacesAndNewlines)),
              parts.scheme == "https", parts.host != nil,
              parts.path.isEmpty || parts.path == "/", parts.user == nil, parts.password == nil,
              parts.query == nil, parts.fragment == nil, let url = parts.url else {
            throw ZoomFlowError("Enter the HTTPS address of your Chaw authentication server.")
        }
        return url
    }

    private static func verifier() throws -> String {
        var bytes = Data(count: 32)
        let status = bytes.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw ZoomFlowError("Could not start a secure sign-in.") }
        return bytes.base64URL
    }
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}

final class ZoomFrameOutput: FrameDestination {
    private let bridge: ChawZoomBridge
    private let context = CIContext(options: [.cacheIntermediates: false])
    private let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!
    private var conversion = vImage_ARGBToYpCbCr()
    private let conversionReady: Bool
    private var target: VideoSize?
    private var buffers: VideoBuffers?
    private var lastSent = -Double.infinity

    init(bridge: ChawZoomBridge) {
        self.bridge = bridge
        var range = vImage_YpCbCrPixelRange(Yp_bias: 16, CbCr_bias: 128, YpRangeMax: 235,
                                              CbCrRangeMax: 240, YpMax: 235, YpMin: 16, CbCrMax: 240, CbCrMin: 16)
        conversionReady = vImageConvert_ARGBToYpCbCr_GenerateConversion(
            kvImage_ARGBToYpCbCrMatrix_ITU_R_709_2, &range, &conversion,
            kvImageARGB8888, kvImage420Yp8_Cb8_Cr8, vImage_Flags(kvImageNoFlags)
        ) == kvImageNoError
    }

    func send(_ buffer: CVPixelBuffer, time: CMTime) {
        let size = bridge.outboundSize()
        guard conversionReady, size.width >= 2, size.height >= 2, size.width <= 1920, size.height <= 1920 else { return }
        let width = Int(size.width)
        let height = Int(size.height)
        let clock = time.seconds.isFinite ? time.seconds : ProcessInfo.processInfo.systemUptime
        let interval = 1 / max(1, bridge.outboundFrameRate())
        if clock >= lastSent && clock - lastSent < interval - 0.001 { return }
        let desired = VideoSize(width, height)
        let source: CVPixelBuffer
        if CVPixelBufferGetWidth(buffer) == width && CVPixelBufferGetHeight(buffer) == height {
            source = buffer
        } else {
            if target != desired || buffers == nil {
                buffers = try? VideoBuffers(size: desired)
                target = desired
            }
            guard let scaled = try? buffers?.make() else { return }
            let frame = FrameCompositor.fitted(CIImage(cvPixelBuffer: buffer), to: desired.cgSize)
            context.render(frame, to: scaled, bounds: desired.bounds, colorSpace: colorSpace)
            source = scaled
        }

        CVPixelBufferLockBaseAddress(source, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard let pointer = CVPixelBufferGetBaseAddress(source) else { return }
        var input = vImage_Buffer(data: pointer, height: vImagePixelCount(height),
                                 width: vImagePixelCount(width), rowBytes: CVPixelBufferGetBytesPerRow(source))
        let area = width * height
        var frame = Data(count: area * 3 / 2)
        let status = frame.withUnsafeMutableBytes { bytes in
            let base = bytes.baseAddress!
            var luma = vImage_Buffer(data: base, height: vImagePixelCount(height),
                                     width: vImagePixelCount(width), rowBytes: width)
            var cb = vImage_Buffer(data: base.advanced(by: area), height: vImagePixelCount(height / 2),
                                 width: vImagePixelCount(width / 2), rowBytes: width / 2)
            var cr = vImage_Buffer(data: base.advanced(by: area * 5 / 4), height: vImagePixelCount(height / 2),
                                 width: vImagePixelCount(width / 2), rowBytes: width / 2)
            let bgraToARGB: [UInt8] = [3, 2, 1, 0]
            return vImageConvert_ARGB8888To420Yp8_Cb8_Cr8(&input, &luma, &cb, &cr, &conversion,
                                                         bgraToARGB, vImage_Flags(kvImageNoFlags))
        }
        if status == kvImageNoError {
            bridge.sendI420(frame, width: width, height: height)
            lastSent = clock
        }
    }

    func close() { buffers = nil }
}
