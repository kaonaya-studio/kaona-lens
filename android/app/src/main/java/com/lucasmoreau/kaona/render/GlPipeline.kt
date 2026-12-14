package com.lucasmoreau.kaona.render

import android.opengl.GLES11Ext
import android.opengl.GLES30
import java.nio.ByteBuffer
import java.nio.ByteOrder
import kotlin.math.abs
import kotlin.math.ceil
import kotlin.math.ln
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * The iPhone's `RenderPipeline.process`, on the GPU, in the same order:
 *
 *  1. develop     adaptive base (presets only) and white balance
 *  2. detail      dehaze, clarity, texture - local contrast against blurs
 *  3. halation    two blurred bands of the highlights, screened back in
 *  4. look        the table, mixed by the intensity
 *  5. lens        fringing, corner softness, the glass's falloff
 *  6. vignette, black point, grain
 *  7. viewfinder only: peaking and zebras
 *
 * One instance per GL context; the viewfinder and the darkroom each have
 * their own. Must be created and used on that context's thread.
 */
class GlPipeline {
    /** What the pipeline reads: a camera frame (OES) or a photograph (2D). */
    class Input(val texture: Int, val external: Boolean, val texMatrix: FloatArray)

    private val halfFloat = GlCaps.halfFloatRenderable()
    private val pool = TargetPool(halfFloat)
    private val developExternal = GlProgram(Shaders.VERTEX, Shaders.DEVELOP_EXTERNAL)
    private val develop2d = GlProgram(Shaders.VERTEX, Shaders.DEVELOP_2D)
    private val prepare = GlProgram(Shaders.VERTEX_PLAIN, Shaders.PREPARE)
    private val gaussian = GlProgram(Shaders.VERTEX_PLAIN, Shaders.GAUSSIAN)
    private val localContrast = GlProgram(Shaders.VERTEX_PLAIN, Shaders.LOCAL_CONTRAST)
    private val dehaze = GlProgram(Shaders.VERTEX_PLAIN, Shaders.DEHAZE)
    private val finalPass = GlProgram(Shaders.VERTEX_PLAIN, Shaders.FINAL)
    private val lut = LutTexture()
    private val curves = IntArray(1).also { GLES30.glGenTextures(1, it, 0) }[0]
    private var curvesBlack = Float.NaN
    /** Bound in halation's place when there is none, so no sampler is ever empty. */
    private val dummy = GlTarget(1, 1, halfFloat = false)

    /**
     * Renders [input] through [settings] into [framebuffer] (0: the current
     * window surface) at [width] x [height]. [scope] keeps each output's
     * intermediate targets apart - the viewfinder and a recording are different
     * sizes and must not reallocate each other's on every frame.
     */
    fun render(
        input: Input,
        settings: RenderSettings,
        width: Int,
        height: Int,
        framebuffer: Int,
        decorations: Decorations = Decorations.NONE,
        scope: String = "",
    ) {
        GLES30.glDisable(GLES30.GL_BLEND)
        GLES30.glDisable(GLES30.GL_DEPTH_TEST)
        val longEdge = max(width, height).toFloat()
        val wantsDetail = abs(settings.dehaze) >= 1f || abs(settings.clarity) >= 1f || abs(settings.texture) >= 1f
        val wantsHalation = settings.halation > 0.001f

        // 1. The negative.
        var current = pool.get("base$scope", width, height, mipmapped = wantsDetail || wantsHalation)
        current.bind()
        val develop = if (input.external) developExternal else develop2d
        develop.use()
        develop.matrix4("uTexMatrix", input.texMatrix)
        develop.matrix3("uWb", WhiteBalance.matrix(settings.temperature, settings.tint))
        develop.set("uExposure", settings.exposure)
        val adaptive = settings.adaptive
        if (adaptive != null) {
            develop.set("uAdaptScale", adaptive.r, adaptive.g, adaptive.b, 1f)
            develop.set("uAdaptBias", adaptive.bias)
        } else {
            develop.set("uAdaptScale", 1f, 1f, 1f, 0f)
            develop.set("uAdaptBias", 0f)
        }
        develop.texture("uTexture", 0,
            if (input.external) GLES11Ext.GL_TEXTURE_EXTERNAL_OES else GLES30.GL_TEXTURE_2D, input.texture)
        develop.drawQuad()
        current.generateMipmaps()

        // 2. Detail, as Lightroom does it: before the look, on the scene.
        if (wantsDetail) {
            var flip = false
            fun next(): GlTarget {
                flip = !flip
                return pool.get(if (flip) "detailA$scope" else "detailB$scope", width, height, mipmapped = true)
            }
            if (abs(settings.dehaze) >= 1f) {
                val dark = pool.get("dark$scope", width, height, mipmapped = true)
                runPrepare(current, dark, mode = 3)
                val veil = blur(dark, longEdge * 0.02f, "veil$scope")
                val out = next()
                out.bind()
                dehaze.use()
                dehaze.texture("uSource", 0, GLES30.GL_TEXTURE_2D, current.texture)
                dehaze.texture("uVeil", 1, GLES30.GL_TEXTURE_2D, veil.texture)
                dehaze.set("uAmount", settings.dehaze / 100f)
                dehaze.drawQuad()
                out.generateMipmaps()
                current = out
            }
            if (abs(settings.clarity) >= 1f) {
                current = contrast(current, next(), longEdge * 0.012f, settings.clarity / 100f * 0.9f, 1f, "clarity$scope")
            }
            if (abs(settings.texture) >= 1f) {
                current = contrast(current, next(), longEdge * 0.0018f, settings.texture / 100f * 1.2f, 0.3f, "texture$scope")
            }
        }

        // 3. Halation's two bands, from one full-size preparation.
        updateCurves(settings.blackPoint)
        var core = dummy
        var diffuse = dummy
        if (wantsHalation) {
            val bands = pool.get("bands$scope", width, height, mipmapped = true)
            runPrepare(current, bands, mode = 4)
            core = blur(bands, max(4f, longEdge * 0.006f), "core$scope")
            diffuse = blur(bands, max(12f, longEdge * 0.030f), "diffuse$scope")
        }

        // 4-7. Everything after the negative, in one pass.
        lut.upload(settings.tableKey, settings.table)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glViewport(0, 0, width, height)
        finalPass.use()
        finalPass.texture("uBase", 0, GLES30.GL_TEXTURE_2D, current.texture)
        finalPass.texture("uCore", 1, GLES30.GL_TEXTURE_2D, core.texture)
        finalPass.texture("uDiffuse", 2, GLES30.GL_TEXTURE_2D, diffuse.texture)
        finalPass.texture("uLut", 3, GLES30.GL_TEXTURE_3D, lut.texture)
        finalPass.texture("uCurves", 4, GLES30.GL_TEXTURE_2D, curves)
        finalPass.set("uHalation", if (wantsHalation) settings.halation.coerceIn(0f, 1f) else 0f)
        finalPass.set("uLutSize", lut.size.toFloat())
        finalPass.set("uIntensity", if (lut.isIdentity) 0f else settings.intensity.coerceIn(0f, 1f))
        finalPass.set("uLens", settings.lensCharacter.coerceIn(0f, 1f))
        finalPass.set("uTexel", 1f / width, 1f / height)
        finalPass.set("uSize", width.toFloat(), height.toFloat())
        finalPass.set("uVignette", settings.vignette.coerceIn(0f, 1f))
        finalPass.set("uBlack", if (abs(settings.blackPoint) > 0.001f) 1f else 0f)
        // Cubed: the bottom of the slider, where film grain lives, stays subtle.
        val eased = settings.grain.coerceIn(0f, 1f)
        finalPass.set("uGrain", if (eased > 0.001f) eased * eased * eased * 0.30f else 0f)
        finalPass.set("uGrainSize", max(1.2f, 0.9f * longEdge / 4032f))
        finalPass.set("uGrainChroma", 0.34f)
        finalPass.set("uZebra", if (decorations.zebras) 0.92f else 0f)
        finalPass.set("uPeaking", if (decorations.peaking) 0.10f else 0f)
        finalPass.drawQuad()
    }

    /** The iPhone's localContrast against a blur of [sigma] pixels. */
    private fun contrast(source: GlTarget, out: GlTarget, sigma: Float, amount: Float, midtones: Float, role: String): GlTarget {
        val blurred = blur(source, sigma, role)
        out.bind()
        localContrast.use()
        localContrast.texture("uSource", 0, GLES30.GL_TEXTURE_2D, source.texture)
        localContrast.texture("uBlurred", 1, GLES30.GL_TEXTURE_2D, blurred.texture)
        localContrast.set("uAmount", amount)
        localContrast.set("uMidtones", midtones)
        localContrast.drawQuad()
        out.generateMipmaps()
        return out
    }

    private fun runPrepare(source: GlTarget, out: GlTarget, mode: Int) {
        out.bind()
        prepare.use()
        prepare.texture("uSource", 0, GLES30.GL_TEXTURE_2D, source.texture)
        prepare.texture("uCurves", 1, GLES30.GL_TEXTURE_2D, curves)
        prepare.set("uMode", mode)
        prepare.drawQuad()
        out.generateMipmaps()
    }

    /**
     * A Gaussian of [sigmaPx] full-size pixels, computed small: the source is
     * read through its mipmaps at a size where the kernel needs a few dozen
     * taps, blurred there in two directions, and sampled back up bilinearly.
     * Edges are clamped, so nothing beyond the frame is pulled in.
     */
    private fun blur(source: GlTarget, sigmaPx: Float, role: String): GlTarget {
        val factor = max(1f, sigmaPx / 4f)
        val w = max(1, (source.width / factor).roundToInt())
        val h = max(1, (source.height / factor).roundToInt())
        val scale = source.width.toFloat() / w
        val sigma = max(0.5f, sigmaPx / scale)
        val radius = ceil(sigma * 2.5f).toInt().coerceIn(1, 32)
        val lod = if (source.mipmapped) max(0f, (ln(scale.toDouble()) / ln(2.0)).toFloat() - 0.5f) else 0f

        val horizontal = pool.get("${role}H", w, h)
        horizontal.bind()
        gaussian.use()
        gaussian.texture("uSource", 0, GLES30.GL_TEXTURE_2D, source.texture)
        gaussian.set("uStep", 1f / w, 0f)
        gaussian.set("uSigma", sigma)
        gaussian.set("uRadius", radius)
        gaussian.set("uLod", lod)
        gaussian.drawQuad()

        val vertical = pool.get("${role}V", w, h)
        vertical.bind()
        gaussian.texture("uSource", 0, GLES30.GL_TEXTURE_2D, horizontal.texture)
        gaussian.set("uStep", 0f, 1f / h)
        gaussian.set("uLod", 0f)
        gaussian.drawQuad()
        return vertical
    }

    /** Halation's knees in red and green, the black point in blue: one small table. */
    private fun updateCurves(black: Float) {
        if (black == curvesBlack) return
        val size = 256
        val core = ToneCurve.HALATION_CORE.table(size)
        val diffuse = ToneCurve.HALATION_DIFFUSE.table(size)
        val blackTable = if (abs(black) > 0.001f) ToneCurve.blackPoint(black).table(size)
        else FloatArray(size) { it / (size - 1f) }
        val data = FloatArray(size * 4)
        for (i in 0 until size) {
            data[i * 4] = core[i]
            data[i * 4 + 1] = diffuse[i]
            data[i * 4 + 2] = blackTable[i]
            data[i * 4 + 3] = 1f
        }
        val buffer = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder())
            .asFloatBuffer().apply { put(data); position(0) }
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, curves)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
        GLES30.glTexImage2D(GLES30.GL_TEXTURE_2D, 0, GLES30.GL_RGBA16F, size, 1, 0,
            GLES30.GL_RGBA, GLES30.GL_FLOAT, buffer)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        curvesBlack = black
    }

    /** Drops the intermediate targets - after a full-size still, to give the memory back. */
    fun trim() = pool.clear()

    fun release() {
        pool.clear()
        dummy.release()
        lut.release()
        GLES30.glDeleteTextures(1, intArrayOf(curves), 0)
        listOf(developExternal, develop2d, prepare, gaussian, localContrast, dehaze, finalPass).forEach { it.release() }
    }

    companion object {
        val IDENTITY = FloatArray(16).also { android.opengl.Matrix.setIdentityM(it, 0) }
    }
}
