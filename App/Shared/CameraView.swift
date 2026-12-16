import AVFoundation
import ChawEffects
import SwiftUI

struct CameraView<OutputControls: View>: View {
    @ObservedObject var camera: CameraModel
    @ViewBuilder var outputControls: () -> OutputControls

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Text("Chaw Camera").font(.system(.title, design: .serif, weight: .bold))
                Spacer()
                if !camera.choices.isEmpty {
                    Picker("Camera", selection: Binding(get: { camera.selectedID }, set: camera.select)) {
                        ForEach(camera.choices) { camera in Text(camera.name).tag(camera.id) }
                    }
                    .labelsHidden()
                    .accessibilityLabel("Camera")
                    .disabled(camera.phase.obscuresPresenter)
                    .frame(maxWidth: 200)
                }
            }

            GeometryReader { size in
                ZStack {
                    Color(red: 0.075, green: 0.064, blue: 0.079)
                    if let frame = camera.image {
                        Image(decorative: frame, scale: 1).resizable().scaledToFit()
                    } else {
                        VStack(spacing: 12) {
                            Image(systemName: "video").font(.system(size: 26, weight: .light))
                                .accessibilityHidden(true)
                            Text(camera.status)
                                .multilineTextAlignment(.center)
                            if camera.permissionDenied {
                                Button("Open Settings", action: openSettings)
                            } else if !camera.active && !camera.requestingPermission {
                                Button("Try camera again", action: camera.start)
                            }
                        }
                        .padding(20)
                        .foregroundStyle(.secondary)
                    }
                }
                .frame(width: size.size.width, height: size.size.height)
                .contentShape(Rectangle())
                .simultaneousGesture(SpatialTapGesture().onEnded { tap in
                    guard camera.subject == .object, let frame = camera.image else { return }
                    let fitted = AVMakeRect(aspectRatio: CGSize(width: frame.width, height: frame.height),
                                            insideRect: CGRect(origin: .zero, size: size.size))
                    guard fitted.contains(tap.location) else { return }
                    camera.selectObject(at: CGPoint(x: (tap.location.x - fitted.minX) / fitted.width,
                                                    y: (fitted.maxY - tap.location.y) / fitted.height))
                }, including: camera.subject == .object && camera.image != nil ? .all : .none)
                .clipped()
            }
            .clipShape(.rect(cornerRadius: 16))
            .overlay { RoundedRectangle(cornerRadius: 16).strokeBorder(.white.opacity(0.10)) }
            .accessibilityLabel("Live camera preview")

            HStack {
                Label("Itachi", systemImage: "sparkle").font(.headline)
                Spacer()
                Picker("Subject", selection: Binding(get: { camera.subject }, set: camera.chooseSubject)) {
                    ForEach(EffectSubject.allCases, id: \.self) { subject in
                        Text(subject.rawValue).tag(subject)
                    }
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .accessibilityLabel("Subject")
                .frame(maxWidth: 180)
                .disabled(camera.phase.animating)
            }

            Text(camera.status).font(.footnote).foregroundStyle(.secondary)

            HStack(spacing: 12) {
                Button(camera.phase.animating ? "Back to Live" : "Vanish") {
                    if camera.phase.animating { camera.returnToLive() } else { camera.vanish() }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.66, green: 0.12, blue: 0.23))
                .controlSize(.large)
                .disabled(!camera.active || camera.phase == .preparing)
                Menu("Recapture") {
                    Button("Capture automatically", action: camera.recapture)
                    Button("Capture after three seconds", action: camera.captureAfterCountdown)
                }
                .disabled(!camera.active || camera.phase.obscuresPresenter)
                Spacer()
                Menu("Triggers") {
                    Toggle("Sharingan eye trigger", isOn: $camera.eyeTriggerEnabled)
                    Picker("Eye hold time", selection: $camera.eyeHoldTime) {
                        ForEach(EyeHoldTime.allCases, id: \.self) { time in
                            Text(time.label).tag(time)
                        }
                    }
                    .pickerStyle(.menu)
                    Toggle("Hand gesture", isOn: $camera.gesturesEnabled)
                }
                .disabled(camera.subject == .object)
            }

            outputControls()
        }
        .padding(20)
        #if os(macOS)
        .background {
            Group {
                Button("", action: camera.vanish).keyboardShortcut("v", modifiers: [])
                    .disabled(camera.phase != .ready)
                Button("", action: camera.returnToLive).keyboardShortcut("r", modifiers: [])
                    .disabled(!camera.phase.animating)
            }
            .opacity(0)
            .accessibilityHidden(true)
        }
        #endif
    }

    private func openSettings() {
        #if os(macOS)
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Camera") {
            NSWorkspace.shared.open(url)
        }
        #else
        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
        #endif
    }
}
