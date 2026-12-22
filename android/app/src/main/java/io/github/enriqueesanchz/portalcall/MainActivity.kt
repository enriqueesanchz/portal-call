package io.github.enriqueesanchz.portalcall

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Color
import android.os.Build
import android.os.Bundle
import android.view.View
import android.view.WindowManager
import android.view.inputmethod.EditorInfo
import androidx.activity.ComponentActivity
import androidx.activity.SystemBarStyle
import androidx.activity.addCallback
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.core.view.ViewCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.isVisible
import com.google.zxing.BarcodeFormat
import com.google.zxing.qrcode.QRCodeWriter
import com.journeyapps.barcodescanner.ScanContract
import com.journeyapps.barcodescanner.ScanOptions
import io.github.enriqueesanchz.portalcall.CallState.Phase
import io.github.enriqueesanchz.portalcall.databinding.MainBinding
import org.webrtc.PeerConnection.PeerConnectionState
import org.webrtc.RendererCommon.ScalingType
import io.github.enriqueesanchz.portalcall.call.Call as Core

class MainActivity : ComponentActivity() {
    private lateinit var ui: MainBinding
    private var shown: Media? = null // whose video is on the screen
    private var shownTicket: String? = null
    private var afterPermissions: (() -> Unit)? = null

    private val askPermissions = registerForActivityResult(ActivityResultContracts.RequestMultiplePermissions()) {
        val then = afterPermissions
        afterPermissions = null
        if (granted(Manifest.permission.RECORD_AUDIO)) then?.invoke()
        else Calls.showError(getString(R.string.need_mic))
    }
    private val scan = registerForActivityResult(ScanContract()) { it.contents?.let(::join) }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        enableEdgeToEdge(SystemBarStyle.dark(Color.TRANSPARENT), SystemBarStyle.dark(Color.TRANSPARENT))
        ui = MainBinding.inflate(layoutInflater)
        setContentView(ui.root)
        ViewCompat.setOnApplyWindowInsetsListener(ui.insets) { v, insets ->
            val i = insets.getInsets(
                WindowInsetsCompat.Type.systemBars() or WindowInsetsCompat.Type.displayCutout() or WindowInsetsCompat.Type.ime()
            )
            v.setPadding(i.left, i.top, i.right, i.bottom)
            insets
        }
        ui.local.setZOrderMediaOverlay(true)

        ui.start.setOnClickListener { withPermissions { Calls.start(this) } }
        ui.scan.setOnClickListener {
            scan.launch(ScanOptions().setDesiredBarcodeFormats(ScanOptions.QR_CODE)
                .setPrompt(getString(R.string.scan_prompt)).setBeepEnabled(false).setOrientationLocked(false))
        }
        ui.join.setOnClickListener { join(ui.ticket.text.toString()) }
        ui.ticket.setOnEditorActionListener { _, action, _ ->
            (action == EditorInfo.IME_ACTION_GO).also { if (it) join(ui.ticket.text.toString()) }
        }
        ui.share.setOnClickListener {
            val text = Intent(Intent.ACTION_SEND).setType("text/plain").putExtra(Intent.EXTRA_TEXT, Core.Link + Calls.state.ticket)
            startActivity(Intent.createChooser(text, getString(R.string.share)))
        }
        ui.cancel.setOnClickListener { Calls.hangUp() }
        ui.hangUp.setOnClickListener { Calls.hangUp() }
        ui.mic.setOnClickListener { Calls.toggleMic() }
        ui.camera.setOnClickListener { Calls.toggleCamera() }
        ui.speaker.setOnClickListener { Calls.toggleSpeaker() }
        ui.flip.setOnClickListener { Calls.media?.flip { front -> runOnUiThread { ui.local.setMirror(front) } } }
        // Back leaves a call running, as Home does.
        onBackPressedDispatcher.addCallback(this) {
            if (Calls.state.phase == Phase.HOME) finish() else moveTaskToBack(true)
        }

        Calls.onChange = ::render
        render(Calls.state)
        if (savedInstanceState == null) open(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        open(intent)
    }

    override fun onStart() {
        super.onStart()
        Calls.visible = true
    }

    override fun onStop() {
        Calls.visible = false
        super.onStop()
    }

    override fun onDestroy() {
        Calls.onChange = null
        showVideo(null)
        super.onDestroy()
    }

    /** A link only fills the ticket in: the user decides whether to call. */
    private fun open(intent: Intent) {
        if (BuildConfig.DEBUG) {
            intent.getStringExtra("stun")?.let { Calls.stun = it }
            intent.getStringExtra("dht")?.let { Calls.dht = it }
        }
        if (intent.action == Intent.ACTION_VIEW && Calls.state.phase == Phase.HOME) {
            try {
                ui.ticket.setText(Core.checkTicket(intent.dataString.orEmpty()))
            } catch (_: Exception) {
                Calls.showError(getString(R.string.bad_ticket))
            }
        }
    }

    private fun join(text: String) {
        val ticket = try {
            Core.checkTicket(text)
        } catch (_: Exception) {
            return Calls.showError(getString(R.string.bad_ticket))
        }
        withPermissions {
            ui.ticket.setText("")
            Calls.join(this, ticket)
        }
    }

    private fun granted(permission: String) = checkSelfPermission(permission) == PackageManager.PERMISSION_GRANTED

    /** Asks for what is missing. Only the microphone is a must. */
    private fun withPermissions(then: () -> Unit) {
        val wanted = mutableListOf(Manifest.permission.RECORD_AUDIO, Manifest.permission.CAMERA)
        if (Build.VERSION.SDK_INT >= 33) wanted += Manifest.permission.POST_NOTIFICATIONS
        val missing = wanted.filterNot(::granted)
        if (missing.isEmpty()) return then()
        afterPermissions = then
        askPermissions.launch(missing.toTypedArray())
    }

    private fun render(s: CallState) {
        ui.home.isVisible = s.phase == Phase.HOME
        ui.waiting.isVisible = s.phase == Phase.WAITING
        ui.call.isVisible = s.phase == Phase.CALL
        ui.controls.isVisible = s.phase == Phase.CALL
        if (ui.error.text.toString() != s.error) ui.error.text = s.error
        if (ui.progress.text.toString() != s.progress) ui.progress.text = s.progress
        ui.invite.isVisible = s.ticket != null
        if (s.ticket != shownTicket) {
            shownTicket = s.ticket
            ui.qr.setImageBitmap(s.ticket?.let { qr(Core.Scheme + it) })
        }

        showVideo(Calls.media.takeIf { s.phase == Phase.CALL })
        val hasCamera = Calls.media?.hasCamera == true
        off(ui.mic, !s.mic)
        off(ui.camera, !s.camera || !hasCamera)
        // Not dimmed when off: the sound still comes out, of the earpiece or headphones.
        ui.speaker.setImageResource(if (s.speaker) R.drawable.ic_speaker else R.drawable.ic_earpiece)
        describe(ui.speaker, s.speaker)
        ui.camera.isEnabled = hasCamera
        ui.flip.isEnabled = hasCamera && s.camera
        ui.local.isVisible = s.phase == Phase.CALL && hasCamera && s.camera
        val note = when {
            s.connection == PeerConnectionState.DISCONNECTED || s.connection == PeerConnectionState.FAILED -> R.string.bad_connection
            s.connection != PeerConnectionState.CONNECTED -> R.string.connecting
            !s.peerMic && !s.peerCamera -> R.string.peer_both_off
            !s.peerMic -> R.string.peer_mic_off
            !s.peerCamera -> R.string.peer_camera_off
            else -> null
        }
        ui.note.isVisible = note != null
        if (note != null) ui.note.setText(note)
        if (s.phase == Phase.CALL) window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        else window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
    }

    private fun off(button: View, off: Boolean) {
        button.isSelected = off
        describe(button, !off)
    }

    private fun describe(button: View, on: Boolean) = ViewCompat.setStateDescription(button, if (on) "On" else "Off")

    private fun showVideo(m: Media?) {
        if (m === shown) return
        shown?.let {
            it.remote.target = null
            it.local.target = null
            ui.remote.release()
            ui.local.release()
        }
        shown = m
        if (m == null) return
        ui.remote.init(m.egl.eglBaseContext, null)
        ui.local.init(m.egl.eglBaseContext, null)
        ui.remote.setScalingType(ScalingType.SCALE_ASPECT_FIT)
        ui.local.setScalingType(ScalingType.SCALE_ASPECT_FILL)
        ui.local.setMirror(m.frontCamera)
        m.remote.target = ui.remote
        m.local.target = ui.local
    }

    private fun qr(text: String): Bitmap {
        val code = QRCodeWriter().encode(text, BarcodeFormat.QR_CODE, 600, 600)
        val pixels = IntArray(code.width * code.height) { i ->
            if (code[i % code.width, i / code.width]) Color.BLACK else Color.WHITE
        }
        return Bitmap.createBitmap(pixels, code.width, code.height, Bitmap.Config.ARGB_8888)
    }
}
