package com.lucasmoreau.kaona.ui

import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.L

/**
 * Video's controls: resolution, frame rate, speed - normal or a time-lapse that
 * keeps one frame in N - and stabilisation. The look is recorded with the
 * picture, as on the iPhone.
 */
@Composable
fun VideoControls(model: CameraViewModel) {
    val locked = model.camera.isRecording
    Column(
        Modifier.fillMaxWidth().padding(horizontal = 18.dp, vertical = 8.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            for ((value, label) in listOf("HD" to "HD", "FHD" to "1080p", "UHD" to "4K")) {
                ToggleChip(label, model.videoQuality == value, enabled = !locked) { model.changeVideoQuality(value) }
            }
            for (fps in listOf(24, 30, 60)) {
                ToggleChip("$fps", model.videoFps == fps, enabled = !locked) { model.changeVideoFps(fps) }
            }
            ToggleChip(L.t("STAB"), model.stabilisation, enabled = !locked) { model.toggleStabilisation() }
        }
        Row(horizontalArrangement = Arrangement.spacedBy(6.dp), verticalAlignment = Alignment.CenterVertically) {
            ToggleChip(L.t("Normal"), model.lapse <= 1, enabled = !locked) { model.changeLapse(1) }
            for (factor in listOf(15, 30, 60, 150)) {
                ToggleChip("×$factor", model.lapse == factor, enabled = !locked) { model.changeLapse(factor) }
            }
        }
        val summary = if (model.lapse > 1) {
            L.f("Time-lapse · 1 min → %@", clip(60.0 / model.lapse))
        } else {
            L.t("The look is recorded with the picture.")
        }
        Text(summary, fontSize = 11.sp, color = Kaona.Faint)
    }
}

private fun clip(seconds: Double): String =
    if (seconds >= 1) "${seconds.toInt()} s" else String.format(java.util.Locale.US, "%.1f s", seconds)
