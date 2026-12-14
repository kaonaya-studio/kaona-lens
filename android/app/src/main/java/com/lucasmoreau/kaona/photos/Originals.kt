package com.lucasmoreau.kaona.photos

import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.render.AspectRatio
import com.lucasmoreau.kaona.render.LookRepository
import com.lucasmoreau.kaona.render.RenderSettings

/** Where a photograph is re-developed from, and how large that is. */
class Original(val bitmap: Bitmap, val fullSize: Boolean)

/**
 * Opens what a shot is rebuilt from, in the iPhone's order: the neutral kept
 * in the library at full size when there is one, otherwise the small neutral
 * kept beside the gallery - and the editor says which.
 */
object Originals {
    fun open(context: Context, shot: Shot, maxEdge: Int = 0): Original? {
        shot.neutralUri?.let { uri ->
            decode(context, uri, maxEdge)?.let { return Original(it, fullSize = true) }
        }
        val file = ShotStore.neutralFile(shot.id)
        if (file.exists()) {
            BitmapFactory.decodeFile(file.absolutePath, BitmapFactory.Options().apply {
                inPreferredConfig = Bitmap.Config.ARGB_8888
            })?.let { return Original(it, fullSize = false) }
        }
        // Nothing kept: the photograph itself, look and all, is all there is.
        return decode(context, shot.uri, maxEdge)?.let { Original(it, fullSize = false) }
    }

    /** Decoded upright (EXIF orientation applied), in software memory so the GPU can take it. */
    fun decode(context: Context, uri: Uri, maxEdge: Int = 0): Bitmap? = try {
        val source = ImageDecoder.createSource(context.contentResolver, uri)
        ImageDecoder.decodeBitmap(source) { decoder, info, _ ->
            decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            decoder.setTargetColorSpace(android.graphics.ColorSpace.get(android.graphics.ColorSpace.Named.SRGB))
            val long = maxOf(info.size.width, info.size.height)
            if (maxEdge in 1 until long) {
                val scale = maxEdge.toFloat() / long
                decoder.setTargetSize((info.size.width * scale).toInt().coerceAtLeast(1),
                    (info.size.height * scale).toInt().coerceAtLeast(1))
            }
        }
    } catch (e: Exception) {
        Diagnostics.log("originals: cannot decode $uri - ${e.message}")
        null
    }

    /** A shot's own settings as a render, its framing already applied. */
    fun settingsFor(recipe: ShotRecipe?): RenderSettings {
        val r = recipe ?: ShotRecipe(lookId = "", intensity = 0f)
        return RenderSettings(
            look = LookRepository.find(r.lookId),
            intensity = r.intensity,
            grain = r.grain,
            halation = r.halation,
            blackPoint = r.blackPoint,
            temperature = r.temperature,
            tint = r.tint,
            vignette = r.vignette,
            lensCharacter = r.lens,
            aspect = AspectRatio.from(r.aspect),
            cropsToAspect = false,
        ).takingDetail()
    }

    val previewEdge: Int get() = Prefs.previewEdge
}
