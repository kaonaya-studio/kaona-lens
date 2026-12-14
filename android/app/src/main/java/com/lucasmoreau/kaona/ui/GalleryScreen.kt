package com.lucasmoreau.kaona.ui

import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.navigationBarsPadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.statusBarsPadding
import androidx.compose.foundation.lazy.grid.GridCells
import androidx.compose.foundation.lazy.grid.LazyVerticalGrid
import androidx.compose.foundation.lazy.grid.items
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.CheckCircle
import androidx.compose.material.icons.filled.FileDownload
import androidx.compose.material.icons.filled.Map
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Tune
import androidx.compose.material.icons.outlined.Circle
import androidx.compose.material.icons.outlined.Lock
import androidx.compose.material.icons.outlined.PhotoLibrary
import androidx.compose.material3.Icon
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.photos.Shot
import com.lucasmoreau.kaona.store.Store

/**
 * The session's photographs and clips, newest first - this app's own frames,
 * not the whole library. Select several to give them one look together.
 */
@Composable
fun GalleryScreen(
    model: CameraViewModel,
    onClose: () -> Unit,
    onOpen: (Shot) -> Unit,
    onMap: () -> Unit,
    onImport: (android.net.Uri) -> Unit,
    onPresets: () -> Unit,
    onPro: () -> Unit,
) {
    var selecting by remember { mutableStateOf(false) }
    var selection by remember { mutableStateOf(setOf<String>()) }
    var batch by remember { mutableStateOf(false) }
    val picker = rememberLauncherForActivityResult(ActivityResultContracts.PickVisualMedia()) { uri ->
        if (uri != null) onImport(uri)
    }
    LaunchedEffect(Unit) { model.refreshShots() }
    val shots = model.shots

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding().navigationBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 14.dp, vertical = 8.dp), verticalAlignment = Alignment.CenterVertically) {
            ToolIcon(Icons.Filled.FileDownload, L.t("Import")) {
                picker.launch(PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly))
            }
            ToolIcon(Icons.Filled.Map, L.t("Map"), enabled = shots.any { it.hasLocation }, onClick = onMap)
            Spacer(Modifier.weight(1f))
            ToolText(L.t("Done"), onClose)
            ToolText(if (selecting) L.t("Cancel") else L.t("Select")) {
                selecting = !selecting
                selection = emptySet()
            }
            ToolIcon(Icons.Filled.Tune, L.t("Presets & LUTs"), onClick = onPresets)
        }
        if (shots.isNotEmpty()) {
            Text(galleryTitle(shots), fontSize = 12.sp, fontWeight = FontWeight.Medium, color = Color.White.copy(alpha = 0.5f),
                modifier = Modifier.padding(horizontal = 10.dp, vertical = 2.dp))
        }
        Box(Modifier.weight(1f)) {
            if (shots.isEmpty()) {
                Column(Modifier.align(Alignment.Center).padding(40.dp), horizontalAlignment = Alignment.CenterHorizontally) {
                    Icon(Icons.Outlined.PhotoLibrary, contentDescription = null, tint = Color.White.copy(alpha = 0.3f),
                        modifier = Modifier.size(44.dp))
                    Text(L.t("Nothing yet. Photographs you take appear here."), color = Color.White.copy(alpha = 0.6f),
                        textAlign = TextAlign.Center, modifier = Modifier.padding(top = 10.dp))
                }
            }
            LazyVerticalGrid(
                columns = GridCells.Adaptive(100.dp),
                contentPadding = PaddingValues(3.dp),
                horizontalArrangement = Arrangement.spacedBy(3.dp),
                verticalArrangement = Arrangement.spacedBy(3.dp),
            ) {
                items(shots, key = { it.id }) { shot ->
                    Tile(model, shot, selecting, shot.id in selection) {
                        if (selecting) {
                            if (shot.isVideo) return@Tile
                            selection = if (shot.id in selection) selection - shot.id else selection + shot.id
                        } else onOpen(shot)
                    }
                }
            }
        }
        if (selecting) {
            Row(Modifier.fillMaxWidth().background(Color(0xFF1C1C1E)).padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(if (selection.isEmpty()) L.t("Choose photos") else L.f("%lld selected", selection.size),
                    color = Color.White, fontSize = 15.sp)
                Spacer(Modifier.weight(1f))
                Row(
                    Modifier.alpha(if (selection.isEmpty()) 0.4f else 1f).clickable(enabled = selection.isNotEmpty()) {
                        if (Store.isPro.value) batch = true else onPro()
                    },
                    verticalAlignment = Alignment.CenterVertically,
                ) {
                    if (!Store.isPro.value) Icon(Icons.Outlined.Lock, null, tint = Kaona.Yellow, modifier = Modifier.size(14.dp))
                    Text(" " + L.t("Apply look"), color = Kaona.Yellow, fontWeight = FontWeight.SemiBold, fontSize = 15.sp)
                }
            }
        }
        // The kit's ring of graduations (s4·a5), one more lit per photograph,
        // then the check drawn in its place (s3·c2).
        val progress = model.batchProgress
        val finished = model.batchFinished
        if (progress != null) {
            val (done, total) = progress
            Row(Modifier.fillMaxWidth().background(Color(0xFF1C1C1E)).padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                KaonaRing(done.toFloat() / total.coerceAtLeast(1), Kaona.Yellow)
                Text("  $done/$total", color = Color.White)
            }
        } else if (finished != null && finished > 0) {
            Row(Modifier.fillMaxWidth().background(Color(0xFF1C1C1E)).padding(16.dp), verticalAlignment = Alignment.CenterVertically) {
                KaonaCheck(Kaona.Yellow)
                Text("  " + if (finished == 1) L.f("%lld photo saved", finished) else L.f("%lld photos saved", finished),
                    color = Color.White, fontSize = 15.sp)
            }
        }
    }
    if (batch) {
        BatchLookSheet(model, selection.size, onCancel = { batch = false }) { lookId, intensity ->
            batch = false
            model.applyLook(lookId, intensity, shots.filter { it.id in selection })
            selecting = false
            selection = emptySet()
        }
    }
}

private fun galleryTitle(shots: List<Shot>): String {
    val clips = shots.count { it.isVideo }
    val photos = shots.size - clips
    return buildList {
        if (photos > 0) add(if (photos == 1) L.f("%lld photo", photos) else L.f("%lld photos", photos))
        if (clips > 0) add(if (clips == 1) L.f("%lld video", clips) else L.f("%lld videos", clips))
    }.joinToString(" · ")
}

@Composable
private fun Tile(model: CameraViewModel, shot: Shot, selecting: Boolean, selected: Boolean, onClick: () -> Unit) {
    var image by remember(shot.id) { mutableStateOf(model.thumbnails[shot.id]) }
    LaunchedEffect(shot.id) { if (image == null) image = model.loadThumbnail(shot) }
    Box(
        Modifier.height(120.dp).fillMaxWidth().background(Color.White.copy(alpha = 0.08f))
            .alpha(if (selecting && shot.isVideo) 0.35f else 1f)
            .clickable(onClick = onClick),
    ) {
        image?.let { Image(it, contentDescription = null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()) }
        shot.video?.let { video ->
            Row(
                Modifier.align(Alignment.BottomStart).padding(5.dp).clip(RoundedCornerShape(50))
                    .background(Color.Black.copy(alpha = 0.55f)).padding(horizontal = 6.dp, vertical = 2.dp),
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Icon(Icons.Filled.PlayArrow, null, tint = Color.White, modifier = Modifier.size(11.dp))
                Text(clipLength(video.duration), color = Color.White, fontSize = 10.sp, fontWeight = FontWeight.Bold)
            }
        }
        if (selecting && !shot.isVideo) {
            Icon(if (selected) Icons.Filled.CheckCircle else Icons.Outlined.Circle, contentDescription = null,
                tint = if (selected) Kaona.Yellow else Color.White,
                modifier = Modifier.align(Alignment.TopEnd).padding(6.dp).size(22.dp))
        }
    }
}

fun clipLength(seconds: Double): String {
    val total = seconds.toInt()
    return String.format(java.util.Locale.US, "%d:%02d", total / 60, total % 60)
}

@Composable
fun ToolIcon(icon: androidx.compose.ui.graphics.vector.ImageVector, description: String, enabled: Boolean = true, onClick: () -> Unit) {
    Box(
        Modifier.size(40.dp).clip(RoundedCornerShape(50)).alpha(if (enabled) 1f else 0.35f)
            .clickable(enabled = enabled, onClick = onClick),
        contentAlignment = Alignment.Center,
    ) {
        Icon(icon, contentDescription = description, tint = Color.White, modifier = Modifier.size(22.dp))
    }
}

@Composable
fun ToolText(text: String, onClick: () -> Unit) {
    Text(text, color = Color.White, fontSize = 15.sp,
        modifier = Modifier.clip(RoundedCornerShape(50)).clickable(onClick = onClick).padding(horizontal = 10.dp, vertical = 8.dp))
}
