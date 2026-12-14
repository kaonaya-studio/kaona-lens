package com.lucasmoreau.kaona.photos

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.location.Location
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import androidx.exifinterface.media.ExifInterface
import java.io.ByteArrayInputStream
import java.io.ByteArrayOutputStream
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** What the shutter writes - the iPhone's four save options. */
data class SaveOptions(
    /** The photograph with no look: the DNG when RAW is on, else a full-quality neutral render. */
    val neutral: Boolean,
    /** The look at everyday quality. */
    val looked: Boolean,
    /** The look at full quality. */
    val full: Boolean,
    /** A light JPEG. */
    val compressed: Boolean,
) {
    val isEmpty get() = !neutral && !looked && !full && !compressed
}

/**
 * Files photographs in DCIM/Kaona, carrying over what the camera wrote about
 * the exposure. The pixels were turned upright before grading, so the
 * orientation tag says so rather than repeating the sensor's.
 */
object PhotoSaver {
    class Saved(val photograph: Uri, val neutral: Uri?)

    fun saveStill(
        context: Context,
        neutral: Bitmap,
        graded: Bitmap,
        cameraJpeg: ByteArray?,
        options: SaveOptions,
        quality: Float,
        location: Location?,
        rawSaved: Uri? = null,
    ): Saved {
        check(!options.isEmpty || rawSaved != null) { "nothing selected" }
        val stamp = SimpleDateFormat("yyyyMMdd_HHmmss_SSS", Locale.US).format(Date())
        var neutralUri: Uri? = rawSaved
        val written = ArrayList<Uri>()
        rawSaved?.let { written += it }
        // Neutral first, as on the iPhone, so the photograph is always the last.
        if (options.neutral && rawSaved == null) {
            neutralUri = saveBitmap(context, neutral, "KAONA_${stamp}_N", (quality * 100).toInt(), cameraJpeg, location)
            written += neutralUri
        }
        if (options.looked) written += saveBitmap(context, graded, "KAONA_${stamp}_L", 85, cameraJpeg, location)
        if (options.full) written += saveBitmap(context, graded, "KAONA_$stamp", (quality * 100).toInt(), cameraJpeg, location)
        if (options.compressed) {
            val small = scaled(graded, 2048)
            written += saveBitmap(context, small, "KAONA_${stamp}_C", 70, cameraJpeg, location)
            if (small !== graded) small.recycle()
        }
        // The last thing written is the photograph, as on the iPhone: the graded
        // file when there is one, the neutral when only that was asked for.
        return Saved(written.last(), neutralUri)
    }

    fun saveBitmap(
        context: Context,
        bitmap: Bitmap,
        name: String,
        quality: Int,
        cameraJpeg: ByteArray?,
        location: Location?,
    ): Uri {
        val bytes = ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, quality.coerceIn(40, 100), it) }
            .toByteArray()
        return insert(context, "$name.jpg", "image/jpeg") { resolver, uri ->
            resolver.openOutputStream(uri)!!.use { it.write(bytes) }
            resolver.openFileDescriptor(uri, "rw")!!.use { descriptor ->
                val exif = ExifInterface(descriptor.fileDescriptor)
                if (cameraJpeg != null) {
                    val source = ExifInterface(ByteArrayInputStream(cameraJpeg))
                    for (tag in CARRIED) source.getAttribute(tag)?.let { exif.setAttribute(tag, it) }
                }
                exif.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
                exif.setAttribute(ExifInterface.TAG_SOFTWARE, "Kaona")
                if (location != null) exif.setGpsInfo(location)
                exif.saveAttributes()
            }
        }
    }

    /** A pending library entry, filled by [fill] and published only when complete. */
    fun insert(context: Context, displayName: String, mime: String, fill: (android.content.ContentResolver, Uri) -> Unit): Uri {
        val values = ContentValues().apply {
            put(MediaStore.Images.Media.DISPLAY_NAME, displayName)
            put(MediaStore.Images.Media.MIME_TYPE, mime)
            // The demo's in an album of their own, removed in one go afterwards.
            put(MediaStore.Images.Media.RELATIVE_PATH,
                "${Environment.DIRECTORY_DCIM}/" + if (com.lucasmoreau.kaona.app.Demo.isOn) "Kaona Demo" else "Kaona")
            put(MediaStore.Images.Media.IS_PENDING, 1)
        }
        val resolver = context.contentResolver
        val collection = MediaStore.Images.Media.getContentUri(MediaStore.VOLUME_EXTERNAL_PRIMARY)
        val uri = resolver.insert(collection, values) ?: error("MediaStore refused a new photo")
        try {
            fill(resolver, uri)
            values.clear()
            values.put(MediaStore.Images.Media.IS_PENDING, 0)
            resolver.update(uri, values, null, null)
            return uri
        } catch (e: Exception) {
            resolver.delete(uri, null, null)
            throw e
        }
    }

    fun scaled(bitmap: Bitmap, maxEdge: Int): Bitmap {
        val long = maxOf(bitmap.width, bitmap.height)
        if (long <= maxEdge) return bitmap
        val scale = maxEdge.toFloat() / long
        return Bitmap.createScaledBitmap(bitmap, (bitmap.width * scale).toInt().coerceAtLeast(1),
            (bitmap.height * scale).toInt().coerceAtLeast(1), true)
    }

    fun jpeg(bitmap: Bitmap, quality: Int): ByteArray =
        ByteArrayOutputStream().also { bitmap.compress(Bitmap.CompressFormat.JPEG, quality, it) }.toByteArray()

    /**
     * An edit, as a new photograph - with what the camera wrote about the
     * exposure carried over from the photograph it was made from, [exifFrom],
     * when that can still be read.
     */
    fun saveEdit(context: Context, bitmap: Bitmap, quality: Int, exifFrom: Uri?): Uri {
        val name = "KAONA_" + SimpleDateFormat("yyyyMMdd_HHmmss_SSS", Locale.US).format(Date())
        val bytes = jpeg(bitmap, quality.coerceIn(40, 100))
        return insert(context, "$name.jpg", "image/jpeg") { resolver, uri ->
            resolver.openOutputStream(uri)!!.use { it.write(bytes) }
            carryExif(context, uri, exifFrom)
        }
    }

    /**
     * An earlier edit rewritten where it is: one photograph, not a new copy
     * each time it is touched. Throws when the photograph is no longer this
     * app's to change - after a reinstall, say.
     */
    fun replace(context: Context, uri: Uri, bitmap: Bitmap, quality: Int, exifFrom: Uri?) {
        val bytes = jpeg(bitmap, quality.coerceIn(40, 100))
        context.contentResolver.openOutputStream(uri, "wt")!!.use { it.write(bytes) }
        carryExif(context, uri, exifFrom)
    }

    private fun carryExif(context: Context, target: Uri, from: Uri?) {
        context.contentResolver.openFileDescriptor(target, "rw")!!.use { descriptor ->
            val exif = ExifInterface(descriptor.fileDescriptor)
            if (from != null) {
                runCatching {
                    context.contentResolver.openInputStream(from)?.use { input ->
                        val source = ExifInterface(input)
                        // Where it was taken only while Save location is on, as at the shutter.
                        val tags = if (com.lucasmoreau.kaona.app.Prefs.location) CARRIED + GPS else CARRIED
                        for (tag in tags) source.getAttribute(tag)?.let { exif.setAttribute(tag, it) }
                    }
                }
            }
            exif.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
            exif.setAttribute(ExifInterface.TAG_SOFTWARE, "Kaona")
            exif.saveAttributes()
        }
    }

    private val GPS = listOf(
        ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF,
        ExifInterface.TAG_GPS_LONGITUDE, ExifInterface.TAG_GPS_LONGITUDE_REF,
        ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF,
        ExifInterface.TAG_GPS_TIMESTAMP, ExifInterface.TAG_GPS_DATESTAMP,
    )

    private val CARRIED = listOf(
        ExifInterface.TAG_DATETIME, ExifInterface.TAG_DATETIME_ORIGINAL, ExifInterface.TAG_DATETIME_DIGITIZED,
        ExifInterface.TAG_OFFSET_TIME, ExifInterface.TAG_OFFSET_TIME_ORIGINAL, ExifInterface.TAG_OFFSET_TIME_DIGITIZED,
        ExifInterface.TAG_SUBSEC_TIME, ExifInterface.TAG_SUBSEC_TIME_ORIGINAL, ExifInterface.TAG_SUBSEC_TIME_DIGITIZED,
        ExifInterface.TAG_MAKE, ExifInterface.TAG_MODEL, ExifInterface.TAG_LENS_MAKE, ExifInterface.TAG_LENS_MODEL,
        ExifInterface.TAG_EXPOSURE_TIME, ExifInterface.TAG_F_NUMBER, ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
        ExifInterface.TAG_EXPOSURE_BIAS_VALUE, ExifInterface.TAG_EXPOSURE_PROGRAM, ExifInterface.TAG_METERING_MODE,
        ExifInterface.TAG_FOCAL_LENGTH, ExifInterface.TAG_FOCAL_LENGTH_IN_35MM_FILM, ExifInterface.TAG_FLASH,
        ExifInterface.TAG_WHITE_BALANCE, ExifInterface.TAG_APERTURE_VALUE, ExifInterface.TAG_SHUTTER_SPEED_VALUE,
    )
}
