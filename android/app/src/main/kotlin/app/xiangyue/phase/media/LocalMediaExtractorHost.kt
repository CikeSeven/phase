package app.xiangyue.phase.media

import android.content.Context
import android.graphics.Bitmap
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMetadataRetriever
import android.os.Build
import app.xiangyue.phase.bridge.media.FlutterError
import app.xiangyue.phase.bridge.media.MediaExtractHostApi
import app.xiangyue.phase.bridge.media.NativeExtractedFrame
import app.xiangyue.phase.bridge.media.NativeTranscodedAudio
import app.xiangyue.phase.bridge.media.NativeVideoMetadata
import app.xiangyue.phase.bridge.media.NativeVideoReadRequest
import app.xiangyue.phase.bridge.media.NativeVideoReadResponse
import app.xiangyue.phase.files.AllowedLocalFiles
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.BufferedOutputStream
import java.io.ByteArrayOutputStream
import java.io.File
import java.io.FileOutputStream
import java.nio.ByteOrder
import kotlin.math.ceil
import kotlin.math.max
import kotlin.math.min
import kotlin.math.roundToInt
import kotlin.math.roundToLong

/**
 * Android 原生本地音视频元数据探测、按区间抽帧/抽音与 WAV 转码宿主。
 *
 * 职责边界：
 * - 输入：Flutter [MediaExtractHostApi] 请求（仅限 [AllowedLocalFiles] 允许路径，输出落盘于应用 cacheDir）；
 * - 输出：视频展示元数据、带时间戳的 JPEG 帧文件、24 kHz 单声道 PCM16 WAV 音频文件；
 * - 副作用：在调用方提供的 cacheDir 子目录中写出临时帧/音频文件，由 Dart 侧登记为会话产物后清理。
 */
class LocalMediaExtractorHost(
    private val context: Context,
) : MediaExtractHostApi {

    override suspend fun probeVideoMetadata(path: String): NativeVideoMetadata =
        withContext(Dispatchers.IO) {
            val file = AllowedLocalFiles.resolve(context, path)
                ?: throw FlutterError("not_found", "无法读取视频文件或路径不在允许范围内", null)
            probeVideoMetadataSync(file)
        }

    override suspend fun extractVideoSegment(
        request: NativeVideoReadRequest,
    ): NativeVideoReadResponse = withContext(Dispatchers.IO) {
        val file = AllowedLocalFiles.resolve(context, request.path)
            ?: return@withContext NativeVideoReadResponse(
                frames = emptyList(),
                errorMessage = "Choose an existing local video file.",
            )
        val outDir = resolveCacheOutputDir(request.outputDir)
            ?: return@withContext NativeVideoReadResponse(
                frames = emptyList(),
                errorMessage = "Output directory must reside inside app cacheDir.",
            )
        val meta = try {
            probeVideoMetadataSync(file)
        } catch (e: FlutterError) {
            return@withContext NativeVideoReadResponse(
                frames = emptyList(),
                errorMessage = e.message ?: "Cannot decode video metadata.",
            )
        }
        val start = request.startSeconds
        val end = min(request.endSeconds, meta.durationSeconds)
        if (!start.isFinite() || !end.isFinite() || start < 0.0 || start >= end) {
            return@withContext NativeVideoReadResponse(
                frames = emptyList(),
                errorMessage = "Choose a nonempty interval inside the video.",
            )
        }

        val extractedFrames = mutableListOf<NativeExtractedFrame>()
        if (request.includeFrames) {
            val fps = request.fps ?: 1.0
            if (!fps.isFinite() || fps <= 0.0) {
                return@withContext NativeVideoReadResponse(
                    frames = emptyList(),
                    errorMessage = "Choose a positive frame rate.",
                )
            }
            val displayWidth = meta.width.toInt()
            val displayHeight = meta.height.toInt()
            val cropX = request.cropX?.toInt() ?: 0
            val cropY = request.cropY?.toInt() ?: 0
            val cropW = request.cropWidth?.toInt() ?: displayWidth
            val cropH = request.cropHeight?.toInt() ?: displayHeight
            if (cropX < 0 || cropY < 0 || cropW <= 0 || cropH <= 0 ||
                cropX + cropW > displayWidth || cropY + cropH > displayHeight
            ) {
                return@withContext NativeVideoReadResponse(
                    frames = emptyList(),
                    errorMessage = "Choose a crop inside the display dimensions.",
                )
            }
            val targetW = request.targetWidth?.toInt() ?: cropW
            val targetH = request.targetHeight?.toInt() ?: cropH
            if (targetW <= 0 || targetH <= 0) {
                return@withContext NativeVideoReadResponse(
                    frames = emptyList(),
                    errorMessage = "Choose positive frame dimensions.",
                )
            }
            val limit = request.maxFrames.toInt().coerceIn(1, MAX_VIDEO_FRAMES)
            val frameError = extractFramesSync(
                file = file,
                outDir = outDir,
                startSeconds = start,
                endSeconds = end,
                fps = fps,
                displayWidth = displayWidth,
                displayHeight = displayHeight,
                cropX = cropX,
                cropY = cropY,
                cropW = cropW,
                cropH = cropH,
                targetW = targetW,
                targetH = targetH,
                maxFrames = limit,
                outFrames = extractedFrames,
            )
            if (frameError != null) {
                return@withContext NativeVideoReadResponse(
                    frames = emptyList(),
                    errorMessage = frameError,
                )
            }
            if (extractedFrames.isEmpty()) {
                return@withContext NativeVideoReadResponse(
                    frames = emptyList(),
                    errorMessage = "No frame falls inside this interval. Try a wider interval.",
                )
            }
        }

        var audioPath: String? = null
        var audioStartSeconds: Double? = null
        var audioByteLength: Long? = null
        if (request.includeAudio && meta.hasAudio) {
            val outWav = File(outDir, "audio.wav")
            val audioResult = decodeAudioToMono24kWav(
                file = file,
                outputFile = outWav,
                startSeconds = start,
                endSeconds = end,
            )
            if (audioResult.errorMessage != null) {
                if (!request.includeFrames) {
                    return@withContext NativeVideoReadResponse(
                        frames = emptyList(),
                        errorMessage = audioResult.errorMessage,
                    )
                }
            } else if (audioResult.byteLength > 0L) {
                audioPath = outWav.absolutePath
                audioStartSeconds = start
                audioByteLength = audioResult.byteLength
            }
        } else if (request.includeAudio && !request.includeFrames && !meta.hasAudio) {
            return@withContext NativeVideoReadResponse(
                frames = emptyList(),
                errorMessage = "This video has no audio track.",
            )
        }

        NativeVideoReadResponse(
            frames = extractedFrames,
            audioPath = audioPath,
            audioStartSeconds = audioStartSeconds,
            audioByteLength = audioByteLength,
        )
    }

    override suspend fun transcodeAudioToWav(
        path: String,
        outputPath: String,
    ): NativeTranscodedAudio = withContext(Dispatchers.IO) {
        val file = AllowedLocalFiles.resolve(context, path)
            ?: return@withContext NativeTranscodedAudio(
                filePath = "",
                byteLength = 0L,
                errorMessage = "音频文件不存在或不在允许范围内",
            )
        val outFile = resolveCacheOutputFile(outputPath)
            ?: return@withContext NativeTranscodedAudio(
                filePath = "",
                byteLength = 0L,
                errorMessage = "输出路径必须位于应用缓存目录内",
            )
        outFile.parentFile?.mkdirs()
        val result = decodeAudioToMono24kWav(
            file = file,
            outputFile = outFile,
            startSeconds = 0.0,
            endSeconds = null,
        )
        NativeTranscodedAudio(
            filePath = if (result.errorMessage == null) outFile.absolutePath else "",
            byteLength = result.byteLength,
            durationSeconds = result.durationSeconds,
            errorMessage = result.errorMessage,
        )
    }

    private fun probeVideoMetadataSync(file: File): NativeVideoMetadata {
        val retriever = MediaMetadataRetriever()
        var durationSeconds = 0.0
        var rawWidth = 0
        var rawHeight = 0
        var rotation = 0
        var hasAudio = false
        var captureFps = 0.0
        var frameCount = 0L

        try {
            retriever.setDataSource(file.absolutePath)
            val durMs = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            if (durMs > 0L) durationSeconds = durMs / 1000.0
            rawWidth = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull() ?: 0
            rawHeight = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull() ?: 0
            rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
            hasAudio = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_HAS_AUDIO) != null
            captureFps = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_CAPTURE_FRAMERATE)
                ?.toDoubleOrNull() ?: 0.0
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                frameCount = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_FRAME_COUNT)
                    ?.toLongOrNull() ?: 0L
            }
        } catch (_: Throwable) {
            // 继续尝试 MediaExtractor 补全。
        } finally {
            runCatching { retriever.release() }
        }

        var trackFps = 0.0
        var hasVideoTrack = false
        val extractor = MediaExtractor()
        try {
            extractor.setDataSource(file.absolutePath)
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME).orEmpty()
                if (mime.startsWith("video/") && !hasVideoTrack) {
                    hasVideoTrack = true
                    if (rawWidth <= 0 && fmt.containsKey(MediaFormat.KEY_WIDTH)) {
                        rawWidth = fmt.getInteger(MediaFormat.KEY_WIDTH)
                    }
                    if (rawHeight <= 0 && fmt.containsKey(MediaFormat.KEY_HEIGHT)) {
                        rawHeight = fmt.getInteger(MediaFormat.KEY_HEIGHT)
                    }
                    if (durationSeconds <= 0.0 && fmt.containsKey(MediaFormat.KEY_DURATION)) {
                        val us = fmt.getLong(MediaFormat.KEY_DURATION)
                        if (us > 0L) durationSeconds = us / 1_000_000.0
                    }
                    trackFps = readTrackFrameRate(fmt)
                } else if (mime.startsWith("audio/")) {
                    hasAudio = true
                }
            }
        } catch (_: Throwable) {
            // 保留 retriever 探测到的元数据。
        } finally {
            runCatching { extractor.release() }
        }

        if (!hasVideoTrack && (rawWidth <= 0 || rawHeight <= 0)) {
            throw FlutterError("invalid_video", "The file has no decodable video stream.", null)
        }
        if (durationSeconds <= 0.0 || rawWidth <= 0 || rawHeight <= 0) {
            throw FlutterError(
                "invalid_video",
                "The file needs a duration and valid dimensions.",
                null,
            )
        }
        val normalizedRotation = ((rotation % 360) + 360) % 360
        val displayWidth = if (normalizedRotation == 90 || normalizedRotation == 270) rawHeight else rawWidth
        val displayHeight = if (normalizedRotation == 90 || normalizedRotation == 270) rawWidth else rawHeight
        val sourceFps = when {
            trackFps > 0.0 -> trackFps
            captureFps > 0.0 -> captureFps
            frameCount > 0L && durationSeconds > 0.0 -> frameCount / durationSeconds
            else -> 30.0
        }
        return NativeVideoMetadata(
            durationSeconds = durationSeconds,
            width = displayWidth.toLong(),
            height = displayHeight.toLong(),
            sourceFps = sourceFps,
            hasAudio = hasAudio,
        )
    }

    private fun readTrackFrameRate(format: MediaFormat): Double {
        if (!format.containsKey(MediaFormat.KEY_FRAME_RATE)) return 0.0
        return runCatching { format.getInteger(MediaFormat.KEY_FRAME_RATE).toDouble() }
            .recoverCatching { format.getFloat(MediaFormat.KEY_FRAME_RATE).toDouble() }
            .getOrDefault(0.0)
    }

    private fun extractFramesSync(
        file: File,
        outDir: File,
        startSeconds: Double,
        endSeconds: Double,
        fps: Double,
        displayWidth: Int,
        displayHeight: Int,
        cropX: Int,
        cropY: Int,
        cropW: Int,
        cropH: Int,
        targetW: Int,
        targetH: Int,
        maxFrames: Int,
        outFrames: MutableList<NativeExtractedFrame>,
    ): String? {
        val retriever = MediaMetadataRetriever()
        try {
            retriever.setDataSource(file.absolutePath)
            var index = 0
            while (true) {
                val stamp = startSeconds + index / fps
                if (stamp >= endSeconds - 1e-6) break
                if (outFrames.size >= maxFrames) {
                    return "The read exceeds $maxFrames frames. Try a shorter interval or lower frame rate."
                }
                val timeUs = (stamp * 1_000_000.0).roundToLong()
                val rawBitmap = retriever.getFrameAtTime(
                    timeUs,
                    MediaMetadataRetriever.OPTION_CLOSEST,
                ) ?: retriever.getFrameAtTime(
                    timeUs,
                    MediaMetadataRetriever.OPTION_CLOSEST_SYNC,
                )
                if (rawBitmap == null) {
                    index++
                    continue
                }
                var working: Bitmap = rawBitmap
                try {
                    // 某些设备解码帧的存储尺寸可能与展示尺寸略有偏差，先归一化到展示坐标系再裁剪。
                    if (working.width != displayWidth || working.height != displayHeight) {
                        val normalized = Bitmap.createScaledBitmap(
                            working,
                            displayWidth,
                            displayHeight,
                            true,
                        )
                        if (normalized !== working) {
                            working.recycle()
                            working = normalized
                        }
                    }
                    if (cropX != 0 || cropY != 0 || cropW != working.width || cropH != working.height) {
                        val safeX = cropX.coerceIn(0, working.width - 1)
                        val safeY = cropY.coerceIn(0, working.height - 1)
                        val safeW = cropW.coerceIn(1, working.width - safeX)
                        val safeH = cropH.coerceIn(1, working.height - safeY)
                        val cropped = Bitmap.createBitmap(working, safeX, safeY, safeW, safeH)
                        if (cropped !== working) {
                            working.recycle()
                            working = cropped
                        }
                    }
                    if (working.width != targetW || working.height != targetH) {
                        val scaled = Bitmap.createScaledBitmap(working, targetW, targetH, true)
                        if (scaled !== working) {
                            working.recycle()
                            working = scaled
                        }
                    }
                    val jpegFile = File(outDir, "frame_${index.toString().padStart(4, '0')}.jpg")
                    FileOutputStream(jpegFile).use { fos ->
                        working.compress(Bitmap.CompressFormat.JPEG, 80, fos)
                    }
                    val length = jpegFile.length()
                    if (length > MAX_JPEG_BYTES) {
                        jpegFile.delete()
                        return "An image exceeds 50 MiB. Try smaller frames."
                    }
                    outFrames.add(
                        NativeExtractedFrame(
                            timestampSeconds = stamp,
                            filePath = jpegFile.absolutePath,
                            byteLength = length,
                        ),
                    )
                } finally {
                    if (!working.isRecycled) working.recycle()
                }
                index++
            }
            return null
        } catch (_: Throwable) {
            return "The decoder could not read this interval."
        } finally {
            runCatching { retriever.release() }
        }
    }

    private data class AudioDecodeResult(
        val byteLength: Long = 0L,
        val durationSeconds: Double? = null,
        val errorMessage: String? = null,
    )

    /**
     * 使用 Android 原生 MediaExtractor + MediaCodec 解码音轨并重采样为 24 kHz 单声道 PCM16 WAV。
     */
    private fun decodeAudioToMono24kWav(
        file: File,
        outputFile: File,
        startSeconds: Double,
        endSeconds: Double?,
    ): AudioDecodeResult {
        val extractor = MediaExtractor()
        var codec: MediaCodec? = null
        try {
            extractor.setDataSource(file.absolutePath)
            var audioTrackIndex = -1
            var audioFormat: MediaFormat? = null
            for (i in 0 until extractor.trackCount) {
                val fmt = extractor.getTrackFormat(i)
                val mime = fmt.getString(MediaFormat.KEY_MIME).orEmpty()
                if (mime.startsWith("audio/")) {
                    audioTrackIndex = i
                    audioFormat = fmt
                    break
                }
            }
            if (audioTrackIndex < 0 || audioFormat == null) {
                return AudioDecodeResult(errorMessage = "This video has no audio track.")
            }
            val mime = audioFormat.getString(MediaFormat.KEY_MIME)
                ?: return AudioDecodeResult(errorMessage = "Unsupported audio stream.")
            val trackDurationUs = if (audioFormat.containsKey(MediaFormat.KEY_DURATION)) {
                audioFormat.getLong(MediaFormat.KEY_DURATION)
            } else {
                0L
            }
            val effectiveEndSeconds = endSeconds ?: if (trackDurationUs > 0L) {
                trackDurationUs / 1_000_000.0
            } else {
                null
            }
            if (effectiveEndSeconds != null) {
                val expectedSamples = ((effectiveEndSeconds - startSeconds) * AUDIO_RATE).roundToLong()
                if (expectedSamples < MIN_AUDIO_SAMPLES) {
                    return AudioDecodeResult(
                        errorMessage = "Request at least 12.5 milliseconds of audio.",
                    )
                }
                val estimatedUrlBytes =
                    "data:audio/wav;base64,".length + 4L * ceil((44L + 2L * expectedSamples) / 3.0).toLong()
                if (estimatedUrlBytes > MAX_AUDIO_URL_BYTES) {
                    return AudioDecodeResult(
                        errorMessage = "This read would exceed the inline media limit. Try a shorter interval.",
                    )
                }
            }

            extractor.selectTrack(audioTrackIndex)
            val startUs = (startSeconds * 1_000_000.0).roundToLong()
            val endUs = effectiveEndSeconds?.let { (it * 1_000_000.0).roundToLong() }
            if (startSeconds > 0.1) {
                extractor.seekTo(max(0L, startUs - 100_000L), MediaExtractor.SEEK_TO_PREVIOUS_SYNC)
            }

            codec = MediaCodec.createDecoderByType(mime)
            codec.configure(audioFormat, null, null, 0)
            codec.start()

            var sampleRate = if (audioFormat.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                audioFormat.getInteger(MediaFormat.KEY_SAMPLE_RATE)
            } else {
                AUDIO_RATE
            }
            var channels = if (audioFormat.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                audioFormat.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
            } else {
                1
            }

            val pcmOut = ByteArrayOutputStream()
            val bufferInfo = MediaCodec.BufferInfo()
            var inputDone = false
            var outputDone = false
            var writtenSamples = 0L
            val maxSamples = ((MAX_AUDIO_RAW_BYTES - 44L) / 2L)

            while (!outputDone) {
                if (!inputDone) {
                    val inIndex = codec.dequeueInputBuffer(10_000L)
                    if (inIndex >= 0) {
                        val inputBuffer = codec.getInputBuffer(inIndex)
                        val sampleSize = if (inputBuffer != null) {
                            extractor.readSampleData(inputBuffer, 0)
                        } else {
                            -1
                        }
                        if (sampleSize < 0) {
                            codec.queueInputBuffer(
                                inIndex,
                                0,
                                0,
                                0L,
                                MediaCodec.BUFFER_FLAG_END_OF_STREAM,
                            )
                            inputDone = true
                        } else {
                            val ptsUs = extractor.sampleTime
                            val pastEnd = endUs != null && ptsUs > endUs + 250_000L
                            codec.queueInputBuffer(
                                inIndex,
                                0,
                                if (pastEnd) 0 else sampleSize,
                                ptsUs,
                                if (pastEnd) MediaCodec.BUFFER_FLAG_END_OF_STREAM else 0,
                            )
                            if (pastEnd) {
                                inputDone = true
                            } else {
                                extractor.advance()
                            }
                        }
                    }
                }

                val outIndex = codec.dequeueOutputBuffer(bufferInfo, 10_000L)
                when {
                    outIndex == MediaCodec.INFO_OUTPUT_FORMAT_CHANGED -> {
                        val nextFmt = codec.outputFormat
                        if (nextFmt.containsKey(MediaFormat.KEY_SAMPLE_RATE)) {
                            sampleRate = nextFmt.getInteger(MediaFormat.KEY_SAMPLE_RATE)
                        }
                        if (nextFmt.containsKey(MediaFormat.KEY_CHANNEL_COUNT)) {
                            channels = nextFmt.getInteger(MediaFormat.KEY_CHANNEL_COUNT)
                        }
                    }
                    outIndex >= 0 -> {
                        val outBuf = codec.getOutputBuffer(outIndex)
                        if (outBuf != null && bufferInfo.size > 0) {
                            outBuf.position(bufferInfo.offset)
                            outBuf.limit(bufferInfo.offset + bufferInfo.size)
                            val chunkBytes = ByteArray(bufferInfo.size)
                            outBuf.get(chunkBytes)

                            val monoSrc = pcm16ToMonoShorts(chunkBytes, max(1, channels))
                            val chunkStartSec = bufferInfo.presentationTimeUs / 1_000_000.0
                            val chunkDurationSec = monoSrc.size.toDouble() / max(1, sampleRate)
                            val chunkEndSec = chunkStartSec + chunkDurationSec

                            if (chunkEndSec > startSeconds &&
                                (effectiveEndSeconds == null || chunkStartSec < effectiveEndSeconds)
                            ) {
                                val trimStartSec = max(startSeconds, chunkStartSec)
                                val trimEndSec = effectiveEndSeconds?.let { min(it, chunkEndSec) } ?: chunkEndSec
                                val loSrc = (((trimStartSec - chunkStartSec) * sampleRate).roundToInt())
                                    .coerceIn(0, monoSrc.size)
                                val hiSrc = (((trimEndSec - chunkStartSec) * sampleRate).roundToInt())
                                    .coerceIn(loSrc, monoSrc.size)
                                if (hiSrc > loSrc) {
                                    val resampled = resampleMonoLinear(
                                        src = monoSrc,
                                        startIndex = loSrc,
                                        endIndex = hiSrc,
                                        srcRate = sampleRate,
                                        dstRate = AUDIO_RATE,
                                    )
                                    val expectedOffset = ((trimStartSec - startSeconds) * AUDIO_RATE).roundToLong()
                                    if (expectedOffset > writtenSamples) {
                                        val pad = min(expectedOffset - writtenSamples, maxSamples - writtenSamples)
                                        if (pad > 0L) {
                                            pcmOut.write(ByteArray((pad * 2L).toInt()))
                                            writtenSamples += pad
                                        }
                                    }
                                    val take = min(resampled.size.toLong(), maxSamples - writtenSamples).toInt()
                                    if (take > 0) {
                                        writeShortsLe(pcmOut, resampled, take)
                                        writtenSamples += take
                                    }
                                }
                            }
                        }
                        codec.releaseOutputBuffer(outIndex, false)
                        if ((bufferInfo.flags and MediaCodec.BUFFER_FLAG_END_OF_STREAM) != 0 ||
                            writtenSamples >= maxSamples ||
                            (endUs != null && bufferInfo.presentationTimeUs >= endUs + 100_000L)
                        ) {
                            outputDone = true
                        }
                    }
                    outIndex == MediaCodec.INFO_TRY_AGAIN_LATER -> {
                        if (inputDone) outputDone = true
                    }
                }
            }

            if (effectiveEndSeconds != null) {
                val targetSamples = min(
                    ((effectiveEndSeconds - startSeconds) * AUDIO_RATE).roundToLong(),
                    maxSamples,
                )
                if (targetSamples > writtenSamples) {
                    val pad = targetSamples - writtenSamples
                    pcmOut.write(ByteArray((pad * 2L).toInt()))
                    writtenSamples += pad
                }
            }

            if (writtenSamples < MIN_AUDIO_SAMPLES) {
                return AudioDecodeResult(errorMessage = "Audio interval is too short or silent.")
            }
            val pcmBytes = pcmOut.toByteArray()
            writeWavFile(outputFile, pcmBytes, AUDIO_RATE)
            return AudioDecodeResult(
                byteLength = outputFile.length(),
                durationSeconds = writtenSamples.toDouble() / AUDIO_RATE,
            )
        } catch (_: Throwable) {
            return AudioDecodeResult(errorMessage = "The decoder could not read audio from this file.")
        } finally {
            runCatching { codec?.stop() }
            runCatching { codec?.release() }
            runCatching { extractor.release() }
        }
    }

    private fun pcm16ToMonoShorts(bytes: ByteArray, channels: Int): ShortArray {
        val sampleCount = bytes.size / (2 * channels)
        if (sampleCount <= 0) return ShortArray(0)
        val out = ShortArray(sampleCount)
        val buf = java.nio.ByteBuffer.wrap(bytes).order(ByteOrder.LITTLE_ENDIAN)
        for (i in 0 until sampleCount) {
            var sum = 0
            for (c in 0 until channels) {
                sum += buf.short.toInt()
            }
            out[i] = (sum / channels).coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return out
    }

    private fun resampleMonoLinear(
        src: ShortArray,
        startIndex: Int,
        endIndex: Int,
        srcRate: Int,
        dstRate: Int,
    ): ShortArray {
        val srcLen = endIndex - startIndex
        if (srcLen <= 0) return ShortArray(0)
        if (srcRate == dstRate) {
            return src.copyOfRange(startIndex, endIndex)
        }
        val dstLen = max(1, (srcLen.toDouble() * dstRate / srcRate).roundToInt())
        val out = ShortArray(dstLen)
        val ratio = srcRate.toDouble() / dstRate.toDouble()
        for (i in 0 until dstLen) {
            val pos = i * ratio
            val idx0 = pos.toInt().coerceIn(0, srcLen - 1)
            val idx1 = min(idx0 + 1, srcLen - 1)
            val frac = pos - idx0
            val s0 = src[startIndex + idx0].toDouble()
            val s1 = src[startIndex + idx1].toDouble()
            val interp = s0 + (s1 - s0) * frac
            out[i] = interp.roundToInt().coerceIn(Short.MIN_VALUE.toInt(), Short.MAX_VALUE.toInt()).toShort()
        }
        return out
    }

    private fun writeShortsLe(out: ByteArrayOutputStream, samples: ShortArray, count: Int) {
        val raw = ByteArray(count * 2)
        for (i in 0 until count) {
            val v = samples[i].toInt()
            raw[i * 2] = (v and 0xFF).toByte()
            raw[i * 2 + 1] = ((v ushr 8) and 0xFF).toByte()
        }
        out.write(raw)
    }

    private fun writeWavFile(file: File, pcmBytes: ByteArray, sampleRate: Int) {
        val dataSize = pcmBytes.size
        val byteRate = sampleRate * 2
        val header = ByteArray(44)
        fun putAscii(offset: Int, text: String) {
            for (i in text.indices) header[offset + i] = text[i].code.toByte()
        }
        fun putIntLe(offset: Int, value: Int) {
            header[offset] = (value and 0xFF).toByte()
            header[offset + 1] = ((value ushr 8) and 0xFF).toByte()
            header[offset + 2] = ((value ushr 16) and 0xFF).toByte()
            header[offset + 3] = ((value ushr 24) and 0xFF).toByte()
        }
        fun putShortLe(offset: Int, value: Int) {
            header[offset] = (value and 0xFF).toByte()
            header[offset + 1] = ((value ushr 8) and 0xFF).toByte()
        }
        putAscii(0, "RIFF")
        putIntLe(4, 36 + dataSize)
        putAscii(8, "WAVE")
        putAscii(12, "fmt ")
        putIntLe(16, 16)
        putShortLe(20, 1) // PCM
        putShortLe(22, 1) // mono
        putIntLe(24, sampleRate)
        putIntLe(28, byteRate)
        putShortLe(32, 2) // blockAlign
        putShortLe(34, 16) // bitsPerSample
        putAscii(36, "data")
        putIntLe(40, dataSize)

        BufferedOutputStream(FileOutputStream(file)).use { bos ->
            bos.write(header)
            bos.write(pcmBytes)
        }
    }

    private fun resolveCacheOutputDir(rawDir: String): File? {
        val trimmed = rawDir.trim()
        if (trimmed.isEmpty() || trimmed.contains('\u0000')) return null
        return runCatching {
            val cacheRoot = context.cacheDir.canonicalFile
            val target = File(trimmed).canonicalFile
            val prefix = cacheRoot.path.trimEnd(File.separatorChar) + File.separator
            if (target.path != cacheRoot.path && !target.path.startsWith(prefix)) return null
            if (!target.exists()) target.mkdirs()
            if (target.isDirectory) target else null
        }.getOrNull()
    }

    private fun resolveCacheOutputFile(rawPath: String): File? {
        val trimmed = rawPath.trim()
        if (trimmed.isEmpty() || trimmed.contains('\u0000')) return null
        return runCatching {
            val cacheRoot = context.cacheDir.canonicalFile
            val target = File(trimmed).canonicalFile
            val prefix = cacheRoot.path.trimEnd(File.separatorChar) + File.separator
            if (!target.path.startsWith(prefix)) return null
            target
        }.getOrNull()
    }

    companion object {
        private const val AUDIO_RATE = 24_000
        private const val MIN_AUDIO_SAMPLES = 300L
        private const val MAX_VIDEO_FRAMES = 16_384
        private const val MAX_JPEG_BYTES = 50L * 1024L * 1024L
        private const val MAX_AUDIO_URL_BYTES = 50L * 1024L * 1024L
        private const val MAX_AUDIO_RAW_BYTES = 36L * 1024L * 1024L
    }
}
