package com.photoupscaler.app

import android.content.ContentValues
import android.content.Context
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
import android.os.Environment
import android.provider.MediaStore
import android.provider.OpenableColumns
import androidx.exifinterface.media.ExifInterface
import kotlin.math.sqrt

/** Largest result we make, to stay inside phone memory. */
const val MAX_OUTPUT_PIXELS = 48_000_000L

/** Decodes upright (EXIF rotation applied), shrinking only if larger than [maxPixels]. */
fun decode(context: Context, uri: Uri, maxPixels: Long, onShrunk: () -> Unit = {}): Bitmap {
    val bitmap = ImageDecoder.decodeBitmap(ImageDecoder.createSource(context.contentResolver, uri)) { decoder, info, _ ->
        decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
        val pixels = info.size.width.toLong() * info.size.height
        if (pixels > maxPixels) {
            val k = sqrt(maxPixels.toDouble() / pixels)
            decoder.setTargetSize(
                (info.size.width * k).toInt().coerceAtLeast(1),
                (info.size.height * k).toInt().coerceAtLeast(1),
            )
            onShrunk()
        }
    }
    return if (bitmap.config == Bitmap.Config.ARGB_8888) bitmap else bitmap.copy(Bitmap.Config.ARGB_8888, false)
}

/** Size from the file's header, without decoding it. Null if it cannot be read. */
fun pixelCount(context: Context, uri: Uri): Long? = runCatching {
    val bounds = BitmapFactory.Options().apply { inJustDecodeBounds = true }
    context.contentResolver.openInputStream(uri)!!.use { BitmapFactory.decodeStream(it, null, bounds) }
    (bounds.outWidth.toLong() * bounds.outHeight).takeIf { bounds.outWidth > 0 && bounds.outHeight > 0 }
}.getOrNull()

fun displayName(context: Context, uri: Uri): String {
    val name = runCatching {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    }.getOrNull()
    return name ?: uri.lastPathSegment ?: "photo"
}

private val exifTags = listOf(
    ExifInterface.TAG_DATETIME, ExifInterface.TAG_DATETIME_ORIGINAL, ExifInterface.TAG_DATETIME_DIGITIZED,
    ExifInterface.TAG_OFFSET_TIME, ExifInterface.TAG_OFFSET_TIME_ORIGINAL,
    ExifInterface.TAG_MAKE, ExifInterface.TAG_MODEL, ExifInterface.TAG_LENS_MODEL,
    ExifInterface.TAG_F_NUMBER, ExifInterface.TAG_EXPOSURE_TIME, ExifInterface.TAG_PHOTOGRAPHIC_SENSITIVITY,
    ExifInterface.TAG_FOCAL_LENGTH, ExifInterface.TAG_FLASH, ExifInterface.TAG_WHITE_BALANCE,
    ExifInterface.TAG_GPS_LATITUDE, ExifInterface.TAG_GPS_LATITUDE_REF,
    ExifInterface.TAG_GPS_LONGITUDE, ExifInterface.TAG_GPS_LONGITUDE_REF,
    ExifInterface.TAG_GPS_ALTITUDE, ExifInterface.TAG_GPS_ALTITUDE_REF,
)

/** Saves into Pictures/PhotoUpscaler and copies the source's photo details. */
fun save(context: Context, bitmap: Bitmap, source: Uri, sourceName: String, scale: Int, png: Boolean): Uri {
    val resolver = context.contentResolver
    val values = ContentValues().apply {
        put(MediaStore.Images.Media.DISPLAY_NAME, "${sourceName.substringBeforeLast('.')}_x$scale.${if (png) "png" else "jpg"}")
        put(MediaStore.Images.Media.MIME_TYPE, if (png) "image/png" else "image/jpeg")
        put(MediaStore.Images.Media.RELATIVE_PATH, "${Environment.DIRECTORY_PICTURES}/PhotoUpscaler")
        put(MediaStore.Images.Media.IS_PENDING, 1)
    }
    val target = resolver.insert(MediaStore.Images.Media.EXTERNAL_CONTENT_URI, values)
        ?: error("Android refused to create the file")
    try {
        resolver.openOutputStream(target)!!.use {
            val format = if (png) Bitmap.CompressFormat.PNG else Bitmap.CompressFormat.JPEG
            check(bitmap.compress(format, 95, it)) { "Could not write the image" }
        }
        // Details are a bonus: a source without them (or an unreadable one) must not fail the save.
        runCatching {
            val from = resolver.openInputStream(source)!!.use { ExifInterface(it) }
            val present = exifTags.mapNotNull { tag -> from.getAttribute(tag)?.let { tag to it } }
            if (present.isNotEmpty()) {
                resolver.openFileDescriptor(target, "rw")!!.use { fd ->
                    val to = ExifInterface(fd.fileDescriptor)
                    present.forEach { (tag, value) -> to.setAttribute(tag, value) }
                    to.setAttribute(ExifInterface.TAG_ORIENTATION, ExifInterface.ORIENTATION_NORMAL.toString())
                    to.saveAttributes()
                }
            }
        }
        resolver.update(target, ContentValues().apply { put(MediaStore.Images.Media.IS_PENDING, 0) }, null, null)
        return target
    } catch (e: Throwable) {
        resolver.delete(target, null, null)
        throw e
    }
}
