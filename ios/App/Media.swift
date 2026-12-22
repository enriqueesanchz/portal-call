import AVFoundation
import WebRTC

/// WebRTC: microphone, speaker, codecs. The packets travel over the core.
/// There is no video yet.
final class Media: NSObject, RTCPeerConnectionDelegate {
    private let factory = RTCPeerConnectionFactory()
    private let connection: RTCPeerConnection
    private let audio: RTCAudioTrack
    private let send: (_ type: String, _ sdp: String) -> Void
    private let onState: (RTCPeerConnectionState) -> Void
    private let onError: (String) -> Void
    private let none = RTCMediaConstraints(mandatoryConstraints: nil, optionalConstraints: nil)

    init?(send: @escaping (String, String) -> Void,
          onState: @escaping (RTCPeerConnectionState) -> Void,
          onError: @escaping (String) -> Void) {
        self.send = send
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
        super.init()
        connection.delegate = self
    }

    func setMic(_ on: Bool) { audio.isEnabled = on }

    func offer() {
        let both = RTCRtpTransceiverInit()
        both.direction = .sendRecv
        connection.addTransceiver(with: audio, init: both)
        describe("offer")
    }

    func receive(_ type: String, _ sdp: String) {
        connection.setRemoteDescription(RTCSessionDescription(type: RTCSessionDescription.type(for: type), sdp: sdp)) { [self] e in
            if let e { return onError(e.localizedDescription) }
            guard type == "offer" else { return }
            for t in connection.transceivers {
                let isAudio = t.mediaType == .audio
                if isAudio { t.sender.track = audio }
                t.setDirection(isAudio ? .sendRecv : .inactive, error: nil)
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

    func close() { connection.close() }

    #if DEBUG
    /// Gives how many audio packets have come in.
    func audioReceived(_ done: @escaping (Int) -> Void) {
        connection.statistics { report in
            let s = report.statistics.values.first { $0.type == "inbound-rtp" && $0.values["kind"] as? String == "audio" }
            done((s?.values["packetsReceived"] as? NSNumber)?.intValue ?? 0)
        }
    }
    #endif

    func peerConnection(_ c: RTCPeerConnection, didChange s: RTCPeerConnectionState) { onState(s) }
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
