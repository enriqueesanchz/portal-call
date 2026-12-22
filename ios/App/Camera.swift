import AVFoundation
import WebRTC

protocol Camera {
    func start(front: Bool)
    func stop()
}

/// The phone's cameras.
final class PhoneCamera: Camera {
    private let capturer: RTCCameraVideoCapturer

    /// Fails if there is no camera, or we may not use it.
    init?(_ source: RTCVideoSource) {
        guard AVCaptureDevice.authorizationStatus(for: .video) == .authorized,
              !RTCCameraVideoCapturer.captureDevices().isEmpty else { return nil }
        capturer = RTCCameraVideoCapturer(delegate: source)
    }

    /// Starts filming, or changes to the other camera.
    func start(front: Bool) {
        let cameras = RTCCameraVideoCapturer.captureDevices()
        guard let device = cameras.first(where: { $0.position == (front ? .front : .back) }) ?? cameras.first
        else { return }
        // The closest to 1280x720.
        func distance(_ f: AVCaptureDevice.Format) -> Int32 {
            let d = CMVideoFormatDescriptionGetDimensions(f.formatDescription)
            return abs(d.width - 1280) + abs(d.height - 720)
        }
        guard let format = RTCCameraVideoCapturer.supportedFormats(for: device)
            .min(by: { distance($0) < distance($1) }) else { return }
        let most = format.videoSupportedFrameRateRanges.map(\.maxFrameRate).max() ?? 30
        capturer.startCapture(with: device, format: format, fps: Int(min(most, 30)))
    }

    func stop() { capturer.stopCapture() }
}

#if DEBUG && targetEnvironment(simulator)
/// The simulator has no camera: this sends a color that changes.
final class FakeCamera: Camera {
    private let source: RTCVideoSource
    private let capturer: RTCVideoCapturer
    private var timer: Timer?
    private var shade: Int32 = 0

    init(_ source: RTCVideoSource) {
        self.source = source
        capturer = RTCVideoCapturer(delegate: source)
    }

    func start(front: Bool) {
        stop()
        timer = Timer.scheduledTimer(withTimeInterval: 0.1, repeats: true) { [weak self] _ in self?.film() }
    }

    func stop() { timer?.invalidate() }

    private func film() {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, 480, 640, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &made)
        guard let buffer = made else { return }
        shade = (shade + 4) % 256
        CVPixelBufferLockBaseAddress(buffer, [])
        for (plane, value) in [(0, 128), (1, shade)] {
            memset(CVPixelBufferGetBaseAddressOfPlane(buffer, plane), value,
                   CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
        }
        CVPixelBufferUnlockBaseAddress(buffer, [])
        source.capturer(capturer, didCapture: RTCVideoFrame(
            buffer: RTCCVPixelBuffer(pixelBuffer: buffer), rotation: ._0,
            timeStampNs: Int64(CACurrentMediaTime() * 1e9)))
    }
}
#endif
