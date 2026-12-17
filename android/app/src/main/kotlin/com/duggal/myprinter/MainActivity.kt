package com.duggal.myprinter

import android.Manifest
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.Canvas
import android.graphics.Color
import android.graphics.Matrix
import android.graphics.Paint
import android.graphics.Typeface
import android.graphics.pdf.PdfRenderer
import android.net.Uri
import android.os.Build
import android.os.ParcelFileDescriptor
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.BufferedOutputStream
import java.io.File
import java.io.FileOutputStream
import java.io.OutputStream

/**
 * Bridges Dart to Android's built-in [PdfRenderer].
 *
 * Android has no Ghostscript or poppler. Rendering happens here and the raw
 * pixels are written straight to a file so Dart can encode them as PWG Raster
 * without shipping tens of megabytes over the method channel.
 */
class MainActivity : FlutterActivity() {
    private val channelName = "com.duggal.myprinter/pdf"
    private val NOTIFICATION_PERMISSION_REQUEST = 1001

    private var channel: MethodChannel? = null

    /// File delivered with the launch intent, consumed once by Dart.
    private var pendingFile: String? = null

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val methodChannel =
            MethodChannel(flutterEngine.dartExecutor.binaryMessenger, channelName)
        channel = methodChannel
        methodChannel.setMethodCallHandler { call, result ->
            @Suppress("UNCHECKED_CAST")
            val args = (call.arguments as? Map<*, *>) ?: emptyMap<Any, Any>()
            when (call.method) {
                "pageCount" -> runOffMain(result) { pageCount(args) }
                "preview" -> runOffMain(result) { renderPreview(args) }
                "renderPage" -> runOffMain(result) { renderPage(args) }
                "renderPagePwg" -> runOffMain(result) { renderPagePwg(args) }
                "startKeepAlive" -> {
                    startPrintKeepAlive(args)
                    result.success(null)
                }
                "stopKeepAlive" -> {
                    PrintKeepAliveService.stop(this)
                    result.success(null)
                }
                "getInitialFile" -> {
                    val file = pendingFile
                    pendingFile = null
                    result.success(file)
                }
                else -> result.notImplemented()
            }
        }

        // Launched via "Open with" or "Share"? Keep the file for Dart.
        pendingFile = extractIncomingFile(intent) ?: pendingFile
    }

    override fun onDestroy() {
        if (isFinishing) {
            PrintKeepAliveService.stop(this)
        }
        super.onDestroy()
    }

    private fun startPrintKeepAlive(args: Map<*, *>) {
        val title = args["title"] as? String ?: "Printing document"
        val text = args["text"] as? String
            ?: "Printing in progress — you can minimize the app"
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU &&
            checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            requestPermissions(
                arrayOf(Manifest.permission.POST_NOTIFICATIONS),
                NOTIFICATION_PERMISSION_REQUEST
            )
        }
        PrintKeepAliveService.start(this, title, text)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val file = extractIncomingFile(intent) ?: return
        val ch = channel
        if (ch != null) {
            ch.invokeMethod("incomingFile", file)
        } else {
            pendingFile = file
        }
    }

    /// Returns a readable file path for an ACTION_VIEW / ACTION_SEND intent.
    private fun extractIncomingFile(intent: Intent?): String? {
        if (intent == null) return null
        val uri = when (intent.action) {
            Intent.ACTION_VIEW -> intent.data
            Intent.ACTION_SEND -> {
                @Suppress("DEPRECATION")
                intent.getParcelableExtra(Intent.EXTRA_STREAM) as? Uri
            }
            else -> null
        } ?: return null
        return try {
            if (uri.scheme == "file") uri.path else copyUriToCache(uri)
        } catch (t: Throwable) {
            null
        }
    }

    /// Copies a content:// URI from another app into our cache directory.
    private fun copyUriToCache(uri: Uri): String? {
        val mime = contentResolver.getType(uri)
        var name = queryDisplayName(uri) ?: "shared_${System.currentTimeMillis()}"
        name = name.substringAfterLast('/')
            .replace(Regex("[^A-Za-z0-9._-]"), "_")
        if (!name.contains('.') && mime != null) {
            name += when (mime) {
                "application/pdf" -> ".pdf"
                "image/png" -> ".png"
                "image/jpeg" -> ".jpg"
                else -> ""
            }
        }
        val dir = File(cacheDir, "incoming").apply { mkdirs() }
        val out = File(dir, name)
        contentResolver.openInputStream(uri)?.use { input ->
            out.outputStream().use { output -> input.copyTo(output) }
        } ?: return null
        return out.absolutePath
    }

    private fun queryDisplayName(uri: Uri): String? {
        return try {
            contentResolver.query(
                uri,
                arrayOf(OpenableColumns.DISPLAY_NAME),
                null,
                null,
                null
            )?.use { cursor ->
                if (cursor.moveToFirst()) {
                    val index = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                    if (index >= 0) cursor.getString(index) else null
                } else {
                    null
                }
            }
        } catch (t: Throwable) {
            null
        }
    }

    private fun Map<*, *>.stringArg(key: String): String =
        this[key] as? String ?: throw IllegalArgumentException("Missing '$key'")

    private fun Map<*, *>.intArg(key: String): Int =
        (this[key] as? Number)?.toInt()
            ?: throw IllegalArgumentException("Missing '$key'")

    private fun <T> runOffMain(result: MethodChannel.Result, block: () -> T) {
        Thread {
            try {
                val value = block()
                runOnUiThread { result.success(value) }
            } catch (t: Throwable) {
                runOnUiThread {
                    result.error("android_pdf", t.message ?: t.toString(), null)
                }
            }
        }.start()
    }

    private fun pageCount(args: Map<*, *>): Int {
        val path = args.stringArg("path")
        val pfd = ParcelFileDescriptor.open(
            File(path),
            ParcelFileDescriptor.MODE_READ_ONLY
        )
        val renderer = PdfRenderer(pfd)
        try {
            return renderer.pageCount
        } finally {
            runCatching { renderer.close() }
            runCatching { pfd.close() }
        }
    }

    /// Draws "Page N" at the bottom-right, 20 pt from the edges, matching the
    /// desktop Ghostscript stamp. `dpi` is the rendered bitmap resolution.
    private fun drawPageLabel(bitmap: Bitmap, label: String?, dpi: Int) {
        if (label.isNullOrEmpty()) return
        val pointsToPx = dpi / 72f
        val paint = Paint(Paint.ANTI_ALIAS_FLAG).apply {
            color = Color.BLACK
            textSize = 9f * pointsToPx
            typeface = Typeface.create(Typeface.SANS_SERIF, Typeface.NORMAL)
        }
        val margin = 20f * pointsToPx
        val x = bitmap.width - margin - paint.measureText(label)
        Canvas(bitmap).drawText(label, x, bitmap.height - margin, paint)
    }

    private fun renderPreview(args: Map<*, *>): Boolean {
        val path = args.stringArg("path")
        val pageIndex = args.intArg("page") - 1
        val dpi = args.intArg("dpi")
        val outPath = args.stringArg("outPath")
        val label = args["label"] as? String

        val pfd = ParcelFileDescriptor.open(
            File(path),
            ParcelFileDescriptor.MODE_READ_ONLY
        )
        val renderer = PdfRenderer(pfd)
        try {
            val page = renderer.openPage(pageIndex)
            try {
                val scale = dpi / 72f
                val width = maxOf(1, (page.width * scale).toInt())
                val height = maxOf(1, (page.height * scale).toInt())
                val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
                try {
                    bitmap.eraseColor(Color.WHITE)
                    val matrix = Matrix()
                    matrix.setScale(
                        width.toFloat() / page.width,
                        height.toFloat() / page.height
                    )
                    page.render(bitmap, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
                    drawPageLabel(bitmap, label, dpi)
                    FileOutputStream(outPath).use { out ->
                        bitmap.compress(Bitmap.CompressFormat.PNG, 100, out)
                    }
                } finally {
                    bitmap.recycle()
                }
            } finally {
                runCatching { page.close() }
            }
        } finally {
            runCatching { renderer.close() }
            runCatching { pfd.close() }
        }
        return true
    }

    private fun renderPage(args: Map<*, *>): Map<String, Int> {
        val path = args.stringArg("path")
        val pageIndex = args.intArg("page") - 1
        val targetWidth = args.intArg("width")
        val targetHeight = args.intArg("height")
        val dpi = args.intArg("dpi")
        val grayscale = args["grayscale"] as? Boolean ?: false
        val label = args["label"] as? String
        val outPath = args.stringArg("outPath")

        val pfd = ParcelFileDescriptor.open(
            File(path),
            ParcelFileDescriptor.MODE_READ_ONLY
        )
        val renderer = PdfRenderer(pfd)
        try {
            val page = renderer.openPage(pageIndex)
            try {
                val bitmap = Bitmap.createBitmap(
                    targetWidth,
                    targetHeight,
                    Bitmap.Config.ARGB_8888
                )
                try {
                    bitmap.eraseColor(Color.WHITE)

                    // Fit the page inside the target bitmap, preserving aspect
                    // ratio, and centre it on white (like -dPDFFitPage).
                    val scale = minOf(
                        targetWidth.toFloat() / page.width,
                        targetHeight.toFloat() / page.height
                    )
                    val dx = (targetWidth - page.width * scale) / 2f
                    val dy = (targetHeight - page.height * scale) / 2f
                    val matrix = Matrix()
                    matrix.setScale(scale, scale)
                    matrix.postTranslate(dx, dy)
                    page.render(bitmap, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                    drawPageLabel(bitmap, label, dpi)

                    FileOutputStream(outPath).use { out ->
                        writePixels(bitmap, targetWidth, targetHeight, grayscale, out)
                    }
                } finally {
                    bitmap.recycle()
                }
            } finally {
                runCatching { page.close() }
            }
        } finally {
            runCatching { renderer.close() }
            runCatching { pfd.close() }
        }
        return mapOf("width" to targetWidth, "height" to targetHeight)
    }

    private fun renderPagePwg(args: Map<*, *>): Map<String, Int> {
        val path = args.stringArg("path")
        val pageIndex = args.intArg("page") - 1
        val targetWidth = args.intArg("width")
        val targetHeight = args.intArg("height")
        val dpi = args.intArg("dpi")
        val grayscale = args["grayscale"] as? Boolean ?: false
        val label = args["label"] as? String
        val outPath = args.stringArg("outPath")
        val header = args["header"] as? ByteArray
            ?: throw IllegalArgumentException("Missing 'header'")

        val pfd = ParcelFileDescriptor.open(
            File(path),
            ParcelFileDescriptor.MODE_READ_ONLY
        )
        val renderer = PdfRenderer(pfd)
        try {
            val page = renderer.openPage(pageIndex)
            try {
                val bitmap = Bitmap.createBitmap(
                    targetWidth,
                    targetHeight,
                    Bitmap.Config.ARGB_8888
                )
                try {
                    bitmap.eraseColor(Color.WHITE)
                    val scale = minOf(
                        targetWidth.toFloat() / page.width,
                        targetHeight.toFloat() / page.height
                    )
                    val dx = (targetWidth - page.width * scale) / 2f
                    val dy = (targetHeight - page.height * scale) / 2f
                    val matrix = Matrix()
                    matrix.setScale(scale, scale)
                    matrix.postTranslate(dx, dy)
                    page.render(bitmap, null, matrix, PdfRenderer.Page.RENDER_MODE_FOR_PRINT)
                    drawPageLabel(bitmap, label, dpi)

                    BufferedOutputStream(FileOutputStream(outPath), 64 * 1024).use { out ->
                        out.write(header)
                        writePwgRows(bitmap, targetWidth, targetHeight, grayscale, out)
                    }
                } finally {
                    bitmap.recycle()
                }
            } finally {
                runCatching { page.close() }
            }
        } finally {
            runCatching { renderer.close() }
            runCatching { pfd.close() }
        }
        return mapOf("width" to targetWidth, "height" to targetHeight)
    }

    /**
     * Encodes bitmap rows into PWG RLE (row repeat count + modified PackBits
     * pixel runs), matching Dart's `PwgEncoder`.
     */
    private fun writePwgRows(
        bitmap: Bitmap,
        width: Int,
        height: Int,
        grayscale: Boolean,
        out: OutputStream
    ) {
        val bpp = if (grayscale) 1 else 3
        val rowBytes = width * bpp
        val stripHeight = 32
        val pixels = IntArray(width * minOf(stripHeight, height))
        var cur = ByteArray(rowBytes)
        var next = ByteArray(rowBytes)
        val scratch = ByteArray(rowBytes + rowBytes / 128 + 8)
        var haveRow = false
        var runCount = 0

        fun emitRow(row: ByteArray, count: Int) {
            val encoded = encodeRow(row, rowBytes, bpp, scratch)
            out.write(count - 1)
            out.write(scratch, 0, encoded)
        }

        var y = 0
        while (y < height) {
            val rows = minOf(stripHeight, height - y)
            bitmap.getPixels(pixels, 0, width, 0, y, width, rows)
            var p = 0
            for (r in 0 until rows) {
                if (grayscale) {
                    for (x in 0 until width) {
                        val color = pixels[p++]
                        val rr = (color shr 16) and 0xFF
                        val gg = (color shr 8) and 0xFF
                        val bb = color and 0xFF
                        next[x] = ((rr * 299 + gg * 587 + bb * 114) / 1000).toByte()
                    }
                } else {
                    var o = 0
                    for (x in 0 until width) {
                        val color = pixels[p++]
                        next[o++] = ((color shr 16) and 0xFF).toByte()
                        next[o++] = ((color shr 8) and 0xFF).toByte()
                        next[o++] = (color and 0xFF).toByte()
                    }
                }

                if (!haveRow) {
                    val tmp = cur
                    cur = next
                    next = tmp
                    haveRow = true
                    runCount = 1
                } else if (cur.contentEquals(next)) {
                    runCount++
                    if (runCount == 256) {
                        emitRow(cur, runCount)
                        runCount = 0
                        haveRow = false
                    }
                } else {
                    emitRow(cur, runCount)
                    val tmp = cur
                    cur = next
                    next = tmp
                    runCount = 1
                }
            }
            y += rows
        }
        if (haveRow && runCount > 0) {
            emitRow(cur, runCount)
        }
    }

    private fun encodeRow(
        row: ByteArray,
        length: Int,
        bpp: Int,
        out: ByteArray
    ): Int {
        var written = 0
        var i = 0
        while (i < length) {
            var run = 1
            while (run < 128 &&
                i + run * bpp < length &&
                pixelEquals(row, i, i + run * bpp, bpp)
            ) {
                run++
            }
            if (run > 1) {
                out[written++] = (run - 1).toByte()
                for (k in 0 until bpp) {
                    out[written++] = row[i + k]
                }
                i += run * bpp
                continue
            }

            var count = 1
            while (count < 128 &&
                i + (count + 1) * bpp < length &&
                !pixelEquals(row, i + count * bpp, i + (count + 1) * bpp, bpp)
            ) {
                count++
            }
            out[written++] = (257 - count).toByte()
            val end = i + count * bpp
            for (p in i until end) {
                out[written++] = row[p]
            }
            i += count * bpp
        }
        return written
    }

    private fun pixelEquals(row: ByteArray, a: Int, b: Int, bpp: Int): Boolean {
        for (k in 0 until bpp) {
            if (row[a + k] != row[b + k]) return false
        }
        return true
    }

    /**
     * Writes the bitmap as raw RGB (3 bytes/pixel) or grayscale (1 byte/pixel)
     * rows, top to bottom, using a small strip buffer to keep memory flat.
     */
    private fun writePixels(
        bitmap: Bitmap,
        width: Int,
        height: Int,
        grayscale: Boolean,
        out: FileOutputStream
    ) {
        val bytesPerPixel = if (grayscale) 1 else 3
        val stripHeight = 64
        val pixels = IntArray(width * stripHeight)
        val buffer = ByteArray(width * stripHeight * bytesPerPixel)
        var y = 0
        while (y < height) {
            val rows = minOf(stripHeight, height - y)
            bitmap.getPixels(pixels, 0, width, 0, y, width, rows)
            var offset = 0
            val count = width * rows
            for (i in 0 until count) {
                val color = pixels[i]
                val r = (color shr 16) and 0xFF
                val g = (color shr 8) and 0xFF
                val b = color and 0xFF
                if (grayscale) {
                    buffer[offset++] = ((r * 299 + g * 587 + b * 114) / 1000).toByte()
                } else {
                    buffer[offset++] = r.toByte()
                    buffer[offset++] = g.toByte()
                    buffer[offset++] = b.toByte()
                }
            }
            out.write(buffer, 0, offset)
            y += rows
        }
    }
}
