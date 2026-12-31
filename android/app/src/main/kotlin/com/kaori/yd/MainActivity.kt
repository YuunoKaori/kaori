package com.kaori.yd

import android.view.MotionEvent
import android.view.View
import android.webkit.WebView
import android.app.PictureInPictureParams
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.SurfaceTexture
import android.media.MediaCodecList
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.Settings
import android.util.Log
import android.util.Rational
import android.view.Surface
import android.view.WindowManager
import androidx.media3.common.C
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.audio.AudioOffloadSupport
import androidx.media3.exoplayer.audio.AudioSink
import androidx.media3.exoplayer.audio.DefaultAudioSink
import androidx.media3.common.audio.AudioProcessor
import java.nio.ByteBuffer
import java.util.ArrayDeque
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.transformer.Composition
import androidx.media3.transformer.EditedMediaItem
import androidx.media3.transformer.ExportException
import androidx.media3.transformer.ExportResult
import androidx.media3.transformer.ProgressHolder
import androidx.media3.transformer.Transformer
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import io.flutter.view.TextureRegistry
import androidx.core.content.FileProvider

class MainActivity : FlutterActivity() {

    companion object {
        const val CHANNEL = "com.kaori.yd/pip"
        const val STORAGE_CHANNEL = "com.kaori.yd/storage"
        const val EXO_CHANNEL = "com.kaori.yd/exoplayer"
        const val EXO_EVENTS = "com.kaori.yd/exoplayer/events"
        const val DOWNLOADS_CHANNEL = "com.kaori.yd/downloads"
        const val DOWNLOADS_EVENTS = "com.kaori.yd/downloads/events"

        // Set by Flutter whenever the video is actually playing.
        @Volatile
        var videoActive = false
    }

    // --- ExoPlayer backend (Android, Ukiku-style) ---------------------------
    private val delayProcessor = DelayAudioProcessor()
    private var exoPlayer: ExoPlayer? = null
    private var exoSurface: Surface? = null
    private var exoEntry: TextureRegistry.SurfaceTextureEntry? = null
    private var exoSink: EventChannel.EventSink? = null

    // --- Downloads (HLS -> MP4 via Media3 Transformer) ----------------------
    private val hlsTransformers = mutableMapOf<String, Transformer>()
    private var downloadsSink: EventChannel.EventSink? = null
    private val downloadsHandler = Handler(Looper.getMainLooper())
    private val hlsProgressTick = object : Runnable {
        override fun run() {
            val holder = ProgressHolder()
            for ((id, transformer) in hlsTransformers) {
                try {
                    val state = transformer.getProgress(holder)
                    val pct = if (state == Transformer.PROGRESS_STATE_AVAILABLE) {
                        holder.progress.toDouble()
                    } else {
                        -1.0
                    }
                    downloadsSink?.success(
                        mapOf("id" to id, "state" to "progress", "percent" to pct)
                    )
                } catch (_: Exception) {
                }
            }
            if (hlsTransformers.isNotEmpty()) {
                downloadsHandler.postDelayed(this, 700)
            }
        }
    }

    private val exoHandler = Handler(Looper.getMainLooper())
    private var exoLastTick: Map<String, Any>? = null
    private val exoTick = object : Runnable {
        override fun run() {
            emitExoTick(force = false)
            exoHandler.postDelayed(this, 250)
        }
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        // In-app APK installer: opens the system installer for a
        // downloaded update APK (via FileProvider URI).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.kaori.yd/installer")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "canInstall" -> {
                        val ok = Build.VERSION.SDK_INT < Build.VERSION_CODES.O ||
                            packageManager.canRequestPackageInstalls()
                        Log.d("KaoriInstaller", "canInstall=$ok")
                        result.success(ok)
                    }
                    "openInstallPermission" -> {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                                Uri.parse("package:$packageName")
                            ).apply {
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            result.success(true)
                        } catch (e: Exception) {
                            result.success(false)
                        }
                    }
                    "installApk" -> {
                        val path = call.argument<String>("path")
                        try {
                            val apk = java.io.File(path)
                            val uri = FileProvider.getUriForFile(
                                this, packageName + ".fileprovider", apk
                            )
                            val intent = Intent(Intent.ACTION_VIEW).apply {
                                setDataAndType(uri, "application/vnd.android.package-archive")
                                addFlags(
                                    Intent.FLAG_ACTIVITY_NEW_TASK or
                                        Intent.FLAG_GRANT_READ_URI_PERMISSION
                                )
                            }
                            startActivity(intent)
                            Log.d("KaoriInstaller", "installApk opened for $path")
                            result.success(true)
                        } catch (e: Exception) {
                            Log.e("KaoriInstaller", "installApk FAILED for $path", e)
                            result.success(false)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // YouTube search pinned to Morphe/ReVanced/Vanced when present,
        // else the official YouTube app (no chooser, no browser).
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.kaori.yd/youtube")
            .setMethodCallHandler { call, result ->
                if (call.method == "openSearch") {
                    val query = call.argument<String>("query") ?: ""
                    val candidates = listOf(
                        "app.morphe.android",
                        "app.revanced.android.youtube",
                        "com.vanced.android.youtube",
                        "com.google.android.youtube"
                    )
                    var opened = false
                    for (pkg in candidates) {
                        try {
                            packageManager.getPackageInfo(pkg, 0)
                        } catch (e: Exception) {
                            continue
                        }
                        try {
                            val intent = Intent(
                                Intent.ACTION_VIEW,
                                Uri.parse(
                                    "https://www.youtube.com/results?search_query=" +
                                        Uri.encode(query)
                                )
                            ).apply {
                                setPackage(pkg)
                                addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
                            }
                            startActivity(intent)
                            Log.d("KaoriYoutube", "opened search in $pkg")
                            opened = true
                            break
                        } catch (e: Exception) {
                            Log.e("KaoriYoutube", "failed opening $pkg", e)
                        }
                    }
                    result.success(opened)
                } else {
                    result.notImplemented()
                }
            }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "setActive" -> {
                        videoActive = call.arguments as? Boolean ?: false
                        result.success(null)
                    }
                    "enter" -> {
                        result.success(enterPipIfPossible())
                    }
                    else -> result.notImplemented()
                }
            }
        // Visible local folders (Kaori/listas): Android 11+ requires the
        // "all files access" grant to write outside app-specific storage.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, STORAGE_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "hasAllFilesAccess" -> {
                        result.success(Environment.isExternalStorageManager())
                    }
                    "requestAllFilesAccess" -> {
                        try {
                            val intent = Intent(
                                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                                Uri.parse("package:$packageName")
                            )
                            startActivity(intent)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("storage", e.message, null)
                        }
                    }
                    else -> result.notImplemented()
                }
            }
        // Extractor touch injection: dispatch a REAL MotionEvent
        // tap to the (invisible) extractor WebView. Some players
        // (TurboEmbed) ignore synthetic JS clicks (isTrusted=false)
        // and only start fetching their playlist on a genuine tap.
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "com.kaori.yd/extractor_touch")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "tapAt" -> {
                        val x = call.argument<Number>("x")?.toDouble() ?: 0.0
                        val y = call.argument<Number>("y")?.toDouble() ?: 0.0
                        result.success(dispatchTapToWebView(x, y))
                    }
                    else -> result.notImplemented()
                }
            }
        // ExoPlayer backend: owns ONE player + surface texture for the whole
        // activity (created lazily by the Dart "create" call, released on
        // "dispose"/onDestroy). Ukiku-style source selection: HLS factory
        // when the URL looks like a playlist, progressive otherwise.
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, EXO_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    exoSink = events
                }

                override fun onCancel(arguments: Any?) {
                    exoSink = null
                }
            })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, EXO_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "create" -> {
                        try {
                            result.success(createExoPlayer(flutterEngine))
                        } catch (e: Exception) {
                            result.error("exo_create", e.message, null)
                        }
                    }
                    "hasHardwareAv1" -> {
                        result.success(hasHardwareAv1())
                    }
                    "open" -> {
                        try {
                            val url = call.argument<String>("url") ?: ""
                            val headers = call.argument<Map<*, *>>("headers")
                                ?.entries?.associate {
                                    it.key.toString() to it.value.toString()
                                } ?: emptyMap()
                            val startMs = (call.argument<Number>("startPositionMs")?.toLong()) ?: 0L
                            val autoPlay = call.argument<Boolean>("autoPlay") ?: true
                            val ua = call.argument<String>("userAgent") ?: ""
                            openExo(url, headers, startMs, autoPlay, ua)
                            result.success(null)
                        } catch (e: Exception) {
                            result.error("exo_open", e.message, null)
                        }
                    }
                    "play" -> {
                        exoPlayer?.play()
                        result.success(null)
                    }
                    "pause" -> {
                        exoPlayer?.pause()
                        result.success(null)
                    }
                    "seekTo" -> {
                        val ms = (call.argument<Number>("positionMs")?.toLong()) ?: 0L
                        exoPlayer?.seekTo(ms)
                        result.success(null)
                    }
                    "stop" -> {
                        exoPlayer?.stop()
                        result.success(null)
                    }
                    "setVolume" -> {
                        val v = call.argument<Number>("volume")?.toFloat() ?: 1f
                        exoPlayer?.volume = v.coerceIn(0f, 1f)
                        result.success(null)
                    }
                    "setAudioDelayMs" -> {
                        val ms = call.argument<Number>("ms")?.toInt() ?: 0
                        delayProcessor.delayMs = ms.coerceIn(-60000, 60000)
                        result.success(null)
                    }
                    "dispose" -> {
                        releaseExoPlayer()
                        result.success(null)
                    }
                    else -> result.notImplemented()
                }
            }

        // Downloads: HLS playlist -> MP4 file (Ukiku DownloadHlsWorker
        // approach). Progress is polled on the tick above and also
        // pushed through the events channel on completion/error.
        EventChannel(flutterEngine.dartExecutor.binaryMessenger, DOWNLOADS_EVENTS)
            .setStreamHandler(object : EventChannel.StreamHandler {
                override fun onListen(arguments: Any?, events: EventChannel.EventSink?) {
                    downloadsSink = events
                }

                override fun onCancel(arguments: Any?) {
                    downloadsSink = null
                }
            })
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, DOWNLOADS_CHANNEL)
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "startHlsDownload" -> {
                        try {
                            val id = call.argument<String>("id") ?: ""
                            val url = call.argument<String>("url") ?: ""
                            val outputPath = call.argument<String>("outputPath") ?: ""
                            val headers = call.argument<Map<*, *>>("headers")
                                ?.entries?.associate {
                                    it.key.toString() to it.value.toString()
                                } ?: emptyMap()
                            val ua = call.argument<String>("userAgent") ?: ""
                            startHlsDownload(id, url, outputPath, headers, ua)
                            result.success(true)
                        } catch (e: Exception) {
                            result.error("hls_download_start", e.message, null)
                        }
                    }
                    "cancelHlsDownload" -> {
                        val id = call.argument<String>("id") ?: ""
                        hlsTransformers.remove(id)?.cancel()
                        result.success(true)
                    }
                    "getHlsProgress" -> {
                        val id = call.argument<String>("id") ?: ""
                        val transformer = hlsTransformers[id]
                        if (transformer == null) {
                            result.success(-1.0)
                        } else {
                            val holder = ProgressHolder()
                            val state = transformer.getProgress(holder)
                            result.success(
                                if (state == Transformer.PROGRESS_STATE_AVAILABLE) {
                                    holder.progress.toDouble()
                                } else {
                                    -1.0
                                }
                            )
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }

    private fun startHlsDownload(
        id: String,
        url: String,
        outputPath: String,
        headers: Map<String, String>,
        userAgent: String,
    ) {
        // Headers are injected by the Dart-side localhost proxy
        // (Transformer has no custom-source hook in Media3 1.8), so
        // the url here already points at 127.0.0.1. The mime type
        // makes the internal factory pick the HLS source.
        val mediaItem = MediaItem.Builder()
            .setUri(Uri.parse(url))
            .setMimeType(androidx.media3.common.MimeTypes.APPLICATION_M3U8)
            .build()
        val edited = EditedMediaItem.Builder(mediaItem).build()
        val transformer = Transformer.Builder(this)
            .setVideoMimeType(androidx.media3.common.MimeTypes.VIDEO_H264)
            .setAudioMimeType(androidx.media3.common.MimeTypes.AUDIO_AAC)
            .addListener(
                object : Transformer.Listener {
                    override fun onCompleted(composition: Composition, result: ExportResult) {
                        hlsTransformers.remove(id)
                        downloadsSink?.success(
                            mapOf(
                                "id" to id,
                                "state" to "completed",
                                "percent" to 100.0,
                            )
                        )
                    }

                    override fun onError(
                        composition: Composition,
                        result: ExportResult,
                        exception: ExportException,
                    ) {
                        hlsTransformers.remove(id)
                        downloadsSink?.success(
                            mapOf(
                                "id" to id,
                                "state" to "error",
                                "error" to (exception.message ?: "Error al muxear el HLS."),
                            )
                        )
                    }
                }
            )
            .build()
        hlsTransformers[id] = transformer
        downloadsHandler.removeCallbacks(hlsProgressTick)
        downloadsHandler.post(hlsProgressTick)
        transformer.start(edited, outputPath)
    }

    /// True when a hardware AV1 decoder exists. Software-only AV1
    /// (c2.android/dav1d) decodes too slowly on some phones and the
    /// picture lags behind the audio (perceived dub desync); the app
    /// then routes those streams to mpv, which hard-syncs to audio.
    private fun hasHardwareAv1(): Boolean {
        try {
            val list = MediaCodecList(MediaCodecList.REGULAR_CODECS)
            for (info in list.codecInfos) {
                if (info.isEncoder) continue
                if (!info.supportedTypes.any { it.equals("video/av01", ignoreCase = true) }) continue
                val name = info.name.lowercase()
                if (!name.startsWith("c2.android") &&
                    !name.startsWith("omx.google") &&
                    !name.contains("dav1d")) {
                    return true
                }
            }
        } catch (_: Exception) {
        }
        return false
    }

    private fun createExoPlayer(flutterEngine: FlutterEngine): Long {
        releaseExoPlayer()
        val entry = flutterEngine.renderer.createSurfaceTexture()
        exoEntry = entry
        val texture: SurfaceTexture = entry.surfaceTexture()
        // Cap renditions at 720p: Zilla's 1080p AV1 decodes in SOFTWARE on
        // phones without hardware AV1 (e.g. Moto G84) and the first frame
        // took >10s; 720p starts several times faster and uses far less
        // data on poor links. If no rendition fits, the selector still
        // picks the closest one above the cap.
        val selector = DefaultTrackSelector(this).apply {
            setParameters(buildUponParameters().setMaxVideoSize(1280, 720))
        }
        // Audio-only sync fixes (dubbed Zilla sounded out of sync while
        // the picture was fine): disable DSP audio offload (its latency
        // is not always compensated on some SoCs) and enable Media3's
        // onAudioPositionAdvancing fix for buggy audio clocks.
        val renderersFactory = object : DefaultRenderersFactory(this@MainActivity) {
            override fun buildAudioSink(
                context: Context,
                enableFloatOutput: Boolean,
                enableAudioTrackPlaybackParams: Boolean
            ): AudioSink {
                return DefaultAudioSink.Builder(context)
                    .setEnableFloatOutput(enableFloatOutput)
                    .setEnableAudioTrackPlaybackParams(enableAudioTrackPlaybackParams)
                    .setAudioProcessors(arrayOf(delayProcessor))
                    .setEnableOnAudioPositionAdvancingFix(true)
                    .setAudioOffloadSupportProvider { _, _ ->
                        AudioOffloadSupport.DEFAULT_UNSUPPORTED
                    }
                    .build()
            }
        }
        val player = ExoPlayer.Builder(this, renderersFactory)
            .setTrackSelector(selector)
            .build()
        exoPlayer = player
        // Media3 1.8 removed setVideoSurfaceTexture: wrap in a Surface.
        val surface = Surface(texture)
        exoSurface = surface
        player.setVideoSurface(surface)
        player.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(state: Int) {
                if (state == Player.STATE_ENDED) {
                    exoSink?.success(mapOf("type" to "completed"))
                }
                emitExoTick(force = true)
            }

            override fun onIsPlayingChanged(isPlaying: Boolean) {
                emitExoTick(force = true)
            }

            override fun onVideoSizeChanged(videoSize: VideoSize) {
                exoSink?.success(
                    mapOf(
                        "type" to "size",
                        "width" to videoSize.width,
                        "height" to videoSize.height
                    )
                )
            }

            override fun onPlayerError(error: PlaybackException) {
                exoSink?.success(
                    mapOf(
                        "type" to "error",
                        "message" to (error.message ?: error.errorCodeName)
                    )
                )
            }
        })
        exoHandler.removeCallbacks(exoTick)
        exoHandler.postDelayed(exoTick, 250)
        return entry.id()
    }

    private fun openExo(
        url: String,
        headers: Map<String, String>,
        startPositionMs: Long,
        autoPlay: Boolean,
        userAgent: String
    ) {
        val player = exoPlayer ?: return
        val httpFactory = DefaultHttpDataSource.Factory()
            .setUserAgent(userAgent)
            .setAllowCrossProtocolRedirects(true)
            .setConnectTimeoutMs(30000)
            .setReadTimeoutMs(30000)
            .setDefaultRequestProperties(headers)
        val uri = Uri.parse(url)
        // Local files (downloaded episodes) must NOT go through the
        // HTTP-only factory (it casts to HttpURLConnection and dies):
        // composite DefaultDataSource handles file/content/http.
        val effectiveFactory: DataSource.Factory =
            if (uri.scheme == "http" || uri.scheme == "https") {
                httpFactory
            } else {
                DefaultDataSource.Factory(this, httpFactory)
            }
        val mediaSource = if (url.contains("m3u8") || url.contains("master.")) {
            HlsMediaSource.Factory(effectiveFactory).createMediaSource(MediaItem.fromUri(uri))
        } else {
            ProgressiveMediaSource.Factory(effectiveFactory).createMediaSource(MediaItem.fromUri(uri))
        }
        // Keep the screen awake while ExoPlayer has media loaded
        // (mpv/media_kit does this itself; ExoPlayer doesn't).
        window.addFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        player.setMediaSource(mediaSource)
        player.prepare()
        if (startPositionMs > 0) {
            player.seekTo(startPositionMs)
        }
        player.playWhenReady = autoPlay
        exoLastTick = null
        emitExoTick(force = true)
    }

    private fun emitExoTick(force: Boolean) {
        val player = exoPlayer ?: return
        val duration = player.duration
        val tick = mapOf<String, Any>(
            "type" to "tick",
            "positionMs" to player.currentPosition.coerceAtLeast(0L),
            "durationMs" to if (duration == C.TIME_UNSET || duration < 0L) 0L else duration,
            // playWhenReady (not isPlaying): matches media_kit's "playing"
            // semantics during buffering, which sync logic relies on.
            "playing" to player.playWhenReady,
            "buffering" to (player.playbackState == Player.STATE_BUFFERING)
        )
        if (!force && tick == exoLastTick) return
        exoLastTick = tick
        exoSink?.success(tick)
    }

    private fun releaseExoPlayer() {
        window.clearFlags(WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON)
        exoHandler.removeCallbacks(exoTick)
        exoPlayer?.stop()
        exoPlayer?.release()
        exoPlayer = null
        exoSurface?.release()
        exoSurface = null
        exoEntry?.release()
        exoEntry = null
        exoLastTick = null
    }


    /// Finds the first android.webkit.WebView in the hierarchy and
    /// dispatches a DOWN/UP MotionEvent tap at CSS-pixel coords
    /// (converted with display density). Returns tapped count.
    private fun dispatchTapToWebView(xCss: Double, yCss: Double): Int {
        val root = window.decorView as View
        val webViews = mutableListOf<WebView>()
        fun walk(v: View) {
            if (v is WebView) webViews.add(v)
            if (v is android.view.ViewGroup) {
                for (i in 0 until v.childCount) walk(v.getChildAt(i))
            }
        }
        walk(root)
        if (webViews.isEmpty()) return 0
        val density = resources.displayMetrics.density.toDouble()
        val x = (xCss * density).toFloat()
        val y = (yCss * density).toFloat()
        val now = android.os.SystemClock.uptimeMillis()
        var tapped = 0
        for (wv in webViews) {
            val down = MotionEvent.obtain(now, now, MotionEvent.ACTION_DOWN, x, y, 0)
            val up = MotionEvent.obtain(now, now + 90, MotionEvent.ACTION_UP, x, y, 0)
            wv.dispatchTouchEvent(down)
            wv.dispatchTouchEvent(up)
            down.recycle()
            up.recycle()
            tapped++
            break
        }
        return tapped
    }

    override fun onDestroy() {
        releaseExoPlayer()
        exoSink = null
        downloadsHandler.removeCallbacks(hlsProgressTick)
        for ((_, transformer) in hlsTransformers) {
            try {
                transformer.cancel()
            } catch (_: Exception) {
            }
        }
        hlsTransformers.clear()
        downloadsSink = null
        super.onDestroy()
    }

    // Home/Recents press: if a video is playing, drop into PiP instead of
    // just going to the background.
    override fun onUserLeaveHint() {
        super.onUserLeaveHint()
        if (videoActive) enterPipIfPossible()
    }

    private fun enterPipIfPossible(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.O) return false
        if (!packageManager.hasSystemFeature(PackageManager.FEATURE_PICTURE_IN_PICTURE)) {
            return false
        }
        return try {
            val params = PictureInPictureParams.Builder()
                .setAspectRatio(Rational(16, 9))
                .build()
            enterPictureInPictureMode(params)
            true
        } catch (_: IllegalStateException) {
            false
        }
    }
}

/// Buffers PCM audio by [delayMs]. Positive values hold audio back
/// (audio later); negative values DROP that much audio once (audio
/// earlier — it cannot be pre-rolled). Used by the /audio chat
/// command to shift one device's audio ±60s.
///
/// The shift is applied when [delayMs] CHANGES (tracked via
/// [appliedDelayMs]), not only on flush(): ExoPlayer flushes
/// processors on seeks, so the old flush-only negative path never
/// moved anything during normal playback.
class DelayAudioProcessor : AudioProcessor {
    @Volatile
    var delayMs: Int = 0

    private var appliedDelayMs: Int = 0
    private var inputFormat: AudioProcessor.AudioFormat? = null
    private var outputFormat: AudioProcessor.AudioFormat? = null
    private val queue = ArrayDeque<ByteArray>()
    private var queuedBytes = 0
    private var pendingDropBytes = 0
    private var outBuffer: ByteBuffer = AudioProcessor.EMPTY_BUFFER
    private var ended = false

    override fun configure(inputFormat: AudioProcessor.AudioFormat): AudioProcessor.AudioFormat {
        this.inputFormat = inputFormat
        val out = AudioProcessor.AudioFormat(
            inputFormat.sampleRate,
            inputFormat.channelCount,
            inputFormat.encoding
        )
        outputFormat = out
        return out
    }

    override fun queueInput(inputBuffer: ByteBuffer) {
        if (!inputBuffer.hasRemaining()) return
        val f = inputFormat
        // Apply a delay change immediately, mid-stream.
        if (f != null && delayMs != appliedDelayMs) {
            val delta = delayBytesFor(f, delayMs) - delayBytesFor(f, appliedDelayMs)
            if (delta < 0) {
                var toDrop = -delta
                // Drop from the buffered backlog first, then carry the
                // remainder into the incoming stream.
                while (toDrop > 0 && queue.isNotEmpty()) {
                    val head = queue.peek()!!
                    if (head.size <= toDrop) {
                        toDrop -= head.size
                        queuedBytes -= head.size
                        queue.poll()
                    } else {
                        val rest = head.copyOfRange(toDrop, head.size)
                        queue.poll()
                        queue.addFirst(rest)
                        queuedBytes -= toDrop
                        toDrop = 0
                    }
                }
                pendingDropBytes += toDrop
            }
            appliedDelayMs = delayMs
        }
        var bytes = ByteArray(inputBuffer.remaining())
        inputBuffer.get(bytes)
        if (pendingDropBytes > 0) {
            val skip = minOf(pendingDropBytes, bytes.size)
            bytes = bytes.copyOfRange(skip, bytes.size)
            pendingDropBytes -= skip
            if (bytes.isEmpty()) return
        }
        queue.add(bytes)
        queuedBytes += bytes.size
        drain()
    }

    override fun queueEndOfStream() {
        ended = true
        if (inputFormat == null) return
        // Emit the held-back tail at the very end of stream.
        drain(keepOverride = 0)
    }

    override fun isEnded(): Boolean = ended && queue.isEmpty()

    override fun isActive(): Boolean = inputFormat != null

    override fun flush() {
        queue.clear()
        queuedBytes = 0
        ended = false
        outBuffer = AudioProcessor.EMPTY_BUFFER
        // Re-apply the current shift from the seek point onward.
        appliedDelayMs = delayMs
        val f = inputFormat
        if (f != null) {
            val d = delayBytesFor(f, delayMs)
            pendingDropBytes = if (d < 0) -d else 0
        } else {
            pendingDropBytes = 0
        }
    }

    override fun getOutput(): ByteBuffer = outBuffer

    override fun reset() {
        flush()
        inputFormat = null
        outputFormat = null
        appliedDelayMs = 0
    }

    private fun delayBytesFor(f: AudioProcessor.AudioFormat, ms: Int): Int {
        val bytesPerSample = when (f.encoding) {
            C.ENCODING_PCM_FLOAT -> 4
            C.ENCODING_PCM_24BIT -> 3
            else -> 2
        }
        return (ms.toLong() * f.sampleRate * f.channelCount * bytesPerSample / 1000).toInt()
    }

    private fun drain(keepOverride: Int? = null) {
        val f = inputFormat ?: return
        val keep = keepOverride ?: maxOf(0, delayBytesFor(f, delayMs))
        val bos = java.io.ByteArrayOutputStream()
        while (queue.isNotEmpty() && queuedBytes > keep) {
            val head = queue.peek()!!
            val canEmit = queuedBytes - keep
            if (head.size <= canEmit) {
                bos.write(queue.poll())
                queuedBytes -= head.size
            } else {
                bos.write(head.copyOf(canEmit))
                queue.poll()
                queue.addFirst(head.copyOfRange(canEmit, head.size))
                queuedBytes -= canEmit
            }
        }
        val arr = bos.toByteArray()
        outBuffer = if (arr.isEmpty()) AudioProcessor.EMPTY_BUFFER else ByteBuffer.wrap(arr)
    }
}
