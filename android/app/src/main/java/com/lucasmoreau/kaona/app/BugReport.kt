package com.lucasmoreau.kaona.app

import android.os.Build
import com.lucasmoreau.kaona.BuildConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import org.json.JSONObject
import java.net.HttpURLConnection
import java.net.URL

/**
 * A bug report, sent by the person from Settings: what they wrote, the phone
 * and the versions, and - if they leave it in - the last lines of the
 * technical log. Nothing is sent any other way, and nothing without them
 * tapping Send.
 *
 * It goes to the Kaona suite's relay (kaona-os, `/api/kaona-os/bug-report`),
 * which passes it on to the developer, exactly as the iPhone app does. The app
 * holds no webhook address: the relay keeps its own and limits how often it
 * can be called.
 */
object BugReport {
    private const val RELAY = "https://os.lucasmoreau.fr/api/kaona-os/bug-report"

    /** What the relay accepts: a message of 8 to 2000 characters, diagnostics of 650 at most. */
    const val MIN_LENGTH = 8
    const val MAX_LENGTH = 2000
    private const val LOG_TAIL = 600

    /** One report a minute at most: a stuck button must not flood the channel. */
    private const val PAUSE_MS = 60_000L
    private const val LAST_KEY = "kaona.bugReport.last"

    sealed interface Outcome {
        data object Sent : Outcome
        data object TooSoon : Outcome
        data object TooShort : Outcome
        data class Failed(val reason: String) : Outcome
    }

    suspend fun send(message: String, includeLog: Boolean): Outcome = withContext(Dispatchers.IO) {
        val text = message.trim()
        if (text.length < MIN_LENGTH) return@withContext Outcome.TooShort
        val now = System.currentTimeMillis()
        if (now - Prefs.store.getLong(LAST_KEY, 0L) < PAUSE_MS) return@withContext Outcome.TooSoon
        val device = "${Build.MANUFACTURER} ${Build.MODEL}".trim()
        val payload = JSONObject()
            .put("app", "Kaona Lens Android")
            .put("version", "${BuildConfig.VERSION_NAME} (${BuildConfig.VERSION_CODE})")
            .put("platform", "Android ${Build.VERSION.RELEASE} (API ${Build.VERSION.SDK_INT}) · $device")
            .put("locale", AppLanguage.current.tag)
            .put("category", "bug")
            .put("message", if (text.length > MAX_LENGTH) text.take(MAX_LENGTH - 1) + "…" else text)
        // The end of the log, which is where a fault that just happened is - as
        // much of it as the relay keeps.
        if (includeLog) payload.put("diagnostics", Diagnostics.text().takeLast(LOG_TAIL).ifEmpty { "(empty)" })
        try {
            val connection = URL(RELAY).openConnection() as HttpURLConnection
            try {
                connection.requestMethod = "POST"
                connection.doOutput = true
                connection.connectTimeout = 15_000
                connection.readTimeout = 30_000
                connection.setRequestProperty("Content-Type", "application/json; charset=utf-8")
                connection.setRequestProperty("User-Agent", "Kaona/${BuildConfig.VERSION_NAME} (Android)")
                connection.outputStream.use { it.write(payload.toString().toByteArray()) }
                when (val code = connection.responseCode) {
                    in 200..299 -> {
                        Prefs.store.edit().putLong(LAST_KEY, now).apply()
                        Diagnostics.log("bug report: sent (${text.length} characters" + if (includeLog) ", with the log)" else ")")
                        Outcome.Sent
                    }
                    429 -> {
                        Diagnostics.log("bug report: the relay asks to wait")
                        Outcome.TooSoon
                    }
                    else -> {
                        Diagnostics.log("bug report: refused, HTTP $code")
                        Outcome.Failed("HTTP $code")
                    }
                }
            } finally {
                connection.disconnect()
            }
        } catch (e: Exception) {
            Diagnostics.log("bug report: not sent - ${e.javaClass.simpleName}")
            Outcome.Failed(e.javaClass.simpleName)
        }
    }
}
