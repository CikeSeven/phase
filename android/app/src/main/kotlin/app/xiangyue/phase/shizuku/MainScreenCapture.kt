package app.xiangyue.phase.shizuku

import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.Rect
import android.os.ParcelFileDescriptor
import android.os.SystemClock
import android.util.Log
import app.xiangyue.phase.vision.VisualFrame
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.UUID
import kotlin.math.roundToInt

/**
 * Cross-version main-screen capture using `/system/bin/screencap -p` inside the privileged process
 * (with shared PNG decode -> crop/scale -> JPEG encode pipeline for host fallback).
 *
 * Works across Android 8–17 without relying on hidden SurfaceControl signatures or Android 14+
 * AccessibilityService screenshot capabilities.
 */
internal object MainScreenCapture {
    private const val TAG = "MainScreenCapture"
    internal const val MAX_RAW_PNG_BYTES = 32 * 1024 * 1024
    private const val MAX_OUTPUT_IMAGE_BYTES = 4 * 1024 * 1024
    private const val JPEG_QUALITY = 85
    private const val MAX_EDGE_PX = 1568.0
    private const val CAPTURE_TIMEOUT_MS = 6000L

    suspend fun captureToFd(
        target: String,
        windowId: Int,
        windowBounds: Rect?,
        rotation: Int,
        output: ParcelFileDescriptor,
        checkpoint: suspend () -> Unit,
        onRawCaptured: () -> Unit = {},
    ): VisualFrame {
        checkpoint()
        val capStart = SystemClock.uptimeMillis()
        val rawPng = runScreencap(checkpoint)
        val capMs = SystemClock.uptimeMillis() - capStart
        // 原始帧缓冲区一抓取完立刻通知宿主恢复悬浮窗并播放收卷动效，避免等待后续图像压缩。
        runCatching { onRawCaptured() }
        checkpoint()
        val encStart = SystemClock.uptimeMillis()
        val (frame, encoded) = encodeJpeg(rawPng, target, windowId, windowBounds, rotation)
        val encMs = SystemClock.uptimeMillis() - encStart
        checkpoint()
        withContext(Dispatchers.IO) {
            ParcelFileDescriptor.AutoCloseOutputStream(output).use { stream ->
                stream.write(encoded)
                stream.flush()
            }
        }
        Log.i(TAG, "captureToFd ok capMs=$capMs encMs=$encMs raw=${rawPng.size} out=${encoded.size}")
        return frame
    }

    suspend fun encodeScreenshotToFile(
        rawPng: ByteArray,
        target: String,
        windowId: Int,
        windowBounds: Rect?,
        rotation: Int,
        destination: File,
        checkpoint: suspend () -> Unit,
    ): VisualFrame {
        checkpoint()
        val (frame, encoded) = encodeJpeg(rawPng, target, windowId, windowBounds, rotation)
        checkpoint()
        withContext(Dispatchers.IO) {
            destination.writeBytes(encoded)
        }
        return frame
    }

    private suspend fun encodeJpeg(
        rawPng: ByteArray,
        target: String,
        windowId: Int,
        windowBounds: Rect?,
        rotation: Int,
    ): Pair<VisualFrame, ByteArray> = withContext(Dispatchers.IO) {
        val decodeOptions = BitmapFactory.Options().apply {
            inPreferredConfig = Bitmap.Config.ARGB_8888
        }
        val fullBitmap = BitmapFactory.decodeByteArray(rawPng, 0, rawPng.size, decodeOptions)
            ?: throw MainScreenBlocked("screenshotFailed")
        var cropped: Bitmap? = null
        var scaled: Bitmap? = null
        var downscaled: Bitmap? = null
        try {
            val frameBounds = resolveCropBounds(
                bitmapWidth = fullBitmap.width,
                bitmapHeight = fullBitmap.height,
                windowBounds = windowBounds,
            )
            val source = if (frameBounds.left == 0 &&
                frameBounds.top == 0 &&
                frameBounds.width() == fullBitmap.width &&
                frameBounds.height() == fullBitmap.height
            ) {
                fullBitmap
            } else {
                Bitmap.createBitmap(
                    fullBitmap,
                    frameBounds.left,
                    frameBounds.top,
                    frameBounds.width(),
                    frameBounds.height(),
                ).also { cropped = it }
            }
            val factor = minOf(1.0, MAX_EDGE_PX / maxOf(source.width, source.height))
            var width = (source.width * factor).roundToInt().coerceAtLeast(1)
            var height = (source.height * factor).roundToInt().coerceAtLeast(1)
            val finalBitmap = if (width == source.width && height == source.height) {
                source
            } else {
                Bitmap.createScaledBitmap(source, width, height, true).also { scaled = it }
            }
            val primary = compressJpeg(finalBitmap)
            val encoded = if (primary.size <= MAX_OUTPUT_IMAGE_BYTES) {
                primary
            } else {
                val retryW = (width * 0.75).roundToInt().coerceAtLeast(1)
                val retryH = (height * 0.75).roundToInt().coerceAtLeast(1)
                val smaller = Bitmap.createScaledBitmap(finalBitmap, retryW, retryH, true)
                    .also { downscaled = it }
                val retryBytes = compressJpeg(smaller)
                if (retryBytes.size > MAX_OUTPUT_IMAGE_BYTES) {
                    throw MainScreenBlocked("screenshotTooLarge")
                }
                width = retryW
                height = retryH
                retryBytes
            }
            val frame = VisualFrame(
                id = UUID.randomUUID().toString(),
                packageName = target,
                windowId = windowId,
                left = frameBounds.left,
                top = frameBounds.top,
                screenWidth = frameBounds.width(),
                screenHeight = frameBounds.height(),
                imageWidth = width,
                imageHeight = height,
                rotation = rotation,
                capturedAt = System.currentTimeMillis(),
            )
            frame to encoded
        } finally {
            if (downscaled != null && downscaled !== scaled && downscaled !== cropped && downscaled !== fullBitmap) {
                downscaled?.recycle()
            }
            if (scaled != null && scaled !== cropped && scaled !== fullBitmap) scaled?.recycle()
            if (cropped != null && cropped !== fullBitmap) cropped?.recycle()
            fullBitmap.recycle()
        }
    }

    private fun compressJpeg(bitmap: Bitmap): ByteArray {
        val buffer = ByteArrayOutputStream()
        if (!bitmap.compress(Bitmap.CompressFormat.JPEG, JPEG_QUALITY, buffer)) {
            throw MainScreenBlocked("screenshotFailed")
        }
        return buffer.toByteArray().also { bytes ->
            if (bytes.isEmpty()) throw MainScreenBlocked("screenshotFailed")
        }
    }

    internal fun resolveCropBounds(
        bitmapWidth: Int,
        bitmapHeight: Int,
        windowBounds: Rect?,
    ): Rect {
        val rect = resolveCropRect(
            bitmapWidth = bitmapWidth,
            bitmapHeight = bitmapHeight,
            left = windowBounds?.left,
            top = windowBounds?.top,
            right = windowBounds?.right,
            bottom = windowBounds?.bottom,
        )
        return Rect(rect[0], rect[1], rect[2], rect[3])
    }

    internal fun resolveCropRect(
        bitmapWidth: Int,
        bitmapHeight: Int,
        left: Int?,
        top: Int?,
        right: Int?,
        bottom: Int?,
    ): IntArray {
        require(bitmapWidth > 0 && bitmapHeight > 0)
        if (left == null || top == null || right == null || bottom == null ||
            left >= right || top >= bottom
        ) {
            return intArrayOf(0, 0, bitmapWidth, bitmapHeight)
        }
        val clippedLeft = left.coerceIn(0, bitmapWidth)
        val clippedTop = top.coerceIn(0, bitmapHeight)
        val clippedRight = right.coerceIn(0, bitmapWidth)
        val clippedBottom = bottom.coerceIn(0, bitmapHeight)
        return if (clippedLeft < clippedRight && clippedTop < clippedBottom) {
            intArrayOf(clippedLeft, clippedTop, clippedRight, clippedBottom)
        } else {
            intArrayOf(0, 0, bitmapWidth, bitmapHeight)
        }
    }

    internal fun validateScreencapOutput(output: PrivilegedProcess.Output): ByteArray {
        if (output.timedOut) throw MainScreenBlocked("timeout")
        if (output.overflowed) throw MainScreenBlocked("screenshotTooLarge")
        if (output.exitCode != 0 || output.stdout.size < 24) {
            val errText = output.stderr.toString(Charsets.UTF_8).lowercase()
            Log.w(TAG, "screencap failed exit=${output.exitCode} bytes=${output.stdout.size}")
            if ("secure" in errText) throw MainScreenBlocked("secureWindow")
            throw MainScreenBlocked("screenshotFailed")
        }
        return output.stdout
    }

    private suspend fun runScreencap(checkpoint: suspend () -> Unit): ByteArray {
        val output = PrivilegedProcess.run(
            command = listOf("/system/bin/screencap", "-p"),
            timeoutMs = CAPTURE_TIMEOUT_MS,
            maxStdoutBytes = MAX_RAW_PNG_BYTES,
            checkpoint = checkpoint,
        )
        return validateScreencapOutput(output)
    }
}
