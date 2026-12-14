package com.lucasmoreau.kaona.account

import android.content.Context
import android.security.keystore.KeyGenParameterSpec
import android.security.keystore.KeyProperties
import android.util.Base64
import com.lucasmoreau.kaona.BuildConfig
import com.lucasmoreau.kaona.app.Diagnostics
import com.lucasmoreau.kaona.app.Prefs
import com.lucasmoreau.kaona.app.L
import org.json.JSONObject
import java.io.ByteArrayOutputStream
import java.net.HttpURLConnection
import java.net.URL
import java.net.URLEncoder
import java.security.KeyStore
import java.util.zip.GZIPInputStream
import java.util.zip.GZIPOutputStream
import javax.crypto.Cipher
import javax.crypto.KeyGenerator
import javax.crypto.SecretKey
import javax.crypto.spec.GCMParameterSpec

/**
 * The Kaona ID server: the account shared by the Kaona apps.
 *
 * Nothing here is called unless a person has chosen to sign in. The camera,
 * the editor and the looks never need it; an account only brings what was
 * imported or set on one phone to another, or back after a reinstall.
 */
object KaonaApi {
    private const val BASE = "https://kaona-api.lucasmoreau.fr"

    /** The real server - or, in a debug build, the one named by the setting kaona.debug.api. */
    private val base: String
        get() = if (BuildConfig.DEBUG) Prefs.store.getString("kaona.debug.api", null) ?: BASE else BASE

    /** [status] is 0 when the server was not reached at all. */
    class Failure(val status: Int) : Exception() {
        override val message: String
            get() = when (status) {
                0 -> L.t("Kaona ID cannot be reached. Check the connection and try again.")
                401 -> L.t("This session has ended. Sign in again.")
                429 -> L.t("Too many attempts. Try again in a few minutes.")
                else -> L.f("Kaona ID answered with an error (%lld). Try again later.", status)
            }
    }

    /** One call, answered as the JSON text it came back with. Blocking: never on the main thread. */
    fun call(method: String, path: String, token: String? = null, body: JSONObject? = null): String {
        val connection = try {
            URL(base + path).openConnection() as HttpURLConnection
        } catch (e: Exception) {
            throw Failure(0)
        }
        try {
            connection.requestMethod = method
            connection.connectTimeout = 15000
            connection.readTimeout = 30000
            connection.useCaches = false
            if (token != null) connection.setRequestProperty("Authorization", "Bearer $token")
            if (body != null) {
                connection.doOutput = true
                connection.setRequestProperty("Content-Type", "application/json")
                connection.outputStream.use { it.write(body.toString().toByteArray()) }
            }
            val status = try { connection.responseCode } catch (e: Exception) { throw Failure(0) }
            if (status !in 200..299) throw Failure(status)
            return connection.inputStream.bufferedReader().use { it.readText() }
        } catch (e: Failure) {
            throw e
        } catch (e: Exception) {
            throw Failure(0)
        } finally {
            connection.disconnect()
        }
    }

    /** A name as one segment of a path. */
    fun segment(name: String): String = URLEncoder.encode(name, "UTF-8").replace("+", "%20")

    /** A LUT is a megabyte of text and packs to a third of it. */
    fun gzip(text: String): String {
        val out = ByteArrayOutputStream()
        GZIPOutputStream(out).use { it.write(text.toByteArray()) }
        return Base64.encodeToString(out.toByteArray(), Base64.NO_WRAP)
    }

    fun gunzip(packed: String): String? = runCatching {
        GZIPInputStream(Base64.decode(packed, Base64.DEFAULT).inputStream()).bufferedReader().use { it.readText() }
    }.getOrNull()

    /**
     * The session token, the one secret of the account on this phone: kept
     * encrypted with a key that never leaves the phone's keystore, in a file
     * of the app's own that no backup takes.
     */
    object Session {
        private const val ALIAS = "kaona.account.session"
        private lateinit var context: Context

        fun init(context: Context) { this.context = context.applicationContext }

        private val prefs get() = context.getSharedPreferences("kaona-account", Context.MODE_PRIVATE)

        private fun key(): SecretKey {
            val store = KeyStore.getInstance("AndroidKeyStore").apply { load(null) }
            (store.getKey(ALIAS, null) as? SecretKey)?.let { return it }
            return KeyGenerator.getInstance(KeyProperties.KEY_ALGORITHM_AES, "AndroidKeyStore").run {
                init(KeyGenParameterSpec.Builder(ALIAS, KeyProperties.PURPOSE_ENCRYPT or KeyProperties.PURPOSE_DECRYPT)
                    .setBlockModes(KeyProperties.BLOCK_MODE_GCM)
                    .setEncryptionPaddings(KeyProperties.ENCRYPTION_PADDING_NONE)
                    .setKeySize(256)
                    .build())
                generateKey()
            }
        }

        var token: String?
            get() = runCatching {
                val stored = prefs.getString("session", null) ?: return null
                val bytes = Base64.decode(stored, Base64.DEFAULT)
                val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                cipher.init(Cipher.DECRYPT_MODE, key(), GCMParameterSpec(128, bytes, 0, 12))
                String(cipher.doFinal(bytes, 12, bytes.size - 12))
            }.getOrNull()
            set(value) {
                if (value == null) {
                    prefs.edit().remove("session").apply()
                    return
                }
                runCatching {
                    val cipher = Cipher.getInstance("AES/GCM/NoPadding")
                    cipher.init(Cipher.ENCRYPT_MODE, key())
                    val sealed = cipher.iv + cipher.doFinal(value.toByteArray())
                    prefs.edit().putString("session", Base64.encodeToString(sealed, Base64.NO_WRAP)).apply()
                }.onFailure { Diagnostics.log("account: the session could not be kept - ${it.message}") }
            }
    }
}
