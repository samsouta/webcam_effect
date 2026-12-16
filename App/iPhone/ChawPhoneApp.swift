import SwiftUI

@main
struct ChawPhoneApp: App {
    @UIApplicationDelegateAdaptor(ChawZoomAppDelegate.self) private var zoomDelegate

    var body: some Scene {
        WindowGroup { PhoneRoot().preferredColorScheme(.dark) }
    }
}

private struct PhoneRoot: View {
    @StateObject private var camera = CameraModel()
    @StateObject private var meeting = ZoomSession()
    @Environment(\.scenePhase) private var scene
    @AppStorage("ChawZoomAuthOrigin") private var origin = ""
    @AppStorage("ChawMeetingDisplayName") private var name = ""
    @State private var meetingID = ""
    @State private var password = ""
    @State private var showJoin = false

    var body: some View {
        VStack(spacing: 0) {
            if meeting.state == .joined, meeting.speakerAvailable, let view = meeting.bridge.speakerView {
                SpeakerView(content: view)
                    .frame(height: 155)
                    .clipShape(.rect(cornerRadius: 14))
                    .padding([.horizontal, .top], 20)
                    .accessibilityLabel("Remote Zoom participant")
            }
            CameraView(camera: camera) {
                Divider()
                HStack {
                    if meeting.state == .joined {
                        Button(meeting.audioMuted ? "Unmute" : "Mute", action: meeting.toggleMicrophone)
                        Button(meeting.videoMuted ? "Start video" : "Stop video") {
                            meeting.toggleVideo(cameraActive: camera.active)
                        }
                        Spacer()
                        Button("Leave", role: .destructive, action: meeting.bridge.leave)
                    } else if meeting.state == .joining || meeting.state == .waiting {
                        ProgressView().controlSize(.small)
                        Text(meeting.status).font(.footnote)
                        Spacer()
                        Button("Cancel", action: meeting.bridge.leave)
                    } else {
                        Text(meeting.status).font(.footnote).foregroundStyle(.secondary)
                            .lineLimit(3)
                        Spacer()
                        Button("Join Zoom") { showJoin = true }
                    }
                }
            }
        }
        .onAppear {
            camera.start()
            camera.connect(ZoomFrameOutput(bridge: meeting.bridge))
        }
        .onChange(of: scene) { _, phase in
            if phase == .background {
                meeting.pauseVideo()
                camera.stop()
            } else if phase == .active && !camera.active {
                camera.start()
            }
        }
        .sheet(isPresented: $showJoin) {
            NavigationStack {
                Form {
                    if !ChawZoomBridge.sdkAvailable {
                        Text("This build has camera preview. Add the Zoom Meeting SDK to enable calls.")
                            .foregroundStyle(.secondary)
                    } else {
                        Section("Zoom account") {
                            TextField("HTTPS authentication server", text: $origin)
                                .keyboardType(.URL)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .disabled(meeting.signedIn)
                            if meeting.signedIn {
                                Button("Sign out") { Task { await meeting.signOut(origin: origin) } }
                            } else {
                                Button("Sign in to Zoom") { Task { await meeting.signIn(origin: origin) } }
                                    .disabled(meeting.busy)
                            }
                        }
                        Section("Meeting") {
                            TextField("Zoom link or meeting ID", text: $meetingID)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            SecureField("Passcode (if needed)", text: $password)
                            TextField("Display name", text: $name)
                            Button("Join meeting") {
                                Task {
                                    await meeting.join(origin: origin, meeting: meetingID,
                                                       name: name, password: password)
                                    if meeting.state == .joining || meeting.state == .waiting || meeting.state == .joined {
                                        password = ""
                                        showJoin = false
                                    }
                                }
                            }
                            .disabled(meeting.busy || !meeting.signedIn)
                        }
                    }
                    if !meeting.status.isEmpty { Text(meeting.status).foregroundStyle(.secondary) }
                }
                .navigationTitle("Join Zoom")
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Done") { showJoin = false }
                    }
                }
            }
        }
    }
}

private struct SpeakerView: UIViewRepresentable {
    let content: UIView
    func makeUIView(context: Context) -> UIView { content }
    func updateUIView(_ view: UIView, context: Context) {}
}
