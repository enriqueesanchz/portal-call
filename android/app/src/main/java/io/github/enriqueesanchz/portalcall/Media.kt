package io.github.enriqueesanchz.portalcall

import android.Manifest
import android.content.Context
import android.content.pm.PackageManager
import org.webrtc.Camera2Enumerator
import org.webrtc.CameraVideoCapturer
import org.webrtc.DataChannel
import org.webrtc.DefaultVideoDecoderFactory
import org.webrtc.DefaultVideoEncoderFactory
import org.webrtc.EglBase
import org.webrtc.IceCandidate
import org.webrtc.MediaConstraints
import org.webrtc.MediaStream
import org.webrtc.MediaStreamTrack.MediaType
import org.webrtc.PeerConnection
import org.webrtc.PeerConnectionFactory
import org.webrtc.RtpReceiver
import org.webrtc.RtpTransceiver
import org.webrtc.SdpObserver
import org.webrtc.SessionDescription
import org.webrtc.SurfaceTextureHelper
import org.webrtc.VideoSink
import org.webrtc.VideoTrack
import org.webrtc.audio.JavaAudioDeviceModule

/** WebRTC: camera, microphone, codecs. The packets travel over the core. */
class Media(
    context: Context,
    private val send: (type: String, sdp: String) -> Unit,
    onState: (PeerConnection.PeerConnectionState) -> Unit,
    private val onError: (String) -> Unit,
) {
    val egl: EglBase = EglBase.create()
    val remote = SwitchSink()
    val local = SwitchSink()
    var frontCamera = true
        private set
    val hasCamera get() = capturer != null

    private val factory: PeerConnectionFactory
    private val connection: PeerConnection
    private val audioSource: org.webrtc.AudioSource
    private val audioTrack: org.webrtc.AudioTrack
    private val videoSource: org.webrtc.VideoSource
    private val videoTrack: VideoTrack
    private var capturer: CameraVideoCapturer? = null
    private var textures: SurfaceTextureHelper? = null
    private var filming = false

    init {
        PeerConnectionFactory.initialize(
            PeerConnectionFactory.InitializationOptions.builder(context).createInitializationOptions()
        )
        val adm = JavaAudioDeviceModule.builder(context).createAudioDeviceModule()
        factory = PeerConnectionFactory.builder()
            .setOptions(PeerConnectionFactory.Options().apply {
                // The only address WebRTC talks to is the core's, on
                // this phone, so it needs no network but loopback.
                networkIgnoreMask = ETHERNET or WIFI or CELLULAR or VPN
                disableNetworkMonitor = true
            })
            .setAudioDeviceModule(adm)
            .setVideoEncoderFactory(DefaultVideoEncoderFactory(egl.eglBaseContext, true, true))
            .setVideoDecoderFactory(DefaultVideoDecoderFactory(egl.eglBaseContext))
            .createPeerConnectionFactory()
        adm.release()

        val config = PeerConnection.RTCConfiguration(emptyList()).apply {
            sdpSemantics = PeerConnection.SdpSemantics.UNIFIED_PLAN
            bundlePolicy = PeerConnection.BundlePolicy.MAXBUNDLE
        }
        connection = factory.createPeerConnection(config, object : PeerConnection.Observer {
            override fun onConnectionChange(s: PeerConnection.PeerConnectionState) = onState(s)
            override fun onTrack(t: RtpTransceiver) {
                (t.receiver.track() as? VideoTrack)?.addSink(remote)
            }
            override fun onSignalingChange(s: PeerConnection.SignalingState) {}
            override fun onIceConnectionChange(s: PeerConnection.IceConnectionState) {}
            override fun onIceConnectionReceivingChange(b: Boolean) {}
            override fun onIceGatheringChange(s: PeerConnection.IceGatheringState) {}
            override fun onIceCandidate(c: IceCandidate) {}
            override fun onIceCandidatesRemoved(c: Array<out IceCandidate>) {}
            override fun onAddStream(s: MediaStream) {}
            override fun onRemoveStream(s: MediaStream) {}
            override fun onDataChannel(c: DataChannel) {}
            override fun onRenegotiationNeeded() {}
            override fun onAddTrack(r: RtpReceiver, s: Array<out MediaStream>) {}
        }) ?: error("WebRTC did not start")

        audioSource = factory.createAudioSource(MediaConstraints())
        audioTrack = factory.createAudioTrack("audio", audioSource)
        videoSource = factory.createVideoSource(false)
        videoTrack = factory.createVideoTrack("video", videoSource)
        videoTrack.addSink(local)
        openCamera(context)
    }

    private fun openCamera(context: Context) {
        if (context.checkSelfPermission(Manifest.permission.CAMERA) != PackageManager.PERMISSION_GRANTED) return
        val cameras = Camera2Enumerator(context)
        val name = cameras.deviceNames.firstOrNull(cameras::isFrontFacing)
            ?: cameras.deviceNames.firstOrNull() ?: return
        frontCamera = cameras.isFrontFacing(name)
        textures = SurfaceTextureHelper.create("camera", egl.eglBaseContext)
        capturer = cameras.createCapturer(name, null).also {
            it.initialize(textures, context, videoSource.capturerObserver)
        }
    }

    fun setMic(on: Boolean) {
        audioTrack.setEnabled(on)
    }

    fun setCamera(on: Boolean) {
        videoTrack.setEnabled(on)
        val c = capturer ?: return
        if (on && !filming) c.startCapture(1280, 720, 30) else if (!on && filming) c.stopCapture()
        filming = on
    }

    fun flip(done: (front: Boolean) -> Unit) {
        capturer?.switchCamera(object : CameraVideoCapturer.CameraSwitchHandler {
            override fun onCameraSwitchDone(front: Boolean) {
                frontCamera = front
                done(front)
            }
            override fun onCameraSwitchError(e: String?) {}
        })
    }

    /** Both kinds are always negotiated, so that this never has to be redone. */
    fun offer() {
        connection.addTransceiver(audioTrack, SEND_RECV)
        connection.addTransceiver(videoTrack, SEND_RECV)
        describe("offer")
    }

    fun receive(type: String, sdp: String) {
        val description = SessionDescription(SessionDescription.Type.fromCanonicalForm(type), sdp)
        connection.setRemoteDescription(object : Observer() {
            override fun onSetSuccess() {
                if (type != "offer") return
                for (t in connection.transceivers) {
                    t.direction = RtpTransceiver.RtpTransceiverDirection.SEND_RECV
                    t.sender.setTrack(if (t.mediaType == MediaType.MEDIA_TYPE_AUDIO) audioTrack else videoTrack, false)
                }
                describe("answer")
            }
        }, description)
    }

    private fun describe(type: String) {
        val created = object : Observer() {
            override fun onCreateSuccess(d: SessionDescription) {
                connection.setLocalDescription(object : Observer() {
                    override fun onSetSuccess() = send(type, d.description)
                }, d)
            }
        }
        if (type == "offer") connection.createOffer(created, MediaConstraints())
        else connection.createAnswer(created, MediaConstraints())
    }

    fun close() {
        setCamera(false)
        remote.target = null
        local.target = null
        connection.dispose()
        capturer?.dispose()
        textures?.dispose()
        videoTrack.dispose()
        videoSource.dispose()
        audioTrack.dispose()
        audioSource.dispose()
        factory.dispose()
        egl.release()
    }

    private open inner class Observer : SdpObserver {
        override fun onCreateSuccess(d: SessionDescription) {}
        override fun onSetSuccess() {}
        override fun onCreateFailure(e: String?) = onError(e ?: "WebRTC")
        override fun onSetFailure(e: String?) = onError(e ?: "WebRTC")
    }

    private companion object {
        val SEND_RECV = RtpTransceiver.RtpTransceiverInit(RtpTransceiver.RtpTransceiverDirection.SEND_RECV)

        // WebRTC's adapter types (rtc_base/network_constants.h).
        const val ETHERNET = 1
        const val WIFI = 2
        const val CELLULAR = 4
        const val VPN = 8
    }
}

/** Passes video on to whatever view there is at the moment. */
class SwitchSink : VideoSink {
    @Volatile
    var target: VideoSink? = null

    override fun onFrame(frame: org.webrtc.VideoFrame) {
        target?.onFrame(frame)
    }
}
