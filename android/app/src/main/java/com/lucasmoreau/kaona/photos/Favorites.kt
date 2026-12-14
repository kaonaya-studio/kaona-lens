package com.lucasmoreau.kaona.photos

import android.app.PendingIntent
import android.content.ContentValues
import android.content.Context
import android.net.Uri
import android.os.Build
import android.provider.MediaStore
import com.lucasmoreau.kaona.app.Diagnostics

/**
 * A photograph's favourite, in the media library itself (MediaStore's
 * IS_FAVORITE, Android 11 and later): the one the phone's own gallery shows,
 * so there is one list of favourites, not a second one kept by this app - as
 * on the iPhone, where it is the Photos favourite.
 */
object Favorites {
    /** Whether it is a favourite; null where that cannot be known (Android 10, no access), and then no heart is shown. */
    fun isFavorite(context: Context, uri: Uri): Boolean? {
        if (Build.VERSION.SDK_INT < 30) return null
        return runCatching {
            context.contentResolver.query(uri, arrayOf(MediaStore.MediaColumns.IS_FAVORITE), null, null, null)?.use {
                if (it.moveToFirst()) it.getInt(0) == 1 else null
            }
        }.onFailure { Diagnostics.log("favorite: cannot read - ${it.message}") }.getOrNull()
    }

    /**
     * Sets it directly - which the library allows for photographs this app
     * wrote - and says whether that worked. Main thread not required.
     */
    fun set(context: Context, uri: Uri, on: Boolean): Boolean {
        if (Build.VERSION.SDK_INT < 30) return false
        return runCatching {
            val values = ContentValues().apply { put(MediaStore.MediaColumns.IS_FAVORITE, if (on) 1 else 0) }
            context.contentResolver.update(uri, values, null, null) > 0
        }.onFailure { Diagnostics.log("favorite: cannot set directly - ${it.message}") }.getOrDefault(false)
    }

    /**
     * For a photograph that is not this app's any more (reinstalled, moved):
     * Android asks the person, as it does to delete one.
     */
    fun request(context: Context, uri: Uri, on: Boolean): PendingIntent? {
        if (Build.VERSION.SDK_INT < 30) return null
        return runCatching { MediaStore.createFavoriteRequest(context.contentResolver, listOf(uri), on) }
            .onFailure { Diagnostics.log("favorite: no request - ${it.message}") }.getOrNull()
    }
}
