package com.lucasmoreau.kaona.render

import android.opengl.GLES30
import java.nio.ByteBuffer
import java.nio.ByteOrder
import java.nio.FloatBuffer

/** A linked program, with its uniform locations looked up once. */
class GlProgram(vertex: String, fragment: String) {
    val id: Int = link(vertex, fragment)
    private val uniforms = HashMap<String, Int>()
    val aPosition = GLES30.glGetAttribLocation(id, "aPosition")
    val aTexCoord = GLES30.glGetAttribLocation(id, "aTexCoord")

    fun use() = GLES30.glUseProgram(id)

    fun uniform(name: String): Int = uniforms.getOrPut(name) { GLES30.glGetUniformLocation(id, name) }

    fun set(name: String, value: Float) = GLES30.glUniform1f(uniform(name), value)
    fun set(name: String, value: Int) = GLES30.glUniform1i(uniform(name), value)
    fun set(name: String, x: Float, y: Float) = GLES30.glUniform2f(uniform(name), x, y)
    fun set(name: String, x: Float, y: Float, z: Float, w: Float) = GLES30.glUniform4f(uniform(name), x, y, z, w)
    fun matrix3(name: String, m: FloatArray) = GLES30.glUniformMatrix3fv(uniform(name), 1, false, m, 0)
    fun matrix4(name: String, m: FloatArray) = GLES30.glUniformMatrix4fv(uniform(name), 1, false, m, 0)

    /** Binds [texture] to [unit] and points the sampler [name] at it. */
    fun texture(name: String, unit: Int, target: Int, texture: Int) {
        GLES30.glActiveTexture(GLES30.GL_TEXTURE0 + unit)
        GLES30.glBindTexture(target, texture)
        GLES30.glUniform1i(uniform(name), unit)
    }

    /** One full-frame quad; the target and viewport are the caller's. */
    fun drawQuad() {
        GLES30.glEnableVertexAttribArray(aPosition)
        GLES30.glVertexAttribPointer(aPosition, 2, GLES30.GL_FLOAT, false, 0, QUAD)
        if (aTexCoord >= 0) {
            GLES30.glEnableVertexAttribArray(aTexCoord)
            GLES30.glVertexAttribPointer(aTexCoord, 2, GLES30.GL_FLOAT, false, 0, TEXCOORDS)
        }
        GLES30.glDrawArrays(GLES30.GL_TRIANGLE_STRIP, 0, 4)
        GLES30.glDisableVertexAttribArray(aPosition)
        if (aTexCoord >= 0) GLES30.glDisableVertexAttribArray(aTexCoord)
    }

    fun release() = GLES30.glDeleteProgram(id)

    companion object {
        private val QUAD = floats(-1f, -1f, 1f, -1f, -1f, 1f, 1f, 1f)
        private val TEXCOORDS = floats(0f, 0f, 1f, 0f, 0f, 1f, 1f, 1f)

        fun floats(vararg values: Float): FloatBuffer =
            ByteBuffer.allocateDirect(values.size * 4).order(ByteOrder.nativeOrder())
                .asFloatBuffer().apply { put(values); position(0) }

        private fun compile(type: Int, source: String): Int {
            val shader = GLES30.glCreateShader(type)
            GLES30.glShaderSource(shader, source)
            GLES30.glCompileShader(shader)
            val status = IntArray(1)
            GLES30.glGetShaderiv(shader, GLES30.GL_COMPILE_STATUS, status, 0)
            if (status[0] == 0) {
                val log = GLES30.glGetShaderInfoLog(shader)
                GLES30.glDeleteShader(shader)
                throw IllegalStateException("shader: $log")
            }
            return shader
        }

        private fun link(vertex: String, fragment: String): Int {
            val program = GLES30.glCreateProgram()
            val v = compile(GLES30.GL_VERTEX_SHADER, vertex)
            val f = compile(GLES30.GL_FRAGMENT_SHADER, fragment)
            GLES30.glAttachShader(program, v)
            GLES30.glAttachShader(program, f)
            GLES30.glLinkProgram(program)
            GLES30.glDeleteShader(v)
            GLES30.glDeleteShader(f)
            val status = IntArray(1)
            GLES30.glGetProgramiv(program, GLES30.GL_LINK_STATUS, status, 0)
            if (status[0] == 0) {
                val log = GLES30.glGetProgramInfoLog(program)
                GLES30.glDeleteProgram(program)
                throw IllegalStateException("program: $log")
            }
            return program
        }
    }
}

/**
 * A texture with a framebuffer around it: somewhere to render to, and then
 * read from. Half-float when the GPU can render to it - the iPhone works in
 * half float too, and eight bits between passes would band.
 */
class GlTarget(
    val width: Int,
    val height: Int,
    val halfFloat: Boolean,
    val mipmapped: Boolean = false,
    /** Full 32-bit float, for sums that half floats would round away; sampled nearest. */
    val fullFloat: Boolean = false,
) {
    val texture: Int
    val framebuffer: Int

    init {
        val names = IntArray(1)
        GLES30.glGenTextures(1, names, 0)
        texture = names[0]
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        val levels = if (mipmapped) 1 + (31 - Integer.numberOfLeadingZeros(maxOf(width, height))) else 1
        GLES30.glTexStorage2D(GLES30.GL_TEXTURE_2D, levels,
            when {
                fullFloat -> GLES30.GL_RGBA32F
                halfFloat -> GLES30.GL_RGBA16F
                else -> GLES30.GL_RGBA8
            }, width, height)
        // A 32-bit float texture may not be filterable; it is only ever read
        // pixel for pixel, so nearest loses nothing.
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MIN_FILTER, when {
            fullFloat -> GLES30.GL_NEAREST
            mipmapped -> GLES30.GL_LINEAR_MIPMAP_LINEAR
            else -> GLES30.GL_LINEAR
        })
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_MAG_FILTER,
            if (fullFloat) GLES30.GL_NEAREST else GLES30.GL_LINEAR)
        // Clamped at the edges: a blur must not pull in the nothing beyond the frame.
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_2D, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_CLAMP_TO_EDGE)
        GLES30.glGenFramebuffers(1, names, 0)
        framebuffer = names[0]
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glFramebufferTexture2D(GLES30.GL_FRAMEBUFFER, GLES30.GL_COLOR_ATTACHMENT0,
            GLES30.GL_TEXTURE_2D, texture, 0)
        val status = GLES30.glCheckFramebufferStatus(GLES30.GL_FRAMEBUFFER)
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, 0)
        check(status == GLES30.GL_FRAMEBUFFER_COMPLETE) { "framebuffer ${width}x$height incomplete: $status" }
    }

    fun bind() {
        GLES30.glBindFramebuffer(GLES30.GL_FRAMEBUFFER, framebuffer)
        GLES30.glViewport(0, 0, width, height)
    }

    fun generateMipmaps() {
        if (!mipmapped) return
        GLES30.glBindTexture(GLES30.GL_TEXTURE_2D, texture)
        GLES30.glGenerateMipmap(GLES30.GL_TEXTURE_2D)
    }

    fun release() {
        GLES30.glDeleteFramebuffers(1, intArrayOf(framebuffer), 0)
        GLES30.glDeleteTextures(1, intArrayOf(texture), 0)
    }
}

/**
 * Targets kept between frames, keyed by role: the viewfinder renders thirty
 * times a second at the same sizes, and allocating per frame would thrash.
 */
class TargetPool(private val halfFloat: Boolean) {
    private val targets = HashMap<String, GlTarget>()

    fun get(role: String, width: Int, height: Int, mipmapped: Boolean = false): GlTarget {
        val w = width.coerceAtLeast(1)
        val h = height.coerceAtLeast(1)
        val existing = targets[role]
        if (existing != null && existing.width == w && existing.height == h && existing.mipmapped == mipmapped) {
            return existing
        }
        existing?.release()
        return GlTarget(w, h, halfFloat, mipmapped).also { targets[role] = it }
    }

    fun clear() {
        targets.values.forEach { it.release() }
        targets.clear()
    }
}

/**
 * A look's table as a 3D texture, half-float so it filters linearly on every
 * ES 3 GPU. Without a table it holds the 2x2x2 identity, so the sampler is
 * never incomplete.
 */
class LutTexture {
    val texture: Int = IntArray(1).also { GLES30.glGenTextures(1, it, 0) }[0]
    var size = 2
        private set
    var key: String? = null
        private set
    val isIdentity get() = key == null
    private var loaded = false

    init {
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, texture)
        for (parameter in intArrayOf(GLES30.GL_TEXTURE_WRAP_S, GLES30.GL_TEXTURE_WRAP_T, GLES30.GL_TEXTURE_WRAP_R)) {
            GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, parameter, GLES30.GL_CLAMP_TO_EDGE)
        }
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, GLES30.GL_TEXTURE_MIN_FILTER, GLES30.GL_LINEAR)
        GLES30.glTexParameteri(GLES30.GL_TEXTURE_3D, GLES30.GL_TEXTURE_MAG_FILTER, GLES30.GL_LINEAR)
        upload(null, null)
    }

    /** Loads [lut] under [newKey], or the identity; nothing when it is already loaded. */
    fun upload(newKey: String?, lut: CubeLut?) {
        val effectiveKey = if (lut == null) null else newKey
        if (loaded && effectiveKey == key) return
        val n = lut?.size ?: 2
        val data = lut?.data ?: IDENTITY_2
        val buffer = ByteBuffer.allocateDirect(data.size * 4).order(ByteOrder.nativeOrder())
            .asFloatBuffer().apply { put(data); position(0) }
        GLES30.glBindTexture(GLES30.GL_TEXTURE_3D, texture)
        GLES30.glPixelStorei(GLES30.GL_UNPACK_ALIGNMENT, 1)
        GLES30.glTexImage3D(GLES30.GL_TEXTURE_3D, 0, GLES30.GL_RGB16F, n, n, n, 0,
            GLES30.GL_RGB, GLES30.GL_FLOAT, buffer)
        size = n
        key = effectiveKey
        loaded = true
    }

    fun release() = GLES30.glDeleteTextures(1, intArrayOf(texture), 0)

    private companion object {
        val IDENTITY_2 = floatArrayOf(
            0f, 0f, 0f, 1f, 0f, 0f, 0f, 1f, 0f, 1f, 1f, 0f,
            0f, 0f, 1f, 1f, 0f, 1f, 0f, 1f, 1f, 1f, 1f, 1f,
        )
    }
}

/** The GPU's answer to "can I render half floats?", asked once per context. */
object GlCaps {
    fun halfFloatRenderable(): Boolean {
        val extensions = GLES30.glGetString(GLES30.GL_EXTENSIONS) ?: return false
        return extensions.contains("GL_EXT_color_buffer_half_float") ||
            extensions.contains("GL_EXT_color_buffer_float")
    }

    /** Whether a 32-bit float colour target can be rendered to - core in GLES 3.2. */
    fun floatRenderable(): Boolean {
        val extensions = GLES30.glGetString(GLES30.GL_EXTENSIONS) ?: ""
        val version = GLES30.glGetString(GLES30.GL_VERSION) ?: ""
        return extensions.contains("GL_EXT_color_buffer_float") || version.contains("OpenGL ES 3.2")
    }

    fun maxTextureSize(): Int {
        val value = IntArray(1)
        GLES30.glGetIntegerv(GLES30.GL_MAX_TEXTURE_SIZE, value, 0)
        return value[0].coerceAtLeast(2048)
    }
}
