package com.lucasmoreau.kaona

import androidx.core.content.IntentCompat
import android.net.Uri
import android.content.Intent
import android.Manifest
import android.content.pm.PackageManager
import android.graphics.Color
import android.os.Bundle
import android.view.KeyEvent
import androidx.activity.viewModels
import androidx.activity.SystemBarStyle
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.compose.setContent
import androidx.activity.enableEdgeToEdge
import androidx.activity.result.contract.ActivityResultContracts
import androidx.appcompat.app.AppCompatActivity
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.darkColorScheme
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.platform.LocalContext
import androidx.core.content.ContextCompat
import androidx.core.view.WindowCompat
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowInsetsControllerCompat
import androidx.lifecycle.viewmodel.compose.viewModel
import com.lucasmoreau.kaona.ui.KaonaRoot
import com.lucasmoreau.kaona.ui.Kaona
import com.lucasmoreau.kaona.ui.PermissionScreen

class MainActivity : AppCompatActivity() {
    private val model: CameraViewModel by viewModels()

    /**
     * The volume buttons fire the shutter while the camera is on screen - a
     * camera you have to tap on glass to fire is a camera you cannot hold
     * steady. Taken on release, as the iPhone takes its capture events.
     */
    private fun isShutterKey(keyCode: Int) =
        keyCode == KeyEvent.KEYCODE_VOLUME_UP || keyCode == KeyEvent.KEYCODE_VOLUME_DOWN ||
            keyCode == KeyEvent.KEYCODE_CAMERA

    private fun cameraShowing(): Boolean =
        ContextCompat.checkSelfPermission(this, Manifest.permission.CAMERA) == PackageManager.PERMISSION_GRANTED &&
            !model.away && model.isRunning

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        receive(intent)
    }

    /** A photograph handed over by another app, for the editor. */
    private fun receive(intent: Intent?) {
        // The link of the Kaona ID sign-in mail, touched on this phone.
        if (intent?.action == Intent.ACTION_VIEW && intent.data?.scheme == "kaonalens") {
            intent.data?.let { com.lucasmoreau.kaona.account.KaonaAccount.signIn(it) }
            return
        }
        val uri = when (intent?.action) {
            Intent.ACTION_SEND -> IntentCompat.getParcelableExtra(intent, Intent.EXTRA_STREAM, Uri::class.java)
            Intent.ACTION_EDIT -> intent.data
            else -> null
        } ?: return
        if (!isForeignPhoto(uri)) {
            com.lucasmoreau.kaona.app.Diagnostics.log("incoming photo refused: ${uri.scheme ?: "no scheme"}")
            return
        }
        Incoming.photo.value = uri
    }

    /**
     * Only a photo another app shares through its own content provider. A
     * `file://` address, or one of Kaona's own `FileProvider`, would let any
     * app open Kaona's private files in the editor, from where saving or
     * sharing takes them out (audit of 2 December 2026, P2-6).
     */
    private fun isForeignPhoto(uri: Uri): Boolean {
        if (!uri.scheme.equals(android.content.ContentResolver.SCHEME_CONTENT, ignoreCase = true)) return false
        // "user@authority" is still that authority.
        val authority = uri.authority?.substringAfterLast('@')?.lowercase() ?: return false
        return authority.isNotEmpty() && authority != "$packageName.files".lowercase()
    }

    override fun onKeyDown(keyCode: Int, event: KeyEvent): Boolean {
        if (isShutterKey(keyCode) && cameraShowing()) return true
        return super.onKeyDown(keyCode, event)
    }

    override fun onKeyUp(keyCode: Int, event: KeyEvent): Boolean {
        if (isShutterKey(keyCode) && cameraShowing()) {
            if (model.videoMode) model.toggleRecording() else model.shutter()
            return true
        }
        return super.onKeyUp(keyCode, event)
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        com.lucasmoreau.kaona.app.Demo.read(intent, this)
        // A run of screenshots outlasts the screen's timeout.
        if (com.lucasmoreau.kaona.app.Demo.isOn) window.addFlags(android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        // Only when the activity is new: one that is recreated - the phone
        // turned, the language changed - is handed the same intent again, and a
        // sign-in link would be tried a second time.
        if (savedInstanceState == null) receive(intent)
        enableEdgeToEdge(
            statusBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
            navigationBarStyle = SystemBarStyle.dark(Color.TRANSPARENT),
        )
        // A camera hides the status bar, as the iPhone's does; a swipe brings it back.
        WindowCompat.getInsetsController(window, window.decorView).apply {
            hide(WindowInsetsCompat.Type.statusBars())
            systemBarsBehavior = WindowInsetsControllerCompat.BEHAVIOR_SHOW_TRANSIENT_BARS_BY_SWIPE
        }
        setContent {
            MaterialTheme(colorScheme = darkColorScheme(primary = Kaona.Yellow)) { App() }
        }
    }
}

@Composable
private fun App() {
    val context = LocalContext.current
    var granted by remember {
        mutableStateOf(ContextCompat.checkSelfPermission(context, Manifest.permission.CAMERA) ==
            PackageManager.PERMISSION_GRANTED)
    }
    val request = rememberLauncherForActivityResult(ActivityResultContracts.RequestPermission()) { granted = it }
    LaunchedEffect(Unit) { if (!granted) request.launch(Manifest.permission.CAMERA) }
    if (granted) {
        val model: CameraViewModel = viewModel()
        KaonaRoot(model)
    } else {
        PermissionScreen { request.launch(Manifest.permission.CAMERA) }
    }
}
