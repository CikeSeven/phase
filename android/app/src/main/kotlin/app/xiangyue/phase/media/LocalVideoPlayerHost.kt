package app.xiangyue.phase.media

import android.app.Activity
import android.content.Context
import android.media.AudioAttributes
import android.media.AudioFocusRequest
import android.media.AudioManager
import android.media.MediaMetadataRetriever
import android.media.MediaPlayer
import android.os.Build
import android.os.ParcelFileDescriptor
import android.view.WindowManager
import app.xiangyue.phase.bridge.media.FlutterError
import app.xiangyue.phase.bridge.media.MediaPlayerFlutterApi
import app.xiangyue.phase.bridge.media.MediaPlayerHostApi
import app.xiangyue.phase.bridge.media.VideoPlaybackStatus
import app.xiangyue.phase.bridge.media.VideoPlayerState
import app.xiangyue.phase.files.AllowedLocalFiles
import io.flutter.view.TextureRegistry
import java.io.File
import java.lang.ref.WeakReference
import java.util.UUID
import java.util.concurrent.ConcurrentHashMap
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.Job
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.delay
import kotlinx.coroutines.isActive
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import kotlinx.coroutines.withTimeoutOrNull

/**
 * Android 本地视频硬件纹理播放器宿主。
 *
 * 职责边界：
 * - 输入：Flutter [MediaPlayerHostApi] 播放指令与 `MainActivity` 前后台生命周期；
 * - 输出：经 [MediaPlayerFlutterApi] 推送实时播放状态快照，并通过 Flutter `SurfaceProducer`
 *   零拷贝输出视频帧；
 * - 副作用：管理 `MediaPlayer`、`ParcelFileDescriptor`、`SurfaceProducer`、音频焦点与播放期屏幕常亮标志。
 */
class LocalVideoPlayerHost(
    private val context: Context,
    private val textures: TextureRegistry,
    private val flutter: MediaPlayerFlutterApi,
) : MediaPlayerHostApi {

    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main.immediate)
    private val audioManager = context.getSystemService(Context.AUDIO_SERVICE) as AudioManager
    private val sessions = ConcurrentHashMap<String, PlayerSession>()
    private var activityRef = WeakReference<Activity>(null)
    private var audioFocusRequest: AudioFocusRequest? = null
    private var hasAudioFocus = false
    private var keepScreenOnApplied = false

    private val audioFocusListener = AudioManager.OnAudioFocusChangeListener { change ->
        if (change == AudioManager.AUDIOFOCUS_LOSS ||
            change == AudioManager.AUDIOFOCUS_LOSS_TRANSIENT
        ) {
            scope.launch {
                for (session in sessions.values) {
                    if (session.status == VideoPlaybackStatus.PLAYING) {
                        pauseSession(session)
                    }
                }
            }
        }
    }

    fun attachActivity(activity: Activity) {
        activityRef = WeakReference(activity)
        syncKeepScreenOn()
    }

    fun detachActivity(activity: Activity) {
        if (activityRef.get() === activity) {
            clearKeepScreenOn(activity)
            activityRef.clear()
        }
    }

    fun setActivityResumed(resumed: Boolean) {
        if (!resumed) {
            scope.launch {
                for (session in sessions.values) {
                    if (session.status == VideoPlaybackStatus.PLAYING) {
                        pauseSession(session)
                    }
                }
            }
        }
    }

    override suspend fun openVideo(path: String, autoPlay: Boolean): VideoPlayerState {
        val file = withContext(Dispatchers.IO) {
            AllowedLocalFiles.resolve(context, path)
        } ?: throw FlutterError("invalidPath", "视频文件不存在或不在允许访问的目录内", null)

        val metadata = withContext(Dispatchers.IO) { readVideoMetadata(file) }
        val pfd = try {
            withContext(Dispatchers.IO) {
                ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
            }
        } catch (_: Exception) {
            throw FlutterError("openFailed", "无法读取视频文件", null)
        }

        val playerId = UUID.randomUUID().toString().replace("-", "").take(16)
        val producer = textures.createSurfaceProducer(TextureRegistry.SurfaceLifecycle.resetInBackground)
        if (metadata.width > 0 && metadata.height > 0) {
            producer.setSize(metadata.width, metadata.height)
        }
        val mediaPlayer = MediaPlayer()
        val session = PlayerSession(
            playerId = playerId,
            file = file,
            pfd = pfd,
            producer = producer,
            player = mediaPlayer,
            encodedWidth = metadata.width,
            encodedHeight = metadata.height,
            metaRotation = metadata.rotation,
            durationMs = metadata.durationMs,
        )
        sessions[playerId] = session

        producer.setCallback(
            object : TextureRegistry.SurfaceProducer.Callback {
                override fun onSurfaceAvailable() {
                    scope.launch {
                        if (session.disposed) return@launch
                        session.surfaceReady = true
                        runCatching { session.player.setSurface(session.producer.surface) }
                        if (session.prepared && session.status == VideoPlaybackStatus.PAUSED) {
                            seekPlayerRaw(session.player, session.positionMs)
                        }
                    }
                }

                override fun onSurfaceCleanup() {
                    scope.launch {
                        if (session.disposed) return@launch
                        session.surfaceReady = false
                        if (session.status == VideoPlaybackStatus.PLAYING) {
                            pauseSession(session)
                        }
                        // 在 BufferQueue 销毁前先解绑 Surface，避免解码器向失效缓冲区写帧。
                        runCatching { session.player.setSurface(null) }
                    }
                }
            },
        )

        val preparedDeferred = CompletableDeferred<Result<Unit>>()

        mediaPlayer.setAudioAttributes(
            AudioAttributes.Builder()
                .setUsage(AudioAttributes.USAGE_MEDIA)
                .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                .build(),
        )
        mediaPlayer.setOnVideoSizeChangedListener { _, w, h ->
            if (session.disposed || w <= 0 || h <= 0) return@setOnVideoSizeChangedListener
            session.encodedWidth = w
            session.encodedHeight = h
            runCatching { session.producer.setSize(w, h) }
            publishState(session)
        }
        mediaPlayer.setOnPreparedListener { mp ->
            if (session.disposed) {
                preparedDeferred.complete(Result.failure(IllegalStateException("disposed")))
                return@setOnPreparedListener
            }
            session.prepared = true
            if (mp.videoWidth > 0 && mp.videoHeight > 0) {
                session.encodedWidth = mp.videoWidth
                session.encodedHeight = mp.videoHeight
                runCatching { session.producer.setSize(mp.videoWidth, mp.videoHeight) }
            }
            val mpDuration = mp.duration.toLong()
            if (mpDuration > 0L) {
                session.durationMs = mpDuration
            }
            session.status = VideoPlaybackStatus.READY
            preparedDeferred.complete(Result.success(Unit))
        }
        mediaPlayer.setOnCompletionListener {
            if (session.disposed) return@setOnCompletionListener
            session.stopTicker()
            session.status = VideoPlaybackStatus.COMPLETED
            if (session.durationMs > 0L) {
                session.positionMs = session.durationMs
            }
            syncPlaybackSystemEffects()
            publishState(session)
        }
        mediaPlayer.setOnErrorListener { _, what, extra ->
            if (session.disposed) return@setOnErrorListener true
            session.stopTicker()
            val message = describeMediaError(what, extra)
            session.status = VideoPlaybackStatus.ERROR
            session.errorMessage = message
            if (!preparedDeferred.isCompleted) {
                preparedDeferred.complete(Result.failure(IllegalStateException(message)))
            }
            syncPlaybackSystemEffects()
            publishState(session)
            true
        }

        try {
            mediaPlayer.setSurface(producer.surface)
            mediaPlayer.setDataSource(pfd.fileDescriptor)
            mediaPlayer.prepareAsync()
        } catch (_: Exception) {
            releaseSession(playerId)
            throw FlutterError("prepareFailed", "无法解码该视频文件，可尝试使用其他应用打开", null)
        }

        val outcome = withTimeoutOrNull(15_000L) { preparedDeferred.await() }
        if (outcome == null || outcome.isFailure) {
            val reason = outcome?.exceptionOrNull()?.message ?: "视频加载超时，可尝试使用其他应用打开"
            releaseSession(playerId)
            throw FlutterError("prepareFailed", reason, null)
        }

        if (autoPlay && !session.disposed) {
            startSession(session)
        } else if (!session.disposed) {
            session.status = VideoPlaybackStatus.PAUSED
            // 暂停打开时渲染首帧，避免黑屏等待点击播放。
            seekPlayerRaw(session.player, 0L)
            publishState(session)
        }
        return session.snapshot()
    }

    override fun play(playerId: String) {
        val session = sessions[playerId] ?: return
        if (session.disposed || !session.prepared) return
        startSession(session)
    }

    override fun pause(playerId: String) {
        val session = sessions[playerId] ?: return
        if (session.disposed || !session.prepared) return
        pauseSession(session)
    }

    override suspend fun seekTo(playerId: String, positionMs: Long): VideoPlayerState {
        val session = sessions[playerId]
            ?: throw FlutterError("notFound", "播放器已关闭", null)
        if (session.disposed || !session.prepared) {
            return session.snapshot()
        }
        val clamped = if (session.durationMs > 0L) {
            positionMs.coerceIn(0L, session.durationMs)
        } else {
            positionMs.coerceAtLeast(0L)
        }
        val seekDone = CompletableDeferred<Unit>()
        session.player.setOnSeekCompleteListener {
            if (!seekDone.isCompleted) seekDone.complete(Unit)
        }
        seekPlayerRaw(session.player, clamped)
        withTimeoutOrNull(1500L) { seekDone.await() }
        if (session.disposed) return session.snapshot()
        session.positionMs = runCatching { session.player.currentPosition.toLong() }
            .getOrDefault(clamped)
            .coerceAtLeast(0L)
        if (session.status == VideoPlaybackStatus.COMPLETED && clamped < session.durationMs) {
            session.status = VideoPlaybackStatus.PAUSED
        }
        val snapshot = session.snapshot()
        publishState(session)
        return snapshot
    }

    override fun setMuted(playerId: String, muted: Boolean) {
        val session = sessions[playerId] ?: return
        if (session.disposed) return
        session.muted = muted
        val volume = if (muted) 0f else 1f
        runCatching { session.player.setVolume(volume, volume) }
        publishState(session)
    }

    override fun setSpeed(playerId: String, speed: Double) {
        val session = sessions[playerId] ?: return
        if (session.disposed) return
        val clamped = speed.coerceIn(0.25, 4.0)
        session.speed = clamped
        // 部分 Android ROM 在暂停态调用 setPlaybackParams 会隐式起播，仅在播放中立即应用。
        if (session.prepared && session.status == VideoPlaybackStatus.PLAYING) {
            applySpeedIfSupported(session.player, clamped.toFloat())
        }
        publishState(session)
    }

    override fun getState(playerId: String): VideoPlayerState? {
        val session = sessions[playerId] ?: return null
        if (session.prepared && session.status == VideoPlaybackStatus.PLAYING) {
            session.positionMs = runCatching { session.player.currentPosition.toLong() }
                .getOrDefault(session.positionMs)
                .coerceAtLeast(0L)
        }
        return session.snapshot()
    }

    override fun disposePlayer(playerId: String) {
        releaseSession(playerId)
    }

    private fun startSession(session: PlayerSession) {
        if (session.disposed || !session.prepared) return
        // 确保同一时刻仅一个视频处于播放态，避免多路声音重叠。
        for (other in sessions.values) {
            if (other !== session && other.status == VideoPlaybackStatus.PLAYING) {
                pauseSession(other)
            }
        }
        if (session.status == VideoPlaybackStatus.COMPLETED) {
            seekPlayerRaw(session.player, 0L)
            session.positionMs = 0L
        }
        if (session.surfaceReady) {
            runCatching { session.player.setSurface(session.producer.surface) }
        }
        val volume = if (session.muted) 0f else 1f
        runCatching { session.player.setVolume(volume, volume) }
        requestAudioFocus()
        runCatching {
            session.player.start()
            if (session.speed != 1.0) {
                applySpeedIfSupported(session.player, session.speed.toFloat())
            }
        }.onFailure {
            session.status = VideoPlaybackStatus.ERROR
            session.errorMessage = "启动视频播放失败"
            syncPlaybackSystemEffects()
            publishState(session)
            return
        }
        session.status = VideoPlaybackStatus.PLAYING
        session.errorMessage = null
        startTicker(session)
        syncPlaybackSystemEffects()
        publishState(session)
    }

    private fun pauseSession(session: PlayerSession) {
        if (session.disposed || !session.prepared) return
        session.stopTicker()
        runCatching {
            if (session.player.isPlaying) {
                session.player.pause()
            }
            session.positionMs = session.player.currentPosition.toLong().coerceAtLeast(0L)
        }
        if (session.status != VideoPlaybackStatus.COMPLETED &&
            session.status != VideoPlaybackStatus.ERROR
        ) {
            session.status = VideoPlaybackStatus.PAUSED
        }
        syncPlaybackSystemEffects()
        publishState(session)
    }

    private fun startTicker(session: PlayerSession) {
        session.stopTicker()
        session.tickerJob = scope.launch {
            while (isActive && !session.disposed && session.status == VideoPlaybackStatus.PLAYING) {
                val pos = runCatching { session.player.currentPosition.toLong() }
                    .getOrDefault(session.positionMs)
                    .coerceAtLeast(0L)
                session.positionMs = pos
                publishState(session)
                delay(200L)
            }
        }
    }

    private fun releaseSession(playerId: String) {
        val session = sessions.remove(playerId) ?: return
        session.disposed = true
        session.stopTicker()
        runCatching { session.producer.setCallback(null) }
        runCatching { session.player.setOnPreparedListener(null) }
        runCatching { session.player.setOnCompletionListener(null) }
        runCatching { session.player.setOnErrorListener(null) }
        runCatching { session.player.setOnSeekCompleteListener(null) }
        runCatching { session.player.setOnVideoSizeChangedListener(null) }
        runCatching { session.player.setSurface(null) }
        runCatching {
            if (session.prepared && session.player.isPlaying) {
                session.player.stop()
            }
        }
        runCatching { session.player.release() }
        runCatching { session.pfd.close() }
        runCatching { session.producer.release() }
        syncPlaybackSystemEffects()
    }

    private fun publishState(session: PlayerSession) {
        if (session.disposed) return
        val snapshot = session.snapshot()
        scope.launch {
            runCatching { flutter.onStateChanged(snapshot) }
        }
    }

    private fun syncPlaybackSystemEffects() {
        val anyPlaying = sessions.values.any { !it.disposed && it.status == VideoPlaybackStatus.PLAYING }
        if (!anyPlaying) {
            abandonAudioFocus()
        }
        syncKeepScreenOn(anyPlaying)
    }

    private fun syncKeepScreenOn(
        anyPlaying: Boolean = sessions.values.any { !it.disposed && it.status == VideoPlaybackStatus.PLAYING },
    ) {
        val activity = activityRef.get() ?: return
        activity.runOnUiThread {
            if (anyPlaying && !keepScreenOnApplied) {
                activity.window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                keepScreenOnApplied = true
            } else if (!anyPlaying && keepScreenOnApplied) {
                activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
                keepScreenOnApplied = false
            }
        }
    }

    private fun clearKeepScreenOn(activity: Activity) {
        if (!keepScreenOnApplied) return
        keepScreenOnApplied = false
        activity.runOnUiThread {
            activity.window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        }
    }

    private fun requestAudioFocus() {
        if (hasAudioFocus) return
        val granted = if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            val request = AudioFocusRequest.Builder(AudioManager.AUDIOFOCUS_GAIN)
                .setAudioAttributes(
                    AudioAttributes.Builder()
                        .setUsage(AudioAttributes.USAGE_MEDIA)
                        .setContentType(AudioAttributes.CONTENT_TYPE_MOVIE)
                        .build(),
                )
                .setOnAudioFocusChangeListener(audioFocusListener)
                .build()
            audioFocusRequest = request
            audioManager.requestAudioFocus(request) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        } else {
            @Suppress("DEPRECATION")
            audioManager.requestAudioFocus(
                audioFocusListener,
                AudioManager.STREAM_MUSIC,
                AudioManager.AUDIOFOCUS_GAIN,
            ) == AudioManager.AUDIOFOCUS_REQUEST_GRANTED
        }
        hasAudioFocus = granted
    }

    private fun abandonAudioFocus() {
        if (!hasAudioFocus) return
        hasAudioFocus = false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
            audioFocusRequest?.let { runCatching { audioManager.abandonAudioFocusRequest(it) } }
            audioFocusRequest = null
        } else {
            @Suppress("DEPRECATION")
            runCatching { audioManager.abandonAudioFocus(audioFocusListener) }
        }
    }

    private fun seekPlayerRaw(player: MediaPlayer, positionMs: Long) {
        runCatching {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                player.seekTo(positionMs, MediaPlayer.SEEK_CLOSEST)
            } else {
                player.seekTo(positionMs.toInt())
            }
        }
    }

    private fun applySpeedIfSupported(player: MediaPlayer, speed: Float) {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.M) {
            runCatching {
                player.playbackParams = player.playbackParams.setSpeed(speed)
            }
        }
    }

    private fun readVideoMetadata(file: File): VideoMetadata {
        val retriever = MediaMetadataRetriever()
        return try {
            retriever.setDataSource(file.absolutePath)
            val width = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_WIDTH)
                ?.toIntOrNull() ?: 0
            val height = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_HEIGHT)
                ?.toIntOrNull() ?: 0
            val rotation = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_VIDEO_ROTATION)
                ?.toIntOrNull() ?: 0
            val duration = retriever.extractMetadata(MediaMetadataRetriever.METADATA_KEY_DURATION)
                ?.toLongOrNull() ?: 0L
            VideoMetadata(
                width = width,
                height = height,
                rotation = ((rotation % 360) + 360) % 360,
                durationMs = duration.coerceAtLeast(0L),
            )
        } catch (_: Exception) {
            VideoMetadata()
        } finally {
            runCatching { retriever.release() }
        }
    }

    private fun describeMediaError(what: Int, extra: Int): String = when (extra) {
        MediaPlayer.MEDIA_ERROR_UNSUPPORTED -> "此视频编码格式暂不受系统内置解码器支持，可使用其他应用打开"
        MediaPlayer.MEDIA_ERROR_MALFORMED -> "视频文件格式异常或已损坏"
        MediaPlayer.MEDIA_ERROR_IO -> "读取视频文件失败"
        MediaPlayer.MEDIA_ERROR_TIMED_OUT -> "视频解码响应超时"
        else -> if (what == MediaPlayer.MEDIA_ERROR_SERVER_DIED) {
            "系统媒体服务已重启，请重试播放"
        } else {
            "无法播放此视频，可尝试使用其他应用打开"
        }
    }

    private data class VideoMetadata(
        val width: Int = 0,
        val height: Int = 0,
        val rotation: Int = 0,
        val durationMs: Long = 0L,
    )

    private class PlayerSession(
        val playerId: String,
        val file: File,
        val pfd: ParcelFileDescriptor,
        val producer: TextureRegistry.SurfaceProducer,
        val player: MediaPlayer,
        var encodedWidth: Int,
        var encodedHeight: Int,
        val metaRotation: Int,
        var durationMs: Long,
    ) {
        var status: VideoPlaybackStatus = VideoPlaybackStatus.PREPARING
        var positionMs: Long = 0L
        var speed: Double = 1.0
        var muted: Boolean = false
        var errorMessage: String? = null
        var prepared: Boolean = false
        var surfaceReady: Boolean = true
        var disposed: Boolean = false
        var tickerJob: Job? = null

        fun stopTicker() {
            tickerJob?.cancel()
            tickerJob = null
        }

        fun snapshot(): VideoPlayerState {
            val handlesRotation = runCatching { producer.handlesCropAndRotation() }.getOrDefault(true)
            val rotatedSwapped = metaRotation == 90 || metaRotation == 270
            val outWidth: Int
            val outHeight: Int
            val outRotation: Int
            if (handlesRotation) {
                outWidth = if (rotatedSwapped) encodedHeight else encodedWidth
                outHeight = if (rotatedSwapped) encodedWidth else encodedHeight
                outRotation = 0
            } else {
                outWidth = encodedWidth
                outHeight = encodedHeight
                outRotation = metaRotation
            }
            return VideoPlayerState(
                playerId = playerId,
                status = status,
                textureId = producer.id(),
                width = outWidth.toLong(),
                height = outHeight.toLong(),
                rotationDegrees = outRotation.toLong(),
                durationMs = durationMs,
                positionMs = positionMs,
                speed = speed,
                muted = muted,
                errorMessage = errorMessage,
            )
        }
    }
}
