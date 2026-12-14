package com.lucasmoreau.kaona.app

import android.content.Context

/**
 * The interface's words, keyed by their English as on the iPhone - whose
 * French table is bundled as it is, so the two apps say the same things the
 * same way. Strings only Android has are in a second, smaller table.
 *
 * `t("Close")` is the word; `f("%lld photos", 3)` fills a template, taking
 * the iPhone's placeholders (%@, %lld, %d, %.1f and their numbered forms).
 */
object L {
    private var words: Map<String, String> = emptyMap()
    private var loaded: AppLanguage? = null
    private lateinit var appContext: Context

    fun init(context: Context) {
        appContext = context.applicationContext
        load(AppLanguage.current)
    }

    /**
     * The table of [language]: i18n/<tag>.strings, plus i18n/<tag>-android.strings
     * where Android has words of its own. English is the keys themselves.
     */
    private fun load(language: AppLanguage) {
        loaded = language
        if (language == AppLanguage.ENGLISH) {
            words = emptyMap()
            return
        }
        val merged = HashMap<String, String>()
        for (name in listOf("i18n/${language.tag}.strings", "i18n/${language.tag}-android.strings")) {
            runCatching {
                val text = appContext.assets.open(name).bufferedReader().use { it.readText() }
                merged.putAll(parse(text))
            }.onFailure { if (it !is java.io.FileNotFoundException) Diagnostics.log("i18n: $name - ${it.message}") }
        }
        words = merged
    }

    /** The table of the language in use, read again when it has changed. */
    private fun table(): Map<String, String> {
        val current = AppLanguage.current
        if (current != loaded && ::appContext.isInitialized) load(current)
        return words
    }

    val isFrench: Boolean get() = AppLanguage.current == AppLanguage.FRENCH

    /** The language in use, for formatting numbers and dates the way it writes them. */
    val locale: java.util.Locale get() = java.util.Locale.forLanguageTag(AppLanguage.current.locale)

    fun t(english: String): String = table()[english] ?: english

    fun f(english: String, vararg args: Any?): String = fill(t(english), args)

    private val ENTRY = Regex("^\"((?:[^\"\\\\]|\\\\.)*)\"\\s*=\\s*\"((?:[^\"\\\\]|\\\\.)*)\";")

    private fun parse(text: String): Map<String, String> {
        val out = HashMap<String, String>()
        for (line in text.lineSequence()) {
            val match = ENTRY.find(line.trim()) ?: continue
            out[unescape(match.groupValues[1])] = unescape(match.groupValues[2])
        }
        return out
    }

    private fun unescape(value: String): String {
        val out = StringBuilder(value.length)
        var i = 0
        while (i < value.length) {
            val c = value[i]
            if (c == '\\' && i + 1 < value.length) {
                when (val next = value[i + 1]) {
                    'n' -> out.append('\n')
                    't' -> out.append('\t')
                    else -> out.append(next)
                }
                i += 2
            } else {
                out.append(c)
                i++
            }
        }
        return out.toString()
    }

    private val PLACEHOLDER = Regex("%(?:(\\d+)\\$)?(@|lld|ld|d|i|(?:\\.\\d+)?f|%)")

    private fun fill(template: String, args: Array<out Any?>): String {
        var next = 0
        return PLACEHOLDER.replace(template) { match ->
            val kind = match.groupValues[2]
            if (kind == "%") return@replace "%"
            val index = match.groupValues[1].toIntOrNull()?.minus(1) ?: next++
            val arg = args.getOrNull(index)
            when {
                kind.endsWith("f") && arg is Number -> {
                    val digits = kind.removePrefix(".").removeSuffix("f").toIntOrNull() ?: 6
                    String.format(locale, "%.${digits}f", arg.toDouble())
                }
                else -> arg?.toString() ?: ""
            }
        }
    }
}
