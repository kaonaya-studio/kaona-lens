package com.lucasmoreau.kaona.ui

import androidx.compose.ui.Alignment
import androidx.compose.foundation.layout.fillMaxSize
import android.content.Context
import android.location.Geocoder
import android.net.Uri
import android.provider.OpenableColumns
import android.text.format.Formatter
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.exifinterface.media.ExifInterface
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.photos.Shot
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.osmdroid.util.GeoPoint
import org.osmdroid.views.MapView
import org.osmdroid.views.overlay.Marker
import java.text.DateFormat
import java.util.Date
import kotlin.math.roundToInt

private class Details(
    val rows: List<Pair<String, List<Pair<String, String>>>>,
    val place: String?,
)

/** A photograph's information, as the iPhone's info panel lays it out. */
@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun InfoSheet(model: CameraViewModel, shot: Shot, onClose: () -> Unit, onMap: () -> Unit) {
    val context = LocalContext.current
    var details by remember(shot.id) { mutableStateOf<Details?>(null) }
    LaunchedEffect(shot.id) { details = withContext(Dispatchers.IO) { read(context, model, shot) } }
    val locale = L.locale
    ModalBottomSheet(onDismissRequest = onClose, containerColor = Color(0xFF1C1C1E)) {
        Column(Modifier.fillMaxWidth().verticalScroll(rememberScrollState()).padding(horizontal = 20.dp).padding(bottom = 30.dp)) {
            Text(DateFormat.getDateTimeInstance(DateFormat.FULL, DateFormat.SHORT, locale).format(Date(shot.date)),
                color = Color.White, fontSize = 17.sp, fontWeight = FontWeight.SemiBold)
            details?.place?.let { Text(it, color = Color.White.copy(alpha = 0.7f), fontSize = 14.sp, modifier = Modifier.padding(top = 2.dp)) }
            if (shot.hasLocation) {
                Box(Modifier.padding(top = 12.dp).fillMaxWidth().height(170.dp).clip(RoundedCornerShape(12.dp)).clickable(onClick = onMap)) {
                    MiniMap(shot.latitude!!, shot.longitude!!)
                }
                Row(Modifier.padding(top = 6.dp)) {
                    MonoText(String.format(java.util.Locale.US, "%.5f, %.5f", shot.latitude, shot.longitude), size = 11.sp,
                        color = Color.White.copy(alpha = 0.6f), weight = FontWeight.Normal, modifier = Modifier.weight(1f))
                    Text(L.t("Map"), color = Kaona.Yellow, fontSize = 13.sp, modifier = Modifier.clickable(onClick = onMap))
                    // The phone's own maps, as the iPhone's panel offers Apple's.
                    Text(L.t("Maps"), color = Kaona.Yellow, fontSize = 13.sp,
                        modifier = Modifier.padding(start = 16.dp).clickable {
                            val point = "${shot.latitude},${shot.longitude}"
                            runCatching {
                                context.startActivity(android.content.Intent(android.content.Intent.ACTION_VIEW,
                                    Uri.parse("geo:$point?q=$point")))
                            }
                        })
                }
            }
            details?.rows?.forEach { (title, rows) ->
                if (rows.isEmpty()) return@forEach
                Text(title.uppercase(), color = Kaona.Faint, fontSize = 12.sp, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(top = 18.dp, bottom = 6.dp))
                Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(10.dp)).background(Color.White.copy(alpha = 0.06f))) {
                    rows.forEach { (label, value) ->
                        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 10.dp)) {
                            Text(label, color = Color.White, fontSize = 14.sp, modifier = Modifier.weight(1f))
                            Text(value, color = Color.White.copy(alpha = 0.6f), fontSize = 14.sp)
                        }
                    }
                }
            }
        }
    }
}

@Composable
fun MiniMap(latitude: Double, longitude: Double) {
    Box(Modifier.fillMaxWidth().height(170.dp)) {
    AndroidView(factory = { context ->
        MapView(context).apply {
            setMultiTouchControls(false)
            isClickable = false
            setOnTouchListener { _, _ -> false }
            zoomController.setVisibility(org.osmdroid.views.CustomZoomButtonsController.Visibility.NEVER)
            overlayManager.tilesOverlay.setColorFilter(org.osmdroid.views.overlay.TilesOverlay.INVERT_COLORS)
            controller.setZoom(15.0)
            controller.setCenter(GeoPoint(latitude, longitude))
            overlays.add(Marker(this).apply {
                position = GeoPoint(latitude, longitude)
                setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_BOTTOM)
            })
        }
    }, modifier = Modifier.fillMaxSize())
        Text("© OpenStreetMap contributors", color = Color.White.copy(alpha = 0.7f), fontSize = 9.sp,
            modifier = Modifier.align(Alignment.BottomEnd).padding(4.dp)
                .background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(4.dp)).padding(4.dp, 1.dp))
    }
}

private fun read(context: Context, model: CameraViewModel, shot: Shot): Details {
    val exif = runCatching { context.contentResolver.openInputStream(shot.uri)?.use { ExifInterface(it) } }.getOrNull()
    val photo = mutableListOf<Pair<String, String>>()
    val exposure = mutableListOf<Pair<String, String>>()
    val video = mutableListOf<Pair<String, String>>()
    if (shot.video != null) {
        video += L.t("Kind") to L.t(shot.video.kind)
        video += L.t("Duration") to clipLength(shot.video.duration)
        // What the file itself says: its rate, its codec, its bit rate.
        runCatching {
            val extractor = android.media.MediaExtractor()
            try {
                extractor.setDataSource(context, shot.uri, null)
                val format = (0 until extractor.trackCount).map { extractor.getTrackFormat(it) }
                    .firstOrNull { it.getString(android.media.MediaFormat.KEY_MIME)?.startsWith("video/") == true }
                if (format != null) {
                    if (format.containsKey(android.media.MediaFormat.KEY_FRAME_RATE)) {
                        val rate = runCatching { format.getInteger(android.media.MediaFormat.KEY_FRAME_RATE).toFloat() }
                            .getOrElse { format.getFloat(android.media.MediaFormat.KEY_FRAME_RATE) }
                        video += L.t("Frame rate") to String.format(java.util.Locale.US, "%.0f fps", rate)
                    }
                    when (format.getString(android.media.MediaFormat.KEY_MIME)) {
                        "video/hevc" -> "HEVC"
                        "video/avc" -> "H.264"
                        "video/av01" -> "AV1"
                        else -> null
                    }?.let { video += L.t("Codec") to it }
                }
            } finally {
                extractor.release()
            }
            val retriever = android.media.MediaMetadataRetriever()
            try {
                retriever.setDataSource(context, shot.uri)
                retriever.extractMetadata(android.media.MediaMetadataRetriever.METADATA_KEY_BITRATE)?.toLongOrNull()?.let {
                    video += L.t("Bit rate") to String.format(java.util.Locale.US, "%.1f Mb/s", it / 1e6)
                }
            } finally {
                retriever.release()
            }
        }
    }
    if (exif != null && shot.video == null) {
        val camera = listOfNotNull(exif.getAttribute(ExifInterface.TAG_MAKE), exif.getAttribute(ExifInterface.TAG_MODEL))
            .joinToString(" ").trim()
        if (camera.isNotEmpty()) photo += L.t("Camera") to camera
        exif.getAttribute(ExifInterface.TAG_LENS_MODEL)?.let { photo += L.t("Lens") to it }
        val w = exif.getAttributeInt(ExifInterface.TAG_IMAGE_WIDTH, 0)
        val h = exif.getAttributeInt(ExifInterface.TAG_IMAGE_LENGTH, 0)
        if (w > 0 && h > 0) photo += L.t("Size") to String.format(java.util.Locale.US, "%d × %d · %.1f MP", w, h, w * h / 1e6)
        exif.getAttributeDouble(ExifInterface.TAG_EXPOSURE_TIME, 0.0).takeIf { it > 0 }?.let { t ->
            exposure += L.t("Shutter") to if (t >= 0.4) String.format(java.util.Locale.US, "%.1f s", t) else "1/${(1 / t).roundToInt()} s"
        }
        exif.getAttributeDouble(ExifInterface.TAG_F_NUMBER, 0.0).takeIf { it > 0 }?.let {
            exposure += L.t("Aperture") to String.format(java.util.Locale.US, "ƒ/%.1f", it)
        }
        exif.getAttribute(ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY)?.let { exposure += "ISO" to it }
        exif.getAttributeDouble(ExifInterface.TAG_FOCAL_LENGTH, 0.0).takeIf { it > 0 }?.let { f ->
            val eq = exif.getAttributeInt(ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, 0)
            exposure += L.t("Focal length") to String.format(java.util.Locale.US, "%.1f mm", f) +
                (if (eq > 0) " (" + L.f("%lld mm equivalent", eq) + ")" else "")
        }
        exif.getAttributeDouble(ExifInterface.TAG_EXPOSURE_BIAS_VALUE, 0.0).takeIf { kotlin.math.abs(it) > 0.01 }?.let {
            exposure += L.t("Compensation") to String.format(java.util.Locale.US, "%+.1f EV", it)
        }
    }
    val files = mutableListOf<Pair<String, String>>()
    var total = 0L
    for (uri in listOfNotNull(shot.uri, shot.neutralUri)) {
        val (name, size) = fileInfo(context, uri)
        total += size
        files += name to if (size > 0) Formatter.formatShortFileSize(context, size) else "—"
    }
    if (files.size > 1) files += L.t("Total") to Formatter.formatShortFileSize(context, total)
    val made = shot.recipe?.let { listOf(L.t("Look") to summary(model, it)) }.orEmpty()

    val place = if (shot.hasLocation) runCatching {
        @Suppress("DEPRECATION")
        Geocoder(context).getFromLocation(shot.latitude!!, shot.longitude!!, 1)?.firstOrNull()?.let { a ->
            listOfNotNull(a.featureName, a.locality, a.countryName).distinct().joinToString(", ")
        }
    }.getOrNull() else null

    return Details(
        rows = listOf(L.t("Photo") to photo, L.t("Video") to video, L.t("Exposure") to exposure,
            L.t("Files") to files, L.t("Made with") to made),
        place = place,
    )
}

private fun fileInfo(context: Context, uri: Uri): Pair<String, Long> = runCatching {
    context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME, OpenableColumns.SIZE), null, null, null)?.use { c ->
        if (c.moveToFirst()) (c.getString(0) ?: "—") to c.getLong(1) else null
    }
}.getOrNull() ?: ("—" to 0L)
