import AVFoundation
import Call
import SwiftUI
import WebRTC

/// The one call there can be, and what the screen shows. It only runs on the
/// main thread.
final class Calls: ObservableObject {
    enum Phase { case home, waiting, call }

    @Published private(set) var phase = Phase.home
    @Published private(set) var error = ""
    @Published private(set) var ticket: String?
    @Published private(set) var progress = ""
    @Published private(set) var mic = true
    @Published private(set) var camera = true
    @Published private(set) var hasCamera = false
    @Published private(set) var frontCamera = true
    @Published private(set) var peerMic = true
    @Published private(set) var peerCamera = true
    @Published private(set) var peerVideo: RTCVideoTrack?
    @Published private(set) var connection = RTCPeerConnectionState.new
    @Published var typed = ""
    @Published var scanning = false

    private var call: CallCall?
    private var media: Media?

    var video: RTCVideoTrack? { media?.video }

    /// Whether the user sees us. We only film then: iOS allows no more.
    var visible = true {
        didSet { if visible != oldValue { updateMedia() } }
    }

    /// For tests: STUN servers and DHT nodes instead of the public ones.
    private var stun = ""
    private var dht = ""

    func start() { begin { $0.start() } }

    func join(_ text: String) {
        guard let ticket = check(text) else { return }
        begin { $0.join(ticket) }
    }

    func scan() {
        guard AVCaptureDevice.default(for: .video) != nil else {
            error = "This device has no camera"
            return
        }
        AVCaptureDevice.requestAccess(for: .video) { granted in
            DispatchQueue.main.async {
                self.error = granted ? "" : "Allow the camera in Settings to scan"
                self.scanning = granted
            }
        }
    }

    func scanned(_ text: String) {
        scanning = false
        join(text)
    }

    /// A link only fills the ticket in: the user decides whether to call.
    func open(_ url: URL) {
        if phase == .home, let ticket = check(url.absoluteString) { typed = ticket }
    }

    func hangUp() { call?.close() }

    func toggleMic() {
        mic.toggle()
        updateMedia()
    }

    func toggleCamera() {
        camera.toggle()
        updateMedia()
    }

    func flip() {
        media?.flip()
        frontCamera = media?.frontCamera ?? true
    }

    private func updateMedia() {
        guard let media else { return }
        media.setMic(mic)
        media.setCamera(camera && visible)
        send(["type": "state", "mic": mic, "camera": camera && visible && hasCamera])
    }

    private func check(_ text: String) -> String? {
        var failure: NSError?
        let ticket = CallCheckTicket(text, &failure)
        error = failure == nil ? "" : "That is not a valid ticket"
        return failure == nil ? ticket : nil
    }

    /// Asks for the microphone, which is a must, and the camera, which is not.
    private func askPermissions(_ then: @escaping (_ mic: Bool) -> Void) {
        AVCaptureDevice.requestAccess(for: .audio) { mic in
            guard mic, !RTCCameraVideoCapturer.captureDevices().isEmpty else {
                return DispatchQueue.main.async { then(mic) }
            }
            AVCaptureDevice.requestAccess(for: .video) { _ in
                DispatchQueue.main.async { then(mic) }
            }
        }
    }

    private func begin(_ run: @escaping (CallCall) -> Void) {
        askPermissions { granted in
            guard self.call == nil else { return }
            guard granted else {
                self.error = "Allow the microphone in Settings to make calls"
                return
            }
            let events = Events(self)
            guard let call = CallNewCall(events) else { return }
            events.call = call
            self.call = call
            self.typed = ""
            self.error = ""
            self.progress = "Starting…"
            self.phase = .waiting
            // iOS stops the app when the screen locks, unless it is playing sound.
            UIApplication.shared.isIdleTimerDisabled = true
            call.setServers(self.stun, dht: self.dht)
            run(call)
        }
    }

    private func send(_ message: [String: Any]) {
        guard let json = try? JSONSerialization.data(withJSONObject: message) else { return }
        try? call?.send(String(decoding: json, as: UTF8.self)) // fails if it just ended: onEnded follows
    }

    private func connected(caller: Bool) {
        let call = self.call
        // Drops what comes from an older call.
        func onMain(_ f: @escaping () -> Void) {
            DispatchQueue.main.async { if self.call === call { f() } }
        }
        media = Media(
            send: { type, sdp in onMain { self.send(["type": type, "sdp": sdp]) } },
            onVideo: { v in onMain { self.peerVideo = v } },
            onState: { s in onMain { self.connection = s } },
            onError: { e in onMain { self.fail(e) } })
        guard let media else { return fail("WebRTC did not start") }
        hasCamera = media.hasCamera
        phase = .call
        updateMedia()
        if caller { media.offer() }
    }

    private func message(_ json: String) {
        guard let m = try? JSONSerialization.jsonObject(with: Data(json.utf8)) as? [String: Any] else { return }
        switch m["type"] as? String {
        case "offer", "answer":
            guard let type = m["type"] as? String, let sdp = m["sdp"] as? String else { return }
            media?.receive(type, sdp)
        case "state":
            peerMic = m["mic"] as? Bool ?? false
            peerCamera = m["camera"] as? Bool ?? false
        default: break
        }
    }

    private func fail(_ e: String) {
        call?.close()
        ended("Call failed: \(e)")
    }

    private func ended(_ reason: String) {
        call = nil
        peerVideo = nil
        media?.close()
        media = nil
        phase = .home
        error = reason
        ticket = nil
        mic = true
        camera = true
        frontCamera = true
        peerMic = true
        peerCamera = true
        connection = .new
        UIApplication.shared.isIdleTimerDisabled = false
    }

    /// Brings one call's events to the main thread, and drops late ones.
    private final class Events: NSObject, CallHandlerProtocol {
        private let calls: Calls
        weak var call: CallCall?

        init(_ calls: Calls) { self.calls = calls }

        private func post(_ f: @escaping (Calls) -> Void) {
            DispatchQueue.main.async { [self] in
                if let call, calls.call === call { f(calls) }
            }
        }

        func onTicket(_ ticket: String?) {
            #if DEBUG
            NSLog("portal-call ticket %@", ticket ?? "") // for test/ios.mjs
            #endif
            post { $0.ticket = ticket }
        }
        func onProgress(_ text: String?) { post { $0.progress = text ?? "" } }
        func onConnected(_ caller: Bool) { post { $0.connected(caller: caller) } }
        func onMessage(_ json: String?) { post { $0.message(json ?? "") } }
        func onEnded(_ kind: String?, reason: String?) { post { $0.ended(reason ?? "") } }
    }

    #if DEBUG
    /// test/ios.mjs can't press buttons, so it says what to do in the arguments.
    func runTest() {
        NSLog("portal-call ready")
        let args = UserDefaults.standard
        stun = args.string(forKey: "stun") ?? ""
        dht = args.string(forKey: "dht") ?? ""
        if args.bool(forKey: "start") { start() }
        if let ticket = args.string(forKey: "join") { join(ticket) }
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in
            self.media?.received { NSLog("portal-call audio %d, frames %d", $0, $1) }
        }
    }
    #endif
}
