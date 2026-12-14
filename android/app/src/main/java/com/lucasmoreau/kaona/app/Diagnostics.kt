package com.lucasmoreau.kaona.app

import android.content.Context
import android.util.Log
import com.lucasmoreau.kaona.BuildConfig
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale
import java.util.concurrent.Executors

/**
 * The technical log, as on the iPhone: lines with a time, appended to a file
 * on the phone and sent nowhere unless the person shares it or puts it in a
 * bug report. Mirrored to logcat under "Kaona" in debug builds only: in a
 * release, logcat would carry photo URIs and QR hosts to `adb` and to the
 * system's bug reports (audit of 2 December 2026, P2-5).
 */
object Diagnostics {
    private var file: File? = null
    private val writer = Executors.newSingleThreadExecutor()
    private val clock = SimpleDateFormat("HH:mm:ss", Locale.US)

    fun init(context: Context) {
        val log = File(context.filesDir, "diagnostics.log")
        // Kept short: the last half megabyte is all a fault ever needs.
        if (log.exists() && log.length() > 512 * 1024) {
            val tail = log.readText().takeLast(256 * 1024)
            log.writeText(tail)
        }
        file = log
    }

    fun startRun() = log("=== launch ===")

    fun log(message: String) {
        if (BuildConfig.DEBUG) Log.i("Kaona", message)
        val target = file ?: return
        val line = "${clock.format(Date())} $message\n"
        writer.execute { runCatching { target.appendText(line) } }
    }

    fun text(): String = file?.takeIf { it.exists() }?.readText().orEmpty()
}
