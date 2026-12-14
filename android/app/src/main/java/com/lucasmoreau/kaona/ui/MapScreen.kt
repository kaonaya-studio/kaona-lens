package com.lucasmoreau.kaona.ui

import androidx.compose.ui.draw.clipToBounds
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.ColorMatrix
import android.graphics.ColorMatrixColorFilter
import android.graphics.Paint
import android.graphics.Path
import android.graphics.RectF
import android.graphics.drawable.BitmapDrawable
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
import androidx.compose.material3.Text
import androidx.compose.runtime.Composable
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asAndroidBitmap
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.compose.ui.viewinterop.AndroidView
import androidx.compose.ui.window.Dialog
import com.lucasmoreau.kaona.CameraViewModel
import com.lucasmoreau.kaona.app.L
import com.lucasmoreau.kaona.photos.Shot
import kotlinx.coroutines.launch
import org.osmdroid.events.MapListener
import org.osmdroid.events.ScrollEvent
import org.osmdroid.events.ZoomEvent
import org.osmdroid.util.BoundingBox
import org.osmdroid.util.GeoPoint
import org.osmdroid.views.CustomZoomButtonsController
import org.osmdroid.views.MapView
import org.osmdroid.views.overlay.Marker

/**
 * Every photograph that knows where it was taken, on one map - thumbnails
 * rather than pins, gathered into one with a count wherever they would
 * overlap. Touching a photograph opens it; touching a group zooms in, or lays
 * its photographs out when they were all taken on the same spot.
 */
@Composable
fun MapScreen(model: CameraViewModel, focus: Shot?, onClose: () -> Unit, onOpen: (Shot) -> Unit) {
    val context = LocalContext.current
    val placed = model.shots.filter { it.hasLocation && !it.isVideo }
    var group by remember { mutableStateOf<List<Shot>?>(null) }
    val scope = rememberCoroutineScope()
    val images = remember { HashMap<String, Bitmap>() }
    var mapView by remember { mutableStateOf<MapView?>(null) }

    LaunchedEffect(placed.map { it.id }) {
        for (shot in placed) {
            model.loadThumbnail(shot)?.let { images[shot.id] = it.asAndroidBitmap() }
        }
        mapView?.let { cluster(context, it, placed, images, onOpen) { members -> group = members } }
    }

    Column(Modifier.fillMaxSize().background(Color.Black).statusBarsPadding()) {
        Row(Modifier.fillMaxWidth().padding(horizontal = 12.dp, vertical = 6.dp), verticalAlignment = Alignment.CenterVertically) {
            Spacer(Modifier.size(60.dp))
            Spacer(Modifier.weight(1f))
            Column(horizontalAlignment = Alignment.CenterHorizontally) {
                Text(L.t("Map"), color = Color.White, fontWeight = FontWeight.SemiBold, fontSize = 16.sp)
                if (placed.isNotEmpty()) Text(if (placed.size == 1) L.f("%lld photo", 1) else L.f("%lld photos", placed.size),
                    color = Color.White.copy(alpha = 0.55f), fontSize = 11.sp)
            }
            Spacer(Modifier.weight(1f))
            ToolText(L.t("Done"), onClose)
        }
        // Clipped: osmdroid draws whole tiles past its edges, over the title above.
        Box(Modifier.weight(1f).navigationBarsPadding().clipToBounds()) {
            AndroidView(factory = { ctx ->
                MapView(ctx).apply {
                    setMultiTouchControls(true)
                    zoomController.setVisibility(CustomZoomButtonsController.Visibility.NEVER)
                    overlayManager.tilesOverlay.setColorFilter(darkTiles())
                    minZoomLevel = 2.0
                    maxZoomLevel = 19.0
                    addMapListener(object : MapListener {
                        override fun onScroll(event: ScrollEvent?): Boolean { schedule(this@apply); return false }
                        override fun onZoom(event: ZoomEvent?): Boolean { schedule(this@apply); return false }
                        private fun schedule(map: MapView) {
                            map.removeCallbacks(reclusterTask(map))
                            map.postDelayed(reclusterTask(map), 150)
                        }
                        private var task: Runnable? = null
                        private fun reclusterTask(map: MapView): Runnable = task ?: Runnable {
                            cluster(context, map, placed, images, onOpen) { members -> group = members }
                        }.also { task = it }
                    })
                    post {
                        if (focus?.hasLocation == true) {
                            controller.setZoom(15.0)
                            controller.setCenter(GeoPoint(focus.latitude!!, focus.longitude!!))
                        } else if (placed.isNotEmpty()) {
                            val box = BoundingBox.fromGeoPoints(placed.map { GeoPoint(it.latitude!!, it.longitude!!) })
                            if (placed.size == 1 || box.latitudeSpan < 0.002) {
                                controller.setZoom(15.0)
                                controller.setCenter(box.centerWithDateLine)
                            } else {
                                zoomToBoundingBox(box.increaseByScale(1.4f), false)
                            }
                        }
                        cluster(context, this, placed, images, onOpen) { members -> group = members }
                    }
                    mapView = this
                }
            }, modifier = Modifier.fillMaxSize())
            // The licence's attribution, where OpenStreetMap asks for it.
            Text("© OpenStreetMap contributors", color = Color.White.copy(alpha = 0.6f), fontSize = 10.sp,
                modifier = Modifier.align(Alignment.BottomEnd).navigationBarsPadding().padding(8.dp)
                    .background(Color.Black.copy(alpha = 0.5f), RoundedCornerShape(4.dp)).padding(4.dp, 2.dp))
            if (placed.isEmpty()) {
                Text(L.t("Photos taken with Save location on, in Settings, appear here."), color = Color.White.copy(alpha = 0.7f),
                    modifier = Modifier.align(Alignment.Center).padding(40.dp))
            }
        }
    }
    DisposableEffect(Unit) { onDispose { mapView?.onDetach() } }

    group?.let { members ->
        Dialog(onDismissRequest = { group = null }) {
            Column(Modifier.fillMaxWidth().clip(RoundedCornerShape(16.dp)).background(Color(0xFF1C1C1E)).padding(12.dp)) {
                Text(L.f("%lld photos", members.size), color = Color.White, fontWeight = FontWeight.SemiBold,
                    modifier = Modifier.padding(6.dp))
                LazyVerticalGrid(GridCells.Adaptive(96.dp), Modifier.height(360.dp), contentPadding = PaddingValues(3.dp),
                    horizontalArrangement = Arrangement.spacedBy(3.dp), verticalArrangement = Arrangement.spacedBy(3.dp)) {
                    items(members, key = { it.id }) { shot ->
                        val image: ImageBitmap? = model.thumbnails[shot.id]
                        Box(Modifier.height(96.dp).background(Color.White.copy(alpha = 0.08f)).clickable {
                            group = null
                            scope.launch { onOpen(shot) }
                        }) {
                            image?.let { Image(it, null, contentScale = ContentScale.Crop, modifier = Modifier.fillMaxSize()) }
                        }
                    }
                }
            }
        }
    }
}

/** Inverted, then turned half way round the hue circle: a dark map whose water stays blue. */
private fun darkTiles(): ColorMatrixColorFilter {
    val invert = ColorMatrix(floatArrayOf(
        -1f, 0f, 0f, 0f, 255f,
        0f, -1f, 0f, 0f, 255f,
        0f, 0f, -1f, 0f, 255f,
        0f, 0f, 0f, 1f, 0f,
    ))
    val hue = ColorMatrix(floatArrayOf(
        -0.574f, 1.430f, 0.144f, 0f, 0f,
        0.426f, 0.430f, 0.144f, 0f, 0f,
        0.426f, 1.430f, -0.856f, 0f, 0f,
        0f, 0f, 0f, 1f, 0f,
    ))
    val dim = ColorMatrix().apply { setScale(0.82f, 0.82f, 0.86f, 1f) }
    invert.postConcat(hue)
    invert.postConcat(dim)
    return ColorMatrixColorFilter(invert)
}

/**
 * Rebuilds the markers for the current view: photographs closer than a
 * thumbnail on screen become one marker with a count.
 */
private fun cluster(
    context: Context,
    map: MapView,
    shots: List<Shot>,
    images: Map<String, Bitmap>,
    onOpen: (Shot) -> Unit,
    onGroup: (List<Shot>) -> Unit,
) {
    if (map.width == 0) return
    val projection = map.projection
    val radius = 56 * context.resources.displayMetrics.density
    val groups = mutableListOf<MutableList<Pair<Shot, android.graphics.Point>>>()
    for (shot in shots) {
        val point = projection.toPixels(GeoPoint(shot.latitude!!, shot.longitude!!), null)
        val near = groups.firstOrNull { g ->
            val p = g.first().second
            kotlin.math.hypot((p.x - point.x).toDouble(), (p.y - point.y).toDouble()) < radius
        }
        if (near != null) near += shot to point else groups += mutableListOf(shot to point)
    }
    map.overlays.removeAll { it is Marker }
    for (g in groups) {
        val members = g.map { it.first }
        val lead = members.first()
        val marker = Marker(map).apply {
            position = GeoPoint(lead.latitude!!, lead.longitude!!)
            setAnchor(Marker.ANCHOR_CENTER, Marker.ANCHOR_CENTER)
            icon = BitmapDrawable(context.resources, tile(context, images[lead.id], members.size))
            setOnMarkerClickListener { _, view ->
                if (members.size == 1) onOpen(lead)
                else {
                    val box = BoundingBox.fromGeoPoints(members.map { GeoPoint(it.latitude!!, it.longitude!!) })
                    if (box.latitudeSpan < 0.0003 && box.longitudeSpanWithDateLine < 0.0003 || view.zoomLevelDouble >= 18.5) {
                        onGroup(members)
                    } else {
                        view.zoomToBoundingBox(box.increaseByScale(1.6f), true)
                    }
                }
                true
            }
        }
        map.overlays.add(marker)
    }
    map.invalidate()
}

/** A rounded thumbnail with a white edge, and the count in a badge when it stands for several. */
private fun tile(context: Context, image: Bitmap?, count: Int): Bitmap {
    val density = context.resources.displayMetrics.density
    val size = (52 * density).toInt()
    val pad = (8 * density).toInt()
    val out = Bitmap.createBitmap(size + pad, size + pad, Bitmap.Config.ARGB_8888)
    val canvas = Canvas(out)
    val rect = RectF(pad / 2f, pad / 2f, pad / 2f + size, pad / 2f + size)
    val corner = 8 * density
    val paint = Paint(Paint.ANTI_ALIAS_FLAG)
    paint.color = android.graphics.Color.WHITE
    canvas.drawRoundRect(rect, corner, corner, paint)
    val inner = RectF(rect.left + 2 * density, rect.top + 2 * density, rect.right - 2 * density, rect.bottom - 2 * density)
    if (image != null) {
        canvas.save()
        canvas.clipPath(Path().apply { addRoundRect(inner, corner - 2 * density, corner - 2 * density, Path.Direction.CW) })
        val scale = maxOf(inner.width() / image.width, inner.height() / image.height)
        val w = image.width * scale
        val h = image.height * scale
        canvas.drawBitmap(image, null, RectF(inner.centerX() - w / 2, inner.centerY() - h / 2,
            inner.centerX() + w / 2, inner.centerY() + h / 2), Paint(Paint.FILTER_BITMAP_FLAG))
        canvas.restore()
    } else {
        paint.color = android.graphics.Color.DKGRAY
        canvas.drawRoundRect(inner, corner, corner, paint)
    }
    if (count > 1) {
        val badge = 11 * density
        paint.color = android.graphics.Color.WHITE
        canvas.drawCircle(rect.right - badge / 2, rect.top + badge / 2, badge, paint)
        paint.color = android.graphics.Color.BLACK
        paint.textSize = 11 * density
        paint.textAlign = Paint.Align.CENTER
        paint.isFakeBoldText = true
        canvas.drawText(count.toString(), rect.right - badge / 2, rect.top + badge / 2 + 4 * density, paint)
    }
    return out
}
