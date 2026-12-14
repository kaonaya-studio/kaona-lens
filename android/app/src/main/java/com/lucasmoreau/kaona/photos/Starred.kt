package com.lucasmoreau.kaona.photos

import android.content.Context
import android.content.SharedPreferences
import androidx.core.content.edit

/**
 * Lens's own favourites: the star in the viewer. A list kept by the app and
 * nowhere else - nothing is written to the media library and no permission is
 * asked - to find again the photographs (and their looks) one liked, in Lens.
 * The heart beside it is the library's favourite ([Favorites]).
 *
 * In a preferences file of its own, not Prefs' "kaona": the account copies
 * those settings (AccountSync), and this list stays on the phone. So do the
 * heart's consent and, in debug builds, the star's gesture.
 */
object Starred {
    private const val IDS = "starred"

    private fun prefs(context: Context): SharedPreferences =
        context.getSharedPreferences("lens-local", Context.MODE_PRIVATE)

    fun contains(context: Context, id: String): Boolean =
        prefs(context).getStringSet(IDS, emptySet())!!.contains(id)

    fun set(context: Context, id: String, on: Boolean) {
        val ids = prefs(context).getStringSet(IDS, emptySet())!!.toMutableSet()
        if (on) ids.add(id) else ids.remove(id)
        prefs(context).edit { putStringSet(IDS, ids) }
    }

    /** Whether the heart may write to the library: asked once, in a sentence, on its first tap. Refused, only the star stays. */
    enum class Consent { UNASKED, ALLOWED, REFUSED }

    fun heartConsent(context: Context): Consent =
        prefs(context).getString("heartConsent", null)?.let { runCatching { Consent.valueOf(it) }.getOrNull() } ?: Consent.UNASKED

    fun setHeartConsent(context: Context, consent: Consent) = prefs(context).edit { putString("heartConsent", consent.name) }

    /**
     * The star's gesture: `check`, the star drawn like the check mark -
     * chosen by Lucas on 30/11 over the kit's `like` without its sound. Debug
     * builds can still switch it with a long press on the star.
     */
    fun checkGesture(context: Context): Boolean = prefs(context).getBoolean("starCheck", true)

    fun setCheckGesture(context: Context, on: Boolean) = prefs(context).edit { putBoolean("starCheck", on) }
}
