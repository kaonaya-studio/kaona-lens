package com.lucasmoreau.kaona.camera

import android.graphics.Bitmap
import android.graphics.Matrix
import android.graphics.SurfaceTexture
import android.opengl.EGLSurface
import android.opengl.GLES11Ext
import android.opengl.GLES30
import android.os.Handler
import android.os.HandlerThread
import android.util.Log
import android.view.Surface
import androidx.camera.core.CameraEffect
import androidx.camera.core.SurfaceOutput
import androidx.camera.core.SurfaceProcessor
import androidx.camera.core.SurfaceRequest
import androidx.core.util.Consumer
import com.lucasmoreau.kaona.render.Decorations
import com.lucasmoreau.kaona.render.EglCore
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.render.AdaptiveScale
import com.lucasmoreau.kaona.render.GlCaps
import com.lucasmoreau.kaona.render.GlPipeline
import com.lucasmoreau.kaona.render.GlProgram
import com.lucasmoreau.kaona.render.GlTarget
import com.lucasmoreau.kaona.render.Shaders
import com.lucasmoreau.kaona.render.RenderSettings
import com.lucasmoreau.kaona.render.RgbImage
import com.lucasmoreau.kaona.render.preset.AdaptiveBase
import com.lucasmoreau.kaona.render.preset.AdaptiveCorrection
import com.lucasmoreau.kaona.app.Prefs
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.util.concurrent.Executor

/** Bars for the viewfinder's histogram: 64 buckets of luminance and of each channel. */
class Histogram(val luma: FloatArray, val red: FloatArray, val green: FloatArray, val blue: FloatArray)

/**
 * The viewfinder's darkroom. CameraX hands the camera's frames to this
 * processor as an OES texture, and it renders each one through the full
 * pipeline into every output - the preview, and the video encoder while
 * recording - on one GL thread of its own.
 *
 * Settings are swapped in from the interface at any moment; the GL thread
 * picks them up at the next frame, never mid-draw.
 */
class LookSurfaceProcessor : SurfaceProcessor, SurfaceTexture.OnFrameAvailableListener {
    private val thread = HandlerThread("KaonaGL").apply { start() }
    private val handler = Handler(thread.looper)
    val executor = Executor { handler.post(it) }

    private lateinit var egl: EglCore
    private lateinit var pipeline: GlPipeline
    private var oesTexture = 0
    private var input: SurfaceTexture? = null
    private val outputs = LinkedHashMap<SurfaceOutput, EGLSurface>()
    private val texMatrix = FloatArray(16)
    private val outMatrix = FloatArray(16)
    private var frames = 0L
    private var histogramTarget: GlTarget? = null
    /** The viewfinder's adaptive base, followed smoothly as the scene changes. */
    private var liveAdaptive: AdaptiveCorrection? = null
    private var framesSinceAdaptive = 0
    private var adaptiveTarget: GlTarget? = null

    /**
     * A long exposure being built: the camera's frames summed as they arrive,
     * which is what a longer shutter does to anything that moves. Two targets,
     * read from one and written to the other, since a target cannot be both.
     */
    private class Stack(val seconds: Double, val onProgress: (Float) -> Unit, val onDone: (Bitmap?) -> Unit) {
        var sums: Array<GlTarget>? = null
        var current = 0
        var count = 0
        var started = 0L
        var lastAdded = 0L
        var fullFloat = true
    }
    private var stack: Stack? = null
    private var accumulate: GlProgram? = null

    /**
     * Called with the text of a QR code in view, from a thread of its own.
     * Read from the viewfinder's own frames, four or so a second, one at a time.
     */
    @Volatile var onCode: ((String) -> Unit)? = null

    /**
     * Called on the GL thread about once a second while set, with the scene
     * small and without its look - what the look cards show each look on.
     */
    @Volatile var onNeutralFrame: ((Bitmap) -> Unit)? = null
    /** Called once, with the next frame small and without its look, then cleared. */
    @Volatile var onNextNeutralFrame: ((Bitmap) -> Unit)? = null
    private var cardTarget: GlTarget? = null
    private var codeTarget: GlTarget? = null
    private val codeThread = java.util.concurrent.Executors.newSingleThreadExecutor()
    private val codeBusy = java.util.concurrent.atomic.AtomicBoolean(false)

    @Volatile var settings: RenderSettings = RenderSettings.NEUTRAL
    @Volatile var decorations: Decorations = Decorations.NONE
    /** Called on the GL thread about three times a second while set. */
    @Volatile var onHistogram: ((Histogram) -> Unit)? = null
    /** Every Nth frame goes to the recording: a time-lapse when above one. */
    @Volatile var recordingStride: Int = 1
    private var recordedFrames = 0L
    private var recordingOrigin = -1L

    init {
        handler.post {
            egl = EglCore()
            pipeline = GlPipeline()
            val names = IntArray(1)
            GLES30.glGenTextures(1, names, 0)
            oesTexture = names[0]
            GLES30.glBindTexture(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTexture)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
            GLES30.glTexParameteri(GLES11Ext.GL_TEXTURE_EXTERNAL_OES, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        }
    }

    /** The effect that puts this processor between the camera and its outputs. */
    fun effect(targets: Int): CameraEffect =
        object : CameraEffect(targets, executor, this,
            Consumer<Throwable> { Log.e("Kaona", "camera effect", it) }) {}

    override fun onInputSurface(request: SurfaceRequest) {
        val texture = SurfaceTexture(oesTexture)
        texture.setDefaultBufferSize(request.resolution.width, request.resolution.height)
        val surface = Surface(texture)
        texture.setOnFrameAvailableListener(this, handler)
        request.provideSurface(surface, executor) {
            texture.setOnFrameAvailableListener(null)
            surface.release()
            texture.release()
            if (input === texture) input = null
        }
        input = texture
    }

    override fun onOutputSurface(output: SurfaceOutput) {
        val surface = output.getSurface(executor) { event ->
            if (event.eventCode == SurfaceOutput.Event.EVENT_REQUEST_CLOSE) {
                outputs.remove(output)?.let { egl.releaseSurface(it) }
                output.close()
            }
        }
        outputs[output] = egl.createWindowSurface(surface)
        if (output.targets and CameraEffect.VIDEO_CAPTURE != 0) {
            recordedFrames = 0
            recordingOrigin = -1
        }
    }

    override fun onFrameAvailable(texture: SurfaceTexture) {
        if (texture !== input) return
        egl.makeCurrent()
        texture.updateTexImage()
        texture.getTransformMatrix(texMatrix)
        var current = settings
        // A preset's adaptive base, live: the frame measured every fourth frame
        // and the correction moved a quarter of the way there each time, so it
        // settles in about a second instead of flickering.
        if (current.look?.isPreset == true && Prefs.adaptivePresets) {
            framesSinceAdaptive++
            if (liveAdaptive == null || framesSinceAdaptive >= 4) {
                framesSinceAdaptive = 0
                measureBase()?.let { measured -> liveAdaptive = liveAdaptive?.moved(measured, 0.25f) ?: measured }
            }
            current = current.copy(adaptive = liveAdaptive?.scale())
        } else {
            liveAdaptive = null
        }
        val marks = decorations
        stack?.let { building ->
            outputs.keys.firstOrNull { it.targets and CameraEffect.VIDEO_CAPTURE == 0 }?.let { preview ->
                preview.updateTransformMatrix(outMatrix, texMatrix)
                addToStack(building, preview)
            }
        }
        frames++
        for ((output, surface) in outputs) {
            val video = output.targets and CameraEffect.VIDEO_CAPTURE != 0
            var timestamp = texture.timestamp
            if (video) {
                // A time-lapse keeps one frame in N and closes the gaps in time,
                // so the clip plays N times faster than it was filmed.
                val stride = recordingStride.coerceAtLeast(1)
                val index = recordedFrames++
                if (index % stride != 0L) continue
                if (stride > 1) {
                    if (recordingOrigin < 0) recordingOrigin = timestamp
                    timestamp = recordingOrigin + (timestamp - recordingOrigin) / stride
                }
            }
            egl.makeCurrent(surface)
            output.updateTransformMatrix(outMatrix, texMatrix)
            val building = stack?.takeIf { !video && it.count > 0 }
            if (building != null) {
                // The viewfinder shows the average building up - the only honest
                // preview of what is being recorded.
                val sum = building.sums!![building.current]
                pipeline.render(GlPipeline.Input(sum.texture, external = false, texMatrix = GlPipeline.IDENTITY),
                    current.copy(adaptive = averaged(building.count, current.adaptive)),
                    output.size.width, output.size.height, framebuffer = 0, decorations = marks, scope = "preview")
            } else {
                pipeline.render(GlPipeline.Input(oesTexture, external = true, texMatrix = outMatrix),
                    current, output.size.width, output.size.height, framebuffer = 0,
                    decorations = if (video) Decorations.NONE else marks,
                    scope = if (video) "video" else "preview")
            }
            egl.setPresentationTime(surface, timestamp)
            egl.swap(surface)

            if (!video && frames % 10 == 0L) onHistogram?.let { listener ->
                measure(output, current)?.let(listener)
            }
            if (!video && frames % 8 == 0L && stack == null) onCode?.let { listener -> searchForCode(listener) }
            if (!video && frames % 30 == 15L && stack == null) onNeutralFrame?.let { listener ->
                neutralFrame(output)?.let(listener)
            }
            if (!video) onNextNeutralFrame?.let { listener ->
                onNextNeutralFrame = null
                neutralFrame(output)?.let(listener)
            }
        }
    }

    // MARK: - Look cards

    /** The frame as the output receives it, small, without its look, its top row first. */
    private fun neutralFrame(output: SurfaceOutput): Bitmap? {
        egl.makeCurrent()
        val w = 174
        val h = (174f * output.size.height / output.size.width).toInt().coerceAtLeast(1)
        val target = cardTarget?.takeIf { it.width == w && it.height == h }
            ?: GlTarget(w, h, halfFloat = false).also { cardTarget?.release(); cardTarget = it }
        pipeline.render(GlPipeline.Input(oesTexture, external = true, texMatrix = outMatrix),
            RenderSettings.NEUTRAL, w, h, target.framebuffer, scope = "cards")
        val pixels = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder())
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glPixelStorei(GLES30.GL_PACK_ALIGNMENT, 1)
        GLES30.glReadPixels(0, 0, w, h, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, pixels)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        val bottomUp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
        pixels.rewind()
        bottomUp.copyPixelsFromBuffer(pixels)
        val frame = Bitmap.createBitmap(bottomUp, 0, 0, w, h, Matrix().apply { postScale(1f, -1f) }, false)
        bottomUp.recycle()
        return frame
    }

    // MARK: - QR codes

    /** The frame, small and grey, handed to the decoder - never more than one at a time. */
    private fun searchForCode(listener: (String) -> Unit) {
        if (!codeBusy.compareAndSet(false, true)) return
        egl.makeCurrent()
        val w = 640
        val h = 480
        val target = codeTarget ?: GlTarget(w, h, halfFloat = false).also { codeTarget = it }
        pipeline.render(GlPipeline.Input(oesTexture, external = true, texMatrix = texMatrix),
            RenderSettings.NEUTRAL, w, h, target.framebuffer, scope = "code")
        val pixels = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder())
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glReadPixels(0, 0, w, h, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, pixels)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        codeThread.execute {
            try {
                val grey = ByteArray(w * h)
                for (i in 0 until w * h) {
                    val r = pixels.get(i * 4).toInt() and 0xFF
                    val g = pixels.get(i * 4 + 1).toInt() and 0xFF
                    val b = pixels.get(i * 4 + 2).toInt() and 0xFF
                    grey[i] = ((r * 77 + g * 150 + b * 29) shr 8).toByte()
                }
                val source = com.google.zxing.PlanarYUVLuminanceSource(grey, w, h, 0, 0, w, h, false)
                val result = com.google.zxing.qrcode.QRCodeReader()
                    .decode(com.google.zxing.BinaryBitmap(com.google.zxing.common.HybridBinarizer(source)))
                result.text?.takeIf { it.isNotEmpty() }?.let(listener)
            } catch (_: com.google.zxing.ReaderException) {
                // Nothing in view - the usual case.
            } catch (e: Exception) {
                Log.w("Kaona", "qr: ${e.message}")
            } finally {
                codeBusy.set(false)
            }
        }
    }

    // MARK: - Long exposure

    /**
     * Starts a long exposure of [seconds]: every frame from the next on is
     * added in, and the viewfinder shows the average. [onDone] gets the
     * average, upright as the viewfinder shows it - or null - on the GL thread.
     */
    fun beginStack(seconds: Double, onProgress: (Float) -> Unit, onDone: (Bitmap?) -> Unit) {
        handler.post {
            stack?.let { finishStack(it, keep = false) }
            stack = Stack(seconds, onProgress, onDone)
        }
    }

    fun cancelStack() {
        handler.post { stack?.let { finishStack(it, keep = false) } }
    }

    /** Dividing by the count happens where the adaptive base is applied: the sum scaled, before anything else. */
    private fun averaged(count: Int, adaptive: AdaptiveScale?): AdaptiveScale {
        val n = count.coerceAtLeast(1).toFloat()
        return if (adaptive != null) AdaptiveScale(adaptive.r / n, adaptive.g / n, adaptive.b / n, adaptive.bias)
        else AdaptiveScale(1f / n, 1f / n, 1f / n, 0f)
    }

    private fun addToStack(stack: Stack, output: SurfaceOutput) {
        val now = System.nanoTime()
        val sums = stack.sums ?: run {
            // Full float when the GPU can render it: half floats would round a
            // thirty-second sum of small frames to steps.
            stack.fullFloat = GlCaps.floatRenderable()
            val made = Array(2) {
                GlTarget(output.size.width, output.size.height, halfFloat = true, fullFloat = stack.fullFloat)
            }
            for (target in made) {
                target.bind()
                GLES30.glClearColor(0f, 0f, 0f, 1f)
                GLES30.glClear(GLES30.GL_COLOR_BUFFER_BIT)
            }
            stack.sums = made
            stack.started = now
            made
        }
        val elapsed = (now - stack.started) / 1e9
        // In half float, a few dozen frames at most, spread across the time.
        val wanted = stack.fullFloat || stack.count == 0 ||
            now - stack.lastAdded >= (stack.seconds / 48 * 1e9).toLong()
        if (wanted) {
            val program = accumulate ?: GlProgram(Shaders.VERTEX_ACCUMULATE, Shaders.ACCUMULATE).also { accumulate = it }
            val from = sums[stack.current]
            val to = sums[1 - stack.current]
            to.bind()
            program.use()
            program.matrix4("uTexMatrix", outMatrix)
            program.texture("uFrame", 0, GLES11Ext.GL_TEXTURE_EXTERNAL_OES, oesTexture)
            program.texture("uSum", 1, GLES30.GL_TEXTURE_2D, from.texture)
            program.drawQuad()
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            stack.current = 1 - stack.current
            stack.count++
            stack.lastAdded = now
        }
        stack.onProgress((elapsed / stack.seconds).toFloat().coerceIn(0f, 1f))
        if (elapsed >= stack.seconds) finishStack(stack, keep = true)
    }

    /** The average, read back as a bitmap with its top row first - or nothing, when cancelled. */
    private fun finishStack(stack: Stack, keep: Boolean) {
        this.stack = null
        val sums = stack.sums
        var result: Bitmap? = null
        if (keep && sums != null && stack.count > 0) {
            val sum = sums[stack.current]
            val w = sum.width
            val h = sum.height
            val target = GlTarget(w, h, halfFloat = false)
            pipeline.render(GlPipeline.Input(sum.texture, external = false, texMatrix = GlPipeline.IDENTITY),
                RenderSettings.NEUTRAL.copy(adaptive = averaged(stack.count, null)), w, h, target.framebuffer,
                scope = "stack")
            val pixels = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder())
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
            GLES30.glPixelStorei(GLES30.GL_PACK_ALIGNMENT, 1)
            GLES30.glReadPixels(0, 0, w, h, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, pixels)
            GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
            target.release()
            pipeline.trim()
            val bottomUp = Bitmap.createBitmap(w, h, Bitmap.Config.ARGB_8888)
            pixels.rewind()
            bottomUp.copyPixelsFromBuffer(pixels)
            // GL counts rows from the bottom of the picture as shown.
            result = Bitmap.createBitmap(bottomUp, 0, 0, w, h, Matrix().apply { postScale(1f, -1f) }, false)
            bottomUp.recycle()
        }
        sums?.forEach { it.release() }
        Diagnostics.log("stack: ${stack.count} frames over ${stack.seconds}s" +
            (if (stack.fullFloat) "" else " (half float)") + if (keep) "" else ", cancelled")
        stack.onDone(result)
    }

    /**
     * The frame before its look, small, read back and measured for the
     * adaptive base - 64 pixels across, as the iPhone samples it.
     */
    private fun measureBase(): AdaptiveCorrection? {
        val source = input ?: return null
        val w = 64
        val h = 48
        val target = adaptiveTarget ?: GlTarget(w, h, halfFloat = false).also { adaptiveTarget = it }
        pipeline.render(GlPipeline.Input(oesTexture, external = true, texMatrix = texMatrix),
            RenderSettings.NEUTRAL, w, h, target.framebuffer, scope = "adaptive")
        val pixels = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder())
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glReadPixels(0, 0, w, h, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, pixels)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        val image = RgbImage(w, h)
        for (i in 0 until w * h) {
            image.data[i * 3] = (pixels.get(i * 4).toInt() and 0xFF) / 255f
            image.data[i * 3 + 1] = (pixels.get(i * 4 + 1).toInt() and 0xFF) / 255f
            image.data[i * 3 + 2] = (pixels.get(i * 4 + 2).toInt() and 0xFF) / 255f
        }
        if (source !== input) return null
        return AdaptiveBase.correction(image)
    }

    /** A small render of the frame, read back and counted - never the full size. */
    private fun measure(output: SurfaceOutput, current: RenderSettings): Histogram? {
        egl.makeCurrent()
        val w = 120
        val h = (120f * output.size.height / output.size.width).toInt().coerceAtLeast(1)
        val target = histogramTarget?.takeIf { it.width == w && it.height == h }
            ?: GlTarget(w, h, halfFloat = false).also { histogramTarget?.release(); histogramTarget = it }
        pipeline.render(GlPipeline.Input(oesTexture, external = true, texMatrix = outMatrix),
            current, w, h, target.framebuffer, scope = "histogram")
        val pixels = ByteBuffer.allocateDirect(w * h * 4).order(ByteOrder.nativeOrder())
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, target.framebuffer)
        GLES30.glReadPixels(0, 0, w, h, GLES30.GL_RGBA, GLES30.GL_UNSIGNED_BYTE, pixels)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        val luma = FloatArray(64)
        val red = FloatArray(64)
        val green = FloatArray(64)
        val blue = FloatArray(64)
        for (i in 0 until w * h) {
            val r = pixels.get(i * 4).toInt() and 0xFF
            val g = pixels.get(i * 4 + 1).toInt() and 0xFF
            val b = pixels.get(i * 4 + 2).toInt() and 0xFF
            red[r shr 2] += 1f
            green[g shr 2] += 1f
            blue[b shr 2] += 1f
            luma[((0.2126f * r + 0.7152f * g + 0.0722f * b).toInt().coerceIn(0, 255)) shr 2] += 1f
        }
        val peak = maxOf(luma.max(), red.max(), green.max(), blue.max()).coerceAtLeast(1f)
        for (bins in listOf(luma, red, green, blue)) for (i in bins.indices) bins[i] /= peak
        return Histogram(luma, red, green, blue)
    }

    fun release() {
        handler.post {
            for ((output, surface) in outputs) {
                egl.releaseSurface(surface)
                output.close()
            }
            outputs.clear()
            histogramTarget?.release()
            adaptiveTarget?.release()
            stack?.sums?.forEach { it.release() }
            accumulate?.release()
            codeTarget?.release()
            cardTarget?.release()
            codeThread.shutdown()
            pipeline.release()
            GLES30.glDeleteTextures(1, intArrayOf(oesTexture), 0)
            egl.release()
        }
        thread.quitSafely()
    }
}
