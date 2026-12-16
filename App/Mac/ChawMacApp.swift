import SwiftUI

@main
struct ChawMacApp: App {
    @StateObject private var camera = CameraModel()
    @StateObject private var activation = CameraExtensionActivation()
    @State private var sending = true
    @State private var outputStatus = ""
    @State private var outputRevision = 0

    var body: some Scene {
        Window("Chaw Camera", id: "camera") {
            CameraView(camera: camera) {
                VStack(alignment: .leading, spacing: 8) {
                    Divider()
                    HStack {
                        Toggle("Virtual camera", isOn: $sending)
                            .toggleStyle(.switch)
                        Spacer()
                        Button("Enable camera extension", action: activation.activate)
                            .disabled(activation.pending)
                    }
                    if !outputStatus.isEmpty {
                        Text(outputStatus).foregroundStyle(.secondary).font(.footnote)
                    }
                    if !activation.status.isEmpty {
                        Text(activation.status).foregroundStyle(.secondary).font(.footnote)
                    }
                }
            }
            .frame(minWidth: 570, minHeight: 490)
            .preferredColorScheme(.dark)
            .onAppear {
                camera.start()
                connect()
            }
            .onChange(of: sending) { _, _ in connect() }
            .onDisappear {
                camera.connect(nil)
                camera.stop()
            }
        }
        .defaultSize(width: 790, height: 650)
    }

    private func connect() {
        outputRevision += 1
        let revision = outputRevision
        outputStatus = sending ? "Connecting to Chaw Camera…" : "Local preview"
        camera.connect(sending ? VirtualCamera { text in
            guard revision == outputRevision else { return }
            outputStatus = text
        } : nil)
    }
}
