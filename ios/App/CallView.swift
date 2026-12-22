import SwiftUI
import WebRTC

/// The screen during a call.
struct CallView: View {
    @ObservedObject var calls: Calls

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let video = calls.peerVideo {
                VideoView(track: video, mode: .scaleAspectFit).ignoresSafeArea()
                    .opacity(calls.peerCamera ? 1 : 0) // else its last frame stays
            }
            if let note {
                Text(note).padding(12).background(.black.opacity(0.6), in: Capsule())
            }
            if calls.camera, calls.hasCamera, let video = calls.video {
                VideoView(track: video, mode: .scaleAspectFill)
                    .scaleEffect(x: calls.frontCamera ? -1 : 1) // as a mirror
                    .frame(width: 108, height: 144)
                    .clipShape(RoundedRectangle(cornerRadius: 12))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                    .padding()
            }
            HStack(spacing: 16) {
                button(calls.mic ? "mic.fill" : "mic.slash.fill", "Microphone", on: calls.mic) { calls.toggleMic() }
                if calls.hasCamera {
                    button(calls.camera ? "video.fill" : "video.slash.fill", "Camera", on: calls.camera) {
                        calls.toggleCamera()
                    }
                    button("arrow.triangle.2.circlepath.camera.fill", "Switch camera") { calls.flip() }
                        .disabled(!calls.camera)
                }
                button("phone.down.fill", "Hang up", color: .red) { calls.hangUp() }
            }
            .frame(maxHeight: .infinity, alignment: .bottom)
            .padding()
        }
    }

    private func button(_ icon: String, _ label: String, on: Bool = true, color: Color = Color(white: 0.25),
                        action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.title2)
                .foregroundStyle(on ? .white : .black)
                .frame(width: 60, height: 60)
                .background(on ? color : .white, in: Circle())
        }
        .accessibilityLabel(label)
        .accessibilityValue(on ? "On" : "Off")
    }

    private var note: String? {
        switch calls.connection {
        case .disconnected, .failed: return "Bad connection…"
        case .connected: break
        default: return "Connecting…"
        }
        switch (calls.peerMic, calls.peerCamera) {
        case (false, false): return "Their mic and camera are off"
        case (false, true): return "Their mic is off"
        case (true, false): return "Their camera is off"
        case (true, true): return nil
        }
    }
}

/// Shows a video track. Each one needs its own view.
private struct VideoView: UIViewRepresentable {
    let track: RTCVideoTrack
    let mode: UIView.ContentMode

    func makeCoordinator() -> RTCVideoTrack { track }

    func makeUIView(context: Context) -> RTCMTLVideoView {
        let view = RTCMTLVideoView()
        view.videoContentMode = mode
        track.add(view)
        return view
    }

    func updateUIView(_ view: RTCMTLVideoView, context: Context) {}

    static func dismantleUIView(_ view: RTCMTLVideoView, coordinator: RTCVideoTrack) {
        coordinator.remove(view)
    }
}
