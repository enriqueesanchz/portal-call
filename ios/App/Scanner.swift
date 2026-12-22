import AVFoundation
import SwiftUI

/// Shows the camera, and gives the first QR code it sees.
struct Scanner: UIViewRepresentable {
    let found: (String) -> Void

    func makeCoordinator() -> Session { Session(found) }

    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        view.camera.session = context.coordinator.capture
        view.camera.videoGravity = .resizeAspectFill
        context.coordinator.start()
        return view
    }

    func updateUIView(_ view: Preview, context: Context) {}

    static func dismantleUIView(_ view: Preview, coordinator: Session) { coordinator.stop() }

    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
        var camera: AVCaptureVideoPreviewLayer { layer as! AVCaptureVideoPreviewLayer }
    }

    final class Session: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        let capture = AVCaptureSession()
        private let queue = DispatchQueue(label: "scanner") // starting and stopping block
        private var found: ((String) -> Void)?

        init(_ found: @escaping (String) -> Void) {
            self.found = found
            super.init()
            let output = AVCaptureMetadataOutput()
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  capture.canAddInput(input), capture.canAddOutput(output) else { return }
            capture.addInput(input)
            capture.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]
        }

        func start() { queue.async { self.capture.startRunning() } }
        func stop() { queue.async { self.capture.stopRunning() } }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput codes: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard let text = codes.lazy.compactMap({ ($0 as? AVMetadataMachineReadableCodeObject)?.stringValue }).first
            else { return }
            found?(text)
            found = nil
        }
    }
}
