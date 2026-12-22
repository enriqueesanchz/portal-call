package io.github.enriqueesanchz.portalcall

import android.annotation.SuppressLint
import android.content.Context
import android.os.Handler
import android.os.Looper
import android.util.Log
import io.github.enriqueesanchz.portalcall.call.Call_ as Call // gomobile: Call is the package
import org.json.JSONObject
import org.webrtc.PeerConnection.PeerConnectionState

/** What the screen shows. */
data class CallState(
    val phase: Phase = Phase.HOME,
    val error: String = "",
    val ticket: String? = null,
    val progress: String = "",
    val mic: Boolean = true,
    val camera: Boolean = true,
    val speaker: Boolean = true,
    val peerMic: Boolean = true,
    val peerCamera: Boolean = true,
    val connection: PeerConnectionState = PeerConnectionState.NEW,
) {
    enum class Phase { HOME, WAITING, CALL }
}

/**
 * The one call there can be. It outlives the activity, and only runs on the
 * main thread.
 */
@SuppressLint("StaticFieldLeak") // the application's context
object Calls {
    private val main = Handler(Looper.getMainLooper())
    private lateinit var context: Context
    private var call: Call? = null
    private var audio: AudioRoute? = null

    var media: Media? = null
        private set
    var state = CallState()
        private set(value) {
            field = value
            onChange?.invoke(value)
        }
    var onChange: ((CallState) -> Unit)? = null

    /** For tests: STUN servers and DHT nodes instead of the public ones. */
    var stun = ""
    var dht = ""

    /** Whether the user sees us. We only film then. */
    var visible = false
        set(value) {
            field = value
            updateMedia()
        }

    fun start(context: Context) = begin(context) { it.start() }

    fun join(context: Context, ticket: String) = begin(context) { it.join(ticket) }

    private fun begin(context: Context, run: (Call) -> Unit) {
        if (call != null) return
        this.context = context.applicationContext
        state = CallState(CallState.Phase.WAITING, progress = context.getString(R.string.starting))
        CallService.start(this.context)
        val events = Events()
        val c = Call(events)
        events.call = c
        call = c
        c.setServers(stun, dht)
        run(c)
    }

    fun hangUp() {
        call?.close()
    }

    fun showError(text: String) {
        if (call == null) state = CallState(error = text)
    }

    fun toggleMic() = change { it.copy(mic = !it.mic) }
    fun toggleCamera() = change { it.copy(camera = !it.camera) }

    fun toggleSpeaker() {
        state = state.copy(speaker = !state.speaker)
        audio?.speaker(state.speaker)
    }

    private fun change(edit: (CallState) -> CallState) {
        state = edit(state)
        updateMedia()
    }

    private fun updateMedia() {
        val m = media ?: return
        m.setMic(state.mic)
        m.setCamera(state.camera && visible)
        send(JSONObject().put("type", "state").put("mic", state.mic)
            .put("camera", state.camera && visible && m.hasCamera))
    }

    private fun send(message: JSONObject) {
        try {
            call?.send(message.toString())
        } catch (_: Exception) { // it just ended: onEnded follows
        }
    }

    private fun connected(caller: Boolean) {
        val route = AudioRoute(context)
        audio = route
        val m = Media(
            context,
            send = { type, sdp -> main.post { send(JSONObject().put("type", type).put("sdp", sdp)) } },
            onState = { s -> main.post { if (media != null) state = state.copy(connection = s) } },
            onError = { e -> main.post { fail(e) } },
        )
        media = m
        state = state.copy(phase = CallState.Phase.CALL, speaker = route.start())
        CallService.start(context) // a new notification
        updateMedia()
        if (caller) m.offer()
    }

    private fun message(json: String) {
        val m = JSONObject(json)
        when (m.optString("type")) {
            "offer", "answer" -> media?.receive(m.getString("type"), m.getString("sdp"))
            "state" -> state = state.copy(peerMic = m.optBoolean("mic"), peerCamera = m.optBoolean("camera"))
        }
    }

    private fun fail(e: String) {
        if (call == null) return
        call?.close()
        ended(context.getString(R.string.call_failed, e))
    }

    private fun ended(reason: String) {
        call = null
        val m = media
        media = null
        state = CallState(error = reason) // the screen lets go of the video first
        m?.close()
        audio?.stop()
        audio = null
        CallService.stop(context)
    }

    /** Brings one call's events to the main thread, and drops late ones. */
    private class Events : io.github.enriqueesanchz.portalcall.call.Handler {
        lateinit var call: Call

        private fun post(f: () -> Unit) {
            main.post {
                if (Calls.call !== call) return@post
                try {
                    f()
                } catch (e: Exception) {
                    fail(e.message ?: e.toString())
                }
            }
        }

        override fun onTicket(ticket: String) = post {
            if (BuildConfig.DEBUG) Log.d("portal-call", "ticket $ticket") // for test/phone.mjs
            state = state.copy(ticket = ticket)
        }
        override fun onProgress(text: String) = post { state = state.copy(progress = text) }
        override fun onConnected(caller: Boolean) = post { connected(caller) }
        override fun onMessage(json: String) = post { message(json) }
        override fun onEnded(kind: String, reason: String) = post { ended(reason) }
    }
}
