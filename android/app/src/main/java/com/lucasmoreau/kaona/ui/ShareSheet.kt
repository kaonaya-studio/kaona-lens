package com.lucasmoreau.kaona.ui

import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.Switch
import androidx.compose.material3.SwitchDefaults
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.window.Dialog
import androidx.core.content.FileProvider
import androidx.core.content.edit
import androidx.exifinterface.media.ExifInterface
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.KaonaSounds
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.photos.Originals
import com.lucasmoreau.kaona.photos.Shot
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * Sharing at the size and format wanted, with the place removed unless asked
 * to keep it - the iPhone's share options, remembered between shares.
 */
@Composable
fun ShareSheet(shot: Shot, onClose: () -> Unit) {
    val context = LocalContext.current
    val prefs = Prefs.store
    var size by remember { mutableIntStateOf(prefs.getInt("kaona.share.size", 0)) }
    var png by remember { mutableStateOf(prefs.getString("kaona.share.format", "jpeg") == "png") }
    var quality by remember { mutableFloatStateOf(prefs.getFloat("kaona.share.quality", 0.92f)) }
    var removeLocation by remember { mutableStateOf(prefs.getBoolean("kaona.share.removeLocation", true)) }
    var removeAll by remember { mutableStateOf(prefs.getBoolean("kaona.share.removeMetadata", false)) }
    // The Share button, as the kit's confirm: at work, done, or shaken.
    var phase by remember { mutableStateOf<ConfirmPhase>(ConfirmPhase.Idle) }
    var failures by remember { mutableIntStateOf(0) }
    val reduced = reducedMotion()
    val scope = rememberCoroutineScope()

    Dialog(onDismissRequest = onClose) {
        Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Color(0xFF1C1C1E)).padding(18.dp)) {
            Row(verticalAlignment = Alignment.CenterVertically) {
                ToolText(L.t("Cancel"), onClose)
                Spacer(Modifier.weight(1f))
                Text(L.t("Share"), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                Spacer(Modifier.weight(1f))
                KaonaConfirmLabel(phase, failures, Modifier.clickableNoRipple {
                    if (phase != ConfirmPhase.Idle) return@clickableNoRipple
                    prefs.edit {
                        putInt("kaona.share.size", size); putString("kaona.share.format", if (png) "png" else "jpeg")
                        putFloat("kaona.share.quality", quality); putBoolean("kaona.share.removeLocation", removeLocation)
                        putBoolean("kaona.share.removeMetadata", removeAll)
                    }
                    phase = ConfirmPhase.Working()
                    scope.launch {
                        val file = withContext(Dispatchers.IO) {
                            export(context, shot, size, png, quality, removeLocation, removeAll) { done ->
                                scope.launch { if (phase is ConfirmPhase.Working) phase = ConfirmPhase.Working(done) }
                            }
                        }
                        if (file == null) {
                            // Said, and left open to try again, rather than closed in silence.
                            KaonaSounds.play(KaonaSounds.Sound.ERROR)
                            phase = ConfirmPhase.Idle
                            failures++
                            return@launch
                        }
                        phase = ConfirmPhase.Done
                        KaonaSounds.play(KaonaSounds.Sound.DONE)
                        // The check draws in 320 ms; the system's sheet comes after it.
                        delay(if (reduced) 250 else 450)
                        send(context, file, png)
                        onClose()
                    }
                }) {
                    Text(L.t("Share"), color = Kaona.Yellow, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                }
            }
            Section(L.t("Size"))
            ChipRow(L.t("Longest side")) {
                for ((value, label) in listOf(0 to L.t("Full"), 4096 to "4096", 2048 to "2048", 1080 to "1080")) {
                    ToggleChip(label, size == value) { size = value }
                }
            }
            Section(L.t("Format"))
            ChipRow(L.t("Format")) {
                ToggleChip("JPEG", !png) { png = false }
                ToggleChip("PNG", png) { png = true }
            }
            if (!png) LabelledSlider(L.t("Quality"), quality, 0.6f..1f, "${(quality * 100).toInt()}%") { quality = it }
            Section(L.t("Privacy"))
            SwitchRow(L.t("Remove location"), removeLocation) { removeLocation = it }
            SwitchRow(L.t("Remove all metadata"), removeAll) { removeAll = it }
            Text(L.t("Removing all metadata also removes the camera, lens, exposure and date."), fontSize = 12.sp,
                color = Kaona.Faint, modifier = Modifier.padding(top = 4.dp))
        }
    }
}

@Composable
private fun Section(title: String) {
    Text(title.uppercase(), color = Kaona.Faint, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
        modifier = Modifier.padding(top = 14.dp, bottom = 6.dp))
}

@Composable
fun SwitchRow(label: String, checked: Boolean, onChange: (Boolean) -> Unit) {
    Row(Modifier.fillMaxWidth().padding(vertical = 2.dp), verticalAlignment = Alignment.CenterVertically) {
        Text(label, color = Color.White, fontSize = 15.sp, modifier = Modifier.weight(1f))
        Switch(checked, onChange, colors = SwitchDefaults.colors(checkedTrackColor = Kaona.Green))
    }
}

fun Modifier.clickableNoRipple(onClick: () -> Unit): Modifier = this.then(
    Modifier.clickable(interactionSource = null, indication = null, onClick = onClick)
)

/**
 * [progress] says how far along it is - only what is known: the picture read
 * (0.6), compressed (0.9), its notes written (1).
 */
private fun export(context: Context, shot: Shot, size: Int, png: Boolean, quality: Float,
                   removeLocation: Boolean, removeAll: Boolean, progress: (Float) -> Unit = {}): File? = try {
    val bitmap = Originals.decode(context, shot.uri, size) ?: error("cannot read the photograph")
    progress(0.6f)
    val directory = File(context.cacheDir, "share").apply { mkdirs(); listFiles()?.forEach { it.delete() } }
    val stamp = SimpleDateFormat("yyyy-MM-dd HH.mm.ss", Locale.US).format(Date(shot.date))
    val file = File(directory, "Kaona $stamp." + if (png) "png" else "jpg")
    file.outputStream().use {
        bitmap.compress(if (png) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG, (quality * 100).toInt(), it)
    }
    bitmap.recycle()
    progress(0.9f)
    if (!png && !removeAll) {
        // The camera's notes carried over, the place left out unless kept.
        val source = context.contentResolver.openInputStream(shot.uri)?.use { ExifInterface(it) }
        if (source != null) {
            val out = ExifInterface(file)
            for (tag in SHARED_TAGS) source.getAttribute(tag)?.let { out.setAttribute(tag, it) }
            if (!removeLocation) for (tag in GPS_TAGS) source.getAttribute(tag)?.let { out.setAttribute(tag, it) }
            out.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
            out.saveAttributes()
        }
    }
    progress(1f)
    file
} catch (e: Exception) {
    Diagnostics.log("share: ${e.message}")
    null
}

private fun send(context: Context, file: File, png: Boolean) {
    val uri = FileProvider.getUriForFile(context, context.packageName + ".files", file)
    val intent = Intent(Intent.ACTION_SEND).apply {
        type = if (png) "image/png" else "image/jpeg"
        putExtra(Intent.EXTRA_STREAM, uri)
        addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
    }
    context.startActivity(Intent.createChooser(intent, L.t("Share")).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
}

private val SHARED_TAGS = listOf(
    ExifInterface.TAG_DATETIME, ExifInterface.TAG_DATETIME_ORIGINAL, ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
    ExifInterface.TAG_MAKE, ExifInterface.TAG_MODEL, ExifInterface.TAG_LENS_MODEL, ExifInterface.TAG_EXPOSURE_TIME,
    ExifInterface.TAG_F_NUMBER, ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY, ExifInterface.TAG_FOCAL_LENGTH,
    ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, ExifInterface.TAG_EXPOSURE_BIAS_VALUE, ExifInterface.TAG_SOFTWARE,
)
private val GPS_TAGS = listOf(
    ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF, ExifInterface.TAG_GPS_LONGITUDE,
    ExifInterface.TAG_GPS_LONGITUDE_REF, ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF,
)
