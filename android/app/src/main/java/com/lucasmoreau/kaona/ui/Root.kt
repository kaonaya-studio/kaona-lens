package com.lucasmoreau.kaona.ui

import androidx.compose.runtime.getValue
import androidx.compose.runtime.collectAsState
import com.lucasmoreau.kaona.Incoming
import androidx.core.view.WindowInsetsCompat
import androidx.core.view.WindowCompat
import androidx.compose.ui.platform.LocalView
import kotlinx.coroutines.delay
import com.lucasmoreau.kaona.ManualDial
import com.lucasmoreau.kaona.app.Demo
import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.remember
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.photos.Shot

/** Where the app can be, over the camera. */
sealed interface Route {
    data object Gallery : Route
    data class Pager(val startId: String) : Route
    data class Editor(val request: EditorRequest) : Route
    data object Settings : Route
    data object Pro : Route
    data object Presets : Route
    data class Map(val focus: Shot? = null) : Route
    data object Privacy : Route
    data object BugReport : Route
    data object Account : Route
    data object Devices : Route
}

/** What the editor opens: a shot from the gallery, or a photograph from the library. */
data class EditorRequest(val shot: Shot? = null, val importUri: android.net.Uri? = null)

/**
 * The camera, always underneath, and a stack of screens over it - the
 * iPhone's sheets and full-screen covers. Back closes the top one.
 */
@Composable
fun KaonaRoot(model: CameraViewModel) {
    val stack = remember { mutableStateListOf<Route>() }
    fun push(route: Route) { stack.add(route) }
    fun pop() { if (stack.isNotEmpty()) stack.removeAt(stack.lastIndex) }
    BackHandler(enabled = stack.isNotEmpty()) { pop() }

    val away = stack.isNotEmpty()
    LaunchedEffect(away) { model.changeAway(away) }
    // The camera hides the status bar, as the iPhone's does; every screen over
    // it shows the bar again, as the iPhone's sheets do.
    val view = LocalView.current
    LaunchedEffect(away) {
        val window = (view.context as? android.app.Activity)?.window ?: return@LaunchedEffect
        WindowCompat.getInsetsController(window, view).apply {
            if (away) show(WindowInsetsCompat.Type.statusBars()) else hide(WindowInsetsCompat.Type.statusBars())
        }
    }

    // A photograph another app handed over goes straight to the editor.
    val incoming by Incoming.photo.collectAsState()
    LaunchedEffect(incoming) {
        val uri = incoming ?: return@LaunchedEffect
        Incoming.photo.value = null
        stack.clear()
        push(Route.Editor(EditorRequest(importUri = uri)))
    }

    // The demo opens what its scene asks for, as a person would tap their way there.
    LaunchedEffect(Unit) {
        if (!Demo.isOn) return@LaunchedEffect
        if (Demo.seeding) model.demoSeed()
        delay(1200)
        when {
            Demo.scene == "manual" -> {
                if (!model.manualExposure) model.toggleManualExposure()
                model.manualDial = when (Demo.dial) {
                    "iso" -> ManualDial.ISO
                    "focus" -> ManualDial.FOCUS
                    else -> ManualDial.SHUTTER
                }
            }
            Demo.scene == "settings" -> push(Route.Settings)
            Demo.scene == "pro" -> push(Route.Pro)
            Demo.scene == "presets" -> push(Route.Presets)
            Demo.scene in setOf("gallery", "map", "photo") || Demo.opensEditor -> {
                push(Route.Gallery)
                delay(1200)
                val shot = model.shots.getOrNull(Demo.shotIndex)
                when {
                    Demo.scene == "map" -> push(Route.Map())
                    Demo.scene == "photo" && shot != null -> push(Route.Pager(shot.id))
                    Demo.opensEditor && shot != null -> {
                        push(Route.Pager(shot.id))
                        delay(800)
                        push(Route.Editor(EditorRequest(shot = shot)))
                    }
                }
            }
        }
    }

    Box(Modifier.fillMaxSize().background(Color.Black)) {
        CameraScreen(
            model = model,
            away = away,
            onGallery = { push(Route.Gallery) },
            onSettings = { push(Route.Settings) },
            onPresets = { push(Route.Presets) },
            onPro = { push(Route.Pro) },
        )
        for (route in stack) {
            Box(Modifier.fillMaxSize().background(Color.Black)) {
                Screen(route, model, ::push, ::pop)
            }
        }
        // Over every screen, so what the camera says is seen wherever one is.
        model.toast?.let { message ->
            Text(
                message,
                color = Color.White,
                fontSize = 13.sp,
                fontWeight = FontWeight.Medium,
                modifier = Modifier
                    .align(Alignment.TopCenter)
                    .statusBarsPadding()
                    .padding(top = 60.dp)
                    .background(Color.Black.copy(alpha = 0.7f), RoundedCornerShape(50))
                    .padding(horizontal = 14.dp, vertical = 8.dp),
            )
        }
    }
}

@Composable
private fun Screen(route: Route, model: CameraViewModel, push: (Route) -> Unit, pop: () -> Unit) {
    when (route) {
        Route.Gallery -> GalleryScreen(
            model = model,
            onClose = pop,
            onOpen = { push(Route.Pager(it.id)) },
            onMap = { push(Route.Map()) },
            onImport = { push(Route.Editor(EditorRequest(importUri = it))) },
            onPresets = { push(Route.Presets) },
            onPro = { push(Route.Pro) },
        )
        is Route.Pager -> PagerScreen(
            model = model,
            startId = route.startId,
            onClose = pop,
            onEdit = { push(Route.Editor(EditorRequest(shot = it))) },
            onMap = { push(Route.Map(it)) },
        )
        is Route.Map -> MapScreen(model, route.focus, onClose = pop, onOpen = { pop(); push(Route.Pager(it.id)) })
        Route.Settings -> SettingsScreen(
            model = model,
            onClose = pop,
            onPro = { push(Route.Pro) },
            onPresets = { push(Route.Presets) },
            onPrivacy = { push(Route.Privacy) },
            onBugReport = { push(Route.BugReport) },
            onAccount = { push(Route.Account) },
        )
        Route.Account -> AccountScreen(onClose = pop, onPro = { push(Route.Pro) }, onPrivacy = { push(Route.Privacy) }, onDevices = { push(Route.Devices) })
        Route.Devices -> DevicesScreen(onClose = pop)
        Route.Pro -> ProScreen(onClose = pop, onPrivacy = { push(Route.Privacy) })
        Route.Presets -> PresetManagerScreen(model, onClose = pop, onPro = { push(Route.Pro) })
        Route.Privacy -> PrivacyScreen(onClose = pop)
        Route.BugReport -> BugReportScreen(onClose = pop)
        is Route.Editor -> com.lucasmoreau.kaona.ui.editor.EditorScreen(model, route.request, onClose = pop,
            onPro = { push(Route.Pro) })
    }
}

/** A screen not built yet - says so, and lets you back out. */
@Composable
fun Placeholder(name: String, onBack: () -> Unit) {
    Column(Modifier.fillMaxSize().padding(36.dp), verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally) {
        Text(name, color = Color.White, fontSize = 16.sp)
        Text(L.t("Close"), color = Color.Black, fontWeight = FontWeight.SemiBold,
            modifier = Modifier.padding(top = 20.dp).clip(RoundedCornerShape(50)).background(Color.White)
                .clickable(onClick = onBack).padding(horizontal = 24.dp, vertical = 10.dp))
    }
}

@Composable
fun PermissionScreen(onRequest: () -> Unit) {
    Column(
        Modifier.fillMaxSize().background(Color.Black).padding(36.dp),
        verticalArrangement = Arrangement.Center,
        horizontalAlignment = Alignment.CenterHorizontally,
    ) {
        Text(L.t("Camera access is off. Enable it in Settings."), color = Color.White.copy(alpha = 0.8f), fontSize = 16.sp)
        Text(
            L.t("Allow the camera"),
            color = Color.Black,
            fontSize = 15.sp,
            fontWeight = FontWeight.SemiBold,
            modifier = Modifier
                .padding(top = 24.dp)
                .clip(RoundedCornerShape(50))
                .background(Color.White)
                .clickable(onClick = onRequest)
                .padding(horizontal = 24.dp, vertical = 12.dp),
        )
    }
}
