package com.lucasmoreau.kaona.render

import android.graphics.Bitmap
import android.graphics.Rect
import android.opengl.GLES30
import android.opengl.GLUtils
import android.os.Handler
import android.os.HandlerThread
import kotlinx.coroutines.suspendCancellableCoroutine
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.coroutines.resume
import kotlin.coroutines.resumeWithException
import kotlin.math.abs

/**
 * The darkroom: photographs rendered through the full pipeline, off screen, at
 * full size - the same passes as the viewfinder, so the file is what the
 * viewfinder showed. Its own thread and context: a still never waits for the
 * preview, nor the preview for a still.
 */
class StillRenderer {
    private val thread = HandlerThread("KaonaStill").apply { start() }
    private val handler = Handler(thread.looper)
    private var egl: EglCore? = null
    private var pipeline: GlPipeline? = null
    private var maxSize = 4096

    /**
     * Where the output comes from in the source, for the editor's framing: an
     * output of [width] x [height] whose normalised coordinates [texMatrix]
     * takes to the source's - both with y from the top, as bitmaps have it.
     * Sampled with the source's edges extended, as Core Image's
     * `clampedToExtent`, so a straightened frame never shows a corner.
     */
    class Frame(val width: Int, val height: Int, val texMatrix: FloatArray)

    /** Sources the editor renders again and again, kept on the GPU: uploaded once, not per slider tick. */
    private class Kept(val source: Bitmap, val generation: Int, val texture: Int, val scale: Float)
    private val kept = ArrayList<Kept>()

    /**
     * [source] through [settings]; cropped to the settings' framing when they
     * ask for it, as the iPhone crops last - or taken through [frame] when one
     * is given. [keep] holds the source's texture for the next render of the
     * same bitmap, until [forget].
     */
    suspend fun render(source: Bitmap, settings: RenderSettings, frame: Frame? = null, keep: Boolean = false): Bitmap =
        suspendCancellableCoroutine { continuation ->
            handler.post {
                try {
                    continuation.resume(renderNow(source, settings, frame, keep))
                } catch (e: Throwable) {
                    continuation.resumeWithException(e)
                }
            }
        }

    /** Lets go of every kept source texture. */
    fun forget() {
        handler.post {
            if (egl == null) return@post
            egl!!.makeCurrent()
            for (k in kept) GLES30.glDeleteTextures(1, intArrayOf(k.texture), 0)
            kept.clear()
            pipeline?.trim()
        }
    }

    /** The source as a texture, kept from before or uploaded now, and its scale - below 1 when it had to be shrunk. */
    private fun texture(source: Bitmap, keep: Boolean, mipmaps: Boolean): Pair<Int, Float> {
        kept.firstOrNull { it.source === source && it.generation == source.generationId }?.let {
            return it.texture to it.scale
        }
        val bitmap = if (source.width > maxSize || source.height > maxSize) {
            val scale = maxSize.toFloat() / maxOf(source.width, source.height)
            Bitmap.createScaledBitmap(source, (source.width * scale).toInt(), (source.height * scale).toInt(), true)
        } else source
        val scale = bitmap.width.toFloat() / source.width
        val names = IntArray(1)
        GLES30.glGenTextures(1, names, 0)
        val input = names[0]
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, input)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER,
            if (mipmaps) GLES30.GL_LINEAR_MIPMAP_LINEAR else GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        GLUtils.texImage2D(GLES30.GL_TEXTURE_2D, 0, bitmap, 0)
        if (mipmaps) GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
        if (bitmap !== source) bitmap.recycle()
        if (keep) {
            // Two at most: the edit, and the original it is compared with.
            while (kept.size >= 2) {
                GLES30.glDeleteTextures(1, intArrayOf(kept.removeAt(0).texture), 0)
            }
            kept.add(Kept(source, source.generationId, input, scale))
        }
        return input to scale
    }

    private fun renderNow(source: Bitmap, settings: RenderSettings, frame: Frame?, keep: Boolean): Bitmap {
        if (egl == null) {
            egl = EglCore()
            pipeline = GlPipeline()
            maxSize = GlCaps.maxTextureSize()
        }
        egl!!.makeCurrent()
        // Mipmapped when the output may be much smaller than the source - a
        // preview of a full-size photograph - so it is not drawn from one
        // sample in four.
        val (input, scale) = texture(source, keep, mipmaps = frame != null)
        val width = frame?.width ?: (source.width * scale).toInt()
        val height = frame?.height ?: (source.height * scale).toInt()

        val output = GlTarget(width, height, halfFloat = false)
        pipeline!!.render(GlPipeline.Input(input, external = false, texMatrix = frame?.texMatrix ?: GlPipeline.IDENTITY),
            settings, width, height, output.framebuffer)

        // Row 0 of the bitmap went in at t = 0 and comes back first from
        // glReadPixels: the two bottom-up conventions cancel, so bitmap
        // coordinates read straight through.
        val crop = if (settings.cropsToAspect && frame == null) cropRect(width, height, settings.aspect) else Rect(0, 0, width, height)
        val pixels = ByteBuffer.allocateDirect(crop.width() * crop.height() * 4).order(ByteOrder.nativeOrder())
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, output.framebuffer)
        GLES30.glPixelStorei(GLES30.GL_PACK_ALIGNMENT, 1)
        GLES30.glReadPixels(crop.left, crop.top, crop.width(), crop.height(),
            GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, pixels)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        output.release()
        if (kept.none { it.texture == input }) GLES30.glDeleteTextures(1, intArrayOf(input), 0)
        // A full-size still holds a dozen megapixels in every intermediate; give
        // them back rather than keep them for the next look card.
        if (width.toLong() * height > 4_000_000L) pipeline!!.trim()

        val result = Bitmap.createBitmap(crop.width(), crop.height(), Bitmap.Config.ARGB_8888)
        pixels.rewind()
        result.copyPixelsFromBuffer(pixels)
        return result
    }

    fun release() {
        handler.post {
            for (k in kept) GLES30.glDeleteTextures(1, intArrayOf(k.texture), 0)
            kept.clear()
            pipeline?.release()
            egl?.release()
            pipeline = null
            egl = null
        }
        thread.quitSafely()
    }

    companion object {
        /**
         * The centre crop to a framing, from the iPhone's `cropToAspect`: the
         * ratio is for a frame held upright, and turned for one taken on its side.
         */
        fun cropRect(width: Int, height: Int, aspect: AspectRatio): Rect {
            var target = aspect.widthOverHeight
            if (width > height && target < 1f) target = 1f / target
            val current = width.toFloat() / height
            if (abs(current - target) < 0.001f) return Rect(0, 0, width, height)
            return if (current > target) {
                val w = (height * target).toInt().coerceIn(1, width)
                val x = (width - w) / 2
                Rect(x, 0, x + w, height)
            } else {
                val h = (width / target).toInt().coerceIn(1, height)
                val y = (height - h) / 2
                Rect(0, y, width, y + h)
            }
        }
    }
}
