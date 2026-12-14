package com.lucasmoreau.kaona.app

import androidx.appcompat.app.AppCompatDelegate
import androidx.core.os.LocaleListCompat

/**
 * The app's language, chosen in Settings - English by default whatever the
 * phone's language, as on the iPhone. Android applies it to the whole app,
 * its permission requests included, and remembers it itself.
 */
/**
 * The suite's fifteen languages (kaona-os SUITE.md), each named in its own.
 * [tag] is the language's code, which names its table in assets/i18n;
 * [locale] is what the system is told - Simplified Chinese, and the Portuguese
 * of Brazil as on the iPhone.
 */
enum class AppLanguage(val tag: String, val label: String, val locale: String = tag) {
    ENGLISH("en", "English"),
    FRENCH("fr", "Français"),
    SPANISH("es", "Español"),
    GERMAN("de", "Deutsch"),
    ITALIAN("it", "Italiano"),
    PORTUGUESE("pt", "Português", "pt-BR"),
    DUTCH("nl", "Nederlands"),
    POLISH("pl", "Polski"),
    TURKISH("tr", "Türkçe"),
    RUSSIAN("ru", "Русский"),
    ARABIC("ar", "العربية"),
    SWEDISH("sv", "Svenska"),
    JAPANESE("ja", "日本語"),
    KOREAN("ko", "한국어"),
    CHINESE("zh", "简体中文", "zh-Hans");

    companion object {
        val current: AppLanguage
            get() {
                val locales = AppCompatDelegate.getApplicationLocales()
                val tag = if (locales.isEmpty) "en" else locales[0]?.language ?: "en"
                return entries.firstOrNull { it.tag == tag } ?: ENGLISH
            }

        fun apply(language: AppLanguage) {
            AppCompatDelegate.setApplicationLocales(LocaleListCompat.forLanguageTags(language.locale))
        }

        /** English on the first launch, before anyone has chosen. */
        fun applyAtLaunch() {
            if (AppCompatDelegate.getApplicationLocales().isEmpty) apply(ENGLISH)
        }
    }
}
