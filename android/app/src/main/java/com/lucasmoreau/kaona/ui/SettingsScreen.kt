package com.lucasmoreau.kaona.ui

import com.lucasmoreau.kaona.app.KaonaSounds
import com.lucasmoreau.kaona.app.BugReport
import android.content.Intent
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.KeyboardArrowRight
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Icon
import androidx.compose.material3.Slider
import androidx.compose.material3.SliderDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.core.content.FileProvider
import com.lucasmoreau.kaona.BuildConfig
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.AppLanguage
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.store.Store
import java.io.File
import kotlin.math.roundToInt

/** Settings, in the iPhone's order and words. */
@Composable
fun SettingsScreen(model: CameraViewModel, onClose: () -> Unit, onPro: () -> Unit, onPresets: () -> Unit, onPrivacy: () -> Unit,
                   onBugReport: () -> Unit, onAccount: () -> Unit) {
    val context = LocalContext.current
    val pro by Store.isPro.collectAsState()
    val account by com.lucasmoreau.kaona.account.KaonaAccount.user.collectAsState()
    var quality by remember { mutableFloatStateOf(Prefs.jpegQuality) }
    var limit by remember { mutableIntStateOf(Prefs.sessionLimit) }
    var edge by remember { mutableIntStateOf(Prefs.previewEdge) }
    var adaptive by remember { mutableStateOf(Prefs.adaptivePresets) }
    var nightTarget by remember { mutableFloatStateOf(Prefs.nightTarget) }
    var mirror by remember { mutableStateOf(Prefs.mirrorSelfies) }
    var location by remember { mutableStateOf(Prefs.location) }
    var qr by remember { mutableStateOf(Prefs.scanQR) }
    var choosingLanguage by remember { mutableStateOf(false) }
    var confirmReset by remember { mutableStateOf(false) }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.size(60.dp))
            Spacer(Modifier.weight(1f))
            Text(L.t("Settings"), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
            Spacer(Modifier.weight(1f))
            ToolText(L.t("Done"), onClose)
        }
        Column(Modifier.verticalScroll(rememberScrollState()).padding(horizontal = 16.dp).padding(bottom = 30.dp)) {
            Group {
                LinkRow(L.t("Kaona Pro"), if (pro) L.t("Unlocked") else L.t("Unlock"),
                    if (pro) Kaona.Green else Kaona.Yellow, onPro)
            }
            // Optional: the camera never asks for it.
            Group { LinkRow("Kaona ID", account?.label ?: L.t("Not signed in"), Color.White.copy(alpha = 0.6f), onAccount) }
            Group(footer = L.t("Permission requests and other screens drawn by Android follow this language too.")) {
                LinkRow(L.t("Language"), AppLanguage.current.label, Color.White.copy(alpha = 0.6f)) { choosingLanguage = true }
                LinkRow(L.t("Report a bug"), "", Color.Transparent, onBugReport)
            }
            // The suite's sounds (Kaona Kit 1.3.0): all of them, then one switch
            // per type. No hover row: a phone has no pointer.
            var sounds by remember { mutableStateOf(KaonaSounds.isOn) }
            var muted by remember { mutableStateOf(KaonaSounds.mutedGroups) }
            Group(footer = L.t("Short sounds for clicks, switches, notifications and windows.")) {
                // Heard either way: turned on it answers once on, turned off it
                // says so before falling silent.
                androidx.compose.foundation.layout.Box(Modifier.padding(horizontal = 14.dp, vertical = 4.dp)) {
                    SwitchRow(L.t("Interface sounds"), sounds) { on ->
                        sounds = on
                        if (on) {
                            Prefs.sounds = "on"; KaonaSounds.play(KaonaSounds.Sound.TOGGLE_ON)
                        } else {
                            KaonaSounds.play(KaonaSounds.Sound.TOGGLE_OFF); Prefs.sounds = "off"
                        }
                    }
                }
            }
            if (sounds) {
                Group(header = L.t("Sound types")) {
                    for (group in KaonaSounds.Group.entries) {
                        androidx.compose.foundation.layout.Box(Modifier.padding(horizontal = 14.dp, vertical = 4.dp)) {
                            SwitchRow(L.t(group.label), group.id !in muted) { on ->
                                KaonaSounds.setMuted(group, !on)
                                muted = KaonaSounds.mutedGroups
                                // Switched back on, the type is heard once.
                                if (on) KaonaSounds.play(group.sample)
                            }
                        }
                    }
                }
            }
            Group { LinkRow(L.t("Presets & LUTs"), "", Color.Transparent, onPresets) }

            Group(header = L.t("Output"), footer = L.t("Past 0.95 the file grows quickly for differences no eye will find.")) {
                ValueSlider(L.t("JPEG quality"), String.format(java.util.Locale.US, "%.2f", quality), quality, 0.6f..1f) {
                    quality = (it * 100).roundToInt() / 100f
                    Prefs.jpegQuality = quality
                }
            }
            Group(header = L.t("Session gallery"),
                footer = L.t("Each shot is kept with a small copy without its look, so it can be compared and re-graded. Bigger and more of them means better edits and more storage.")) {
                ValueSlider(L.f("Keep %lld shots", limit), "", limit.toFloat(), 5f..60f) {
                    limit = ((it / 5).roundToInt() * 5).coerceIn(5, 60)
                    Prefs.sessionLimit = limit
                }
                ValueSlider(L.t("Editable size"), "$edge px", edge.toFloat(), 800f..3000f) {
                    edge = ((it / 200).roundToInt() * 200).coerceIn(800, 3000)
                    Prefs.previewEdge = edge
                }
            }
            Group(header = L.t("Night mode"),
                footer = L.t("How bright a stacked night frame is lifted to. The sensor's own limits are spent long before this point; what makes the lift survivable is that averaging a dozen frames removed most of the noise. Raise it and the picture brightens, until the lift starts finding grain instead of detail - which is the honest end of the range.")) {
                ValueSlider(L.t("Night brightness"), String.format(java.util.Locale.US, "%.2f", nightTarget), nightTarget, 0.15f..0.55f) {
                    nightTarget = (it * 100).roundToInt() / 100f
                    Prefs.nightTarget = nightTarget
                }
            }
            Group(footer = L.t("Before a Lightroom preset is applied, each photograph - and the viewfinder, live - is brought to a common base: exposure, white balance, black and white points. A preset made on someone else's photograph then looks as intended on yours, in any light.")) {
                SettingSwitch(L.t("Adaptive presets"), adaptive) { adaptive = it; Prefs.adaptivePresets = it }
            }
            Group(footer = L.t("Saves front-camera photographs the way the viewfinder shows them, as in a mirror. Off keeps them the right way round, as other people see you - text in the picture reads correctly.")) {
                SettingSwitch(L.t("Mirror selfies"), mirror) { mirror = it; Prefs.mirrorSelfies = it }
            }
            Group(footer = L.t("Shows a button when a QR code is in view. Nothing opens until you tap it; links open in your default browser, other text is copied.")) {
                SettingSwitch(L.t("Scan QR codes"), qr) { qr = it; Prefs.scanQR = it }
            }
            Group(footer = L.t("Writes where each photograph was taken into the file. Off means nothing is recorded from the next shot on; photographs already taken keep what they have.")) {
                SettingSwitch(L.t("Save location"), location) { location = it; Prefs.location = it }
            }
            Group(header = L.t("Diagnostics"), footer = L.t("A technical log kept on this phone to help find faults. It is never sent anywhere unless you share it.")) {
                val abilities = model.camera.abilities.value
                InfoRow(L.t("Lenses"), abilities.zooms.joinToString(" ") { zoomLabel(it) })
                InfoRow(L.t("Manual exposure"), if (abilities.manualSensor) L.t("Yes") else L.t("No"))
                InfoRow(L.t("Night mode"), if (abilities.nightAvailable) L.t("Yes") else L.t("No"))
                InfoRow(L.t("Version"), BuildConfig.VERSION_NAME + " (" + BuildConfig.VERSION_CODE + ")")
                LinkRow(L.t("Share the log"), "", Color.Transparent) {
                    val file = File(context.cacheDir, "share").apply { mkdirs() }.let { File(it, "kaona-diagnostics.txt") }
                    file.writeText(Diagnostics.text())
                    val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
                    context.startActivity(Intent.createChooser(Intent(Intent.ACTION_SEND).apply {
                        type = "text/plain"
                        putExtra(Intent.EXTRA_STREAM, uri)
                        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                    }, L.t("Share")))
                }
            }
            if (BuildConfig.DEBUG) {
                var simulate by remember { mutableStateOf(Store.simulatesFree) }
                Group(header = L.t("Development build"),
                    footer = L.t("This build unlocks everything. Turn this on to see the app as someone who has not bought Pro sees it.")) {
                    SettingSwitch(L.t("Simulate the free version"), simulate) { simulate = it; Store.setSimulatesFree(it) }
                }
            }
            Group { LinkRow(L.t("Privacy policy"), "", Color.Transparent, onPrivacy) }
            Group {
                Text(L.t("Reset all settings"), color = Kaona.Red, fontSize = 15.sp,
                    modifier = Modifier.fillMaxWidth().clickable { confirmReset = true }.padding(14.dp))
            }
        }
    }
    if (choosingLanguage) {
        AlertDialog(
            onDismissRequest = { choosingLanguage = false },
            title = { Text(L.t("Language")) },
            text = {
                // Fifteen of them: more than a dialog shows at once.
                Column(Modifier.verticalScroll(rememberScrollState())) {
                    for (language in AppLanguage.entries) {
                        Text(language.label, fontSize = 16.sp,
                            fontWeight = if (language == AppLanguage.current) FontWeight.SemiBold else FontWeight.Normal,
                            modifier = Modifier.fillMaxWidth().clickable {
                                choosingLanguage = false
                                AppLanguage.apply(language)
                            }.padding(vertical = 12.dp))
                    }
                }
            },
            confirmButton = {},
            dismissButton = { TextButton(onClick = { choosingLanguage = false }) { Text(L.t("Cancel")) } },
        )
    }
    if (confirmReset) {
        AlertDialog(
            onDismissRequest = { confirmReset = false },
            title = { Text(L.t("Reset all settings")) },
            confirmButton = { TextButton(onClick = { confirmReset = false; Prefs.resetAll(); onClose() }) {
                Text(L.t("Reset"), color = Kaona.Red) } },
            dismissButton = { TextButton(onClick = { confirmReset = false }) { Text(L.t("Cancel")) } },
        )
    }
}

@Composable
fun Group(header: String? = null, footer: String? = null, content: @Composable () -> Unit) {
    Column(Modifier.padding(top = 18.dp)) {
        header?.let {
            Text(it.uppercase(), color = Kaona.Faint, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                modifier = Modifier.padding(start = 14.dp, bottom = 6.dp))
        }
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(12.dp)).background(Color(0xFF1C1C1E))) { content() }
        footer?.let {
            Text(it, color = Kaona.Faint, fontSize = 12.sp, modifier = Modifier.padding(horizontal = 14.dp, vertical = 6.dp))
        }
    }
}

@Composable
fun LinkRow(label: String, value: String, valueColor: Color, onClick: () -> Unit) {
    Row(Modifier.fillMaxWidth().clickable(onClick = onClick).padding(14.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
        if (value.isNotEmpty()) Text(value, color = valueColor, fontSize = 15.sp)
        Icon(Icons.AutoMirrored.Filled.KeyboardArrowRight, null, tint = Color.White.copy(alpha = 0.3f))
    }
}

@Composable
private fun InfoRow(label: String, value: String) {
    Row(Modifier.fillMaxWidth().padding(14.dp)) {
        Text(label, color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
        MonoText(value, size = 13.sp, color = Color.White.copy(alpha = 0.6f), weight = FontWeight.Normal)
    }
}

@Composable
private fun ValueSlider(label: String, value: String, current: Float, range: ClosedFloatingPointRange<Float>, onChange: (Float) -> Unit) {
    Column(Modifier.padding(horizontal = 14.dp, vertical = 8.dp)) {
        Row {
            Text(label, color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
            MonoText(value, size = 13.sp, color = Color.White.copy(alpha = 0.6f), weight = FontWeight.Normal)
        }
        Slider(current, onChange, valueRange = range,
            colors = SliderDefaults.colors(thumbColor = Color.White, activeTrackColor = Kaona.Yellow))
    }
}

/** A switch row inset like every other row of a group. */
@Composable
fun SettingSwitch(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    androidx.compose.foundation.layout.Box(Modifier.padding(horizontal = 14.dp, vertical = 4.dp)) {
        // Only the hand on the switch makes a sound: values brought by Kaona ID do not pass here.
        SwitchRow(label, checked) { on ->
            onChange(on)
            KaonaSounds.play(if (on) KaonaSounds.Sound.TOGGLE_ON else KaonaSounds.Sound.TOGGLE_OFF)
        }
    }
}
