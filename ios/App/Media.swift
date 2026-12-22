import AVFoundation
import WebRTC

/// WebRTC: camera, microphone, codecs. The packets travel over the core.
final class Media: NSObject, RTCPeerConnectionDelegate {
    /// Our video, to show it.
    let video: RTCVideoTrack
    private(set) var frontCamera = true
    var hasCamera: Bool { camera != nil }

    private let factory = RTCPeerConnectionFactory(
        encoderFactory: RTCDefaultVideoEncoderFactory(), decoderFactory: RTCDefaultVideoDecoderFactory())
    private let connection: RTCPeerConnection
    private let audio: RTCAudioTrack
    private let videoSource: RTCVideoSource
    private let camera: Camera?
    private var filming = false
    private let send: (_ type: String, _ sdp: String) -> Void
    private let onVideo: (RTCVideoTrack) -> Void
    private let onState: (RTCPeerConnectionState) -> Void
    private let onError: (String) -> Void
    private let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    init?(send: @escaping (String, String) -> Void,
          onVideo: @escaping (RTCVideoTrack) -> Void,
          onState: @escaping (RTCPeerConnectionState) -> Void,
          onError: @escaping (String) -> Void) {
        self.send = send
        self.onVideo = onVideo
        self.onState = onState
        self.onError = onError

        // The loudspeaker, unless there are headphones.
        let session = RTCAudioSessionConfiguration.webRTC()
        session.categoryOptions.insert(.defaultToSpeaker)
        RTCAudioSessionConfiguration.setWebRTC(session)

        // The only address WebRTC talks to is the core's, on this phone, so it
        // needs no network but loopback.
        let options = RTCPeerConnectionFactoryOptions()
        options.ignoreWiFiNetworkAdapter = true
        options.ignoreCellularNetworkAdapter = true
        options.ignoreEthernetNetworkAdapter = true
        options.ignoreVPNNetworkAdapter = true
        options.disableNetworkMonitor = true
        factory.setOptions(options)

        let config = RTCConfiguration()
        config.sdpSemantics = .unifiedPlan
        config.bundlePolicy = .maxBundle
        guard let c = factory.peerConnection(with: config, constraints: none, delegate: nil) else { return nil }
        connection = c
        audio = factory.audioTrack(withTrackId: "audio")
        videoSource = factory.videoSource()
        video = factory.videoTrack(with: videoSource, trackId: "video")
        #if DEBUG && targetEnvironment(simulator)
        camera = FakeCamera(videoSource)
        #else
        camera = PhoneCamera(videoSource)
        #endif
        super.init()
        connection.delegate = self
    }

    func setMic(_ on: Bool) { audio.isEnabled = on }

    func setCamera(_ on: Bool) {
        video.isEnabled = on
        guard on != filming else { return }
        filming = on
        if on { camera?.start(front: frontCamera) } else { camera?.stop() }
    }

    func flip() {
        frontCamera.toggle()
        if filming { camera?.start(front: frontCamera) }
    }

    /// Both kinds are always negotiated, so that this never has to be redone.
    func offer() {
        let both = RTCRtpTransceiverInit()
        both.direction = .sendRecv
        connection.addTransceiver(with: audio, init: both)
        connection.addTransceiver(with: video, init: both)
        describe("offer")
    }

    func receive(_ type: String, _ sdp: String) {
        connection.setRemoteDescription(RTCSessionDescription(type: RTCSessionDescription.type(for: type), sdp: sdp)) { [self] e in
            if let e { return onError(e.localizedDescription) }
            guard type == "offer" else { return }
            for t in connection.transceivers {
                t.sender.track = t.mediaType == .audio ? audio : video
                t.setDirection(.sendRecv, error: nil)
            }
            describe("answer")
        }
    }

    private func describe(_ type: String) {
        let created: (RTCSessionDescription?, Error?) -> Void = { [self] d, e in
            guard let d else { return onError(e?.localizedDescription ?? "WebRTC") }
            connection.setLocalDescription(d) { [self] e in
                if let e { onError(e.localizedDescription) } else { send(type, d.sdp) }
            }
        }
        if type == "offer" {
            connection.offer(for: none, completionHandler: created)
        } else {
            connection.answer(for: none, completionHandler: created)
        }
    }

    func close() {
        setCamera(false)
        connection.close()
    }

    #if DEBUG
    /// Gives how many audio packets and video frames have come in.
    func received(_ done: @escaping (_ audio: Int, _ frames: Int) -> Void) {
        connection.statistics { report in
            func count(_ kind: String, _ what: String) -> Int {
                let s = report.statistics.values.first { $0.type == "inbound-rtp" && $0.values["kind"] as? String == kind }
                return (s?.values[what] as? NSNumber)?.intValue ?? 0
            }
            done(count("audio", "packetsReceived"), count("video", "framesDecoded"))
        }
    }
    #endif

    func peerConnection(_ c: RTCPeerConnection, didChange s: RTCPeerConnectionState) { onState(s) }
    func peerConnection(_ c: RTCPeerConnection, didStartReceivingOn t: RTCRtpTransceiver) {
        if let track = t.receiver.track as? RTCVideoTrack { onVideo(track) }
    }
    func peerConnection(_ c: RTCPeerConnection, didChange s: RTCSignalingState) {}
    func peerConnection(_ c: RTCPeerConnection, didChange s: RTCIceConnectionState) {}
    func peerConnection(_ c: RTCPeerConnection, didChange s: RTCIceGatheringState) {}
    func peerConnection(_ c: RTCPeerConnection, didAdd s: RTCMediaStream) {}
    func peerConnection(_ c: RTCPeerConnection, didRemove s: RTCMediaStream) {}
    func peerConnection(_ c: RTCPeerConnection, didGenerate i: RTCIceCandidate) {}
    func peerConnection(_ c: RTCPeerConnection, didRemove i: [RTCIceCandidate]) {}
    func peerConnection(_ c: RTCPeerConnection, didOpen d: RTCDataChannel) {}
    func peerConnectionShouldNegotiate(_ c: RTCPeerConnection) {}
}
