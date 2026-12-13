package uz.shs.better_player_plus

import android.annotation.SuppressLint
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.Context
import android.content.Intent
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.net.Uri
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.support.v4.media.MediaMetadataCompat
import android.support.v4.media.session.MediaSessionCompat
import android.support.v4.media.session.PlaybackStateCompat
import uz.shs.better_player_plus.DataSourceUtils.getUserAgent
import uz.shs.better_player_plus.DataSourceUtils.isHTTP
import uz.shs.better_player_plus.DataSourceUtils.getDataSourceFactory
import io.flutter.plugin.common.EventChannel
import io.flutter.plugin.common.MethodChannel
import androidx.media3.ui.PlayerNotificationManager
import androidx.work.WorkManager
import androidx.work.WorkInfo
import androidx.media3.ui.PlayerNotificationManager.MediaDescriptionAdapter
import androidx.media3.ui.PlayerNotificationManager.BitmapCallback
import androidx.work.OneTimeWorkRequest
import android.util.Log
import androidx.annotation.OptIn
import androidx.lifecycle.Observer
import androidx.media3.extractor.DefaultExtractorsFactory
import io.flutter.plugin.common.EventChannel.EventSink
import androidx.work.Data
import androidx.media3.common.AudioAttributes
import androidx.media3.common.C
import androidx.media3.common.ForwardingPlayer
import androidx.media3.common.MediaItem
import androidx.media3.common.PlaybackException
import androidx.media3.common.PlaybackParameters
import androidx.media3.common.MimeTypes
import androidx.media3.common.Player
import androidx.media3.common.VideoSize
import androidx.media3.common.Timeline
import androidx.media3.common.TrackSelectionOverride
import androidx.media3.common.util.UnstableApi
import androidx.media3.common.util.Util
import androidx.media3.datasource.DataSource
import androidx.media3.datasource.DefaultDataSource
import androidx.media3.datasource.DefaultHttpDataSource
import androidx.media3.exoplayer.DefaultLoadControl
import androidx.media3.exoplayer.DefaultRenderersFactory
import androidx.media3.exoplayer.mediacodec.MediaCodecUtil
import androidx.media3.exoplayer.ExoPlayer
import androidx.media3.exoplayer.LoadControl
import androidx.media3.exoplayer.dash.DashMediaSource
import androidx.media3.exoplayer.dash.DefaultDashChunkSource
import androidx.media3.exoplayer.drm.DefaultDrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManager
import androidx.media3.exoplayer.drm.DrmSessionManagerProvider
import androidx.media3.exoplayer.drm.DummyExoMediaDrm
import androidx.media3.exoplayer.drm.FrameworkMediaDrm
import androidx.media3.exoplayer.drm.HttpMediaDrmCallback
import androidx.media3.exoplayer.drm.LocalMediaDrmCallback
import androidx.media3.exoplayer.drm.UnsupportedDrmException
import androidx.media3.exoplayer.hls.HlsMediaSource
import androidx.media3.exoplayer.smoothstreaming.DefaultSsChunkSource
import androidx.media3.exoplayer.smoothstreaming.SsMediaSource
import androidx.media3.exoplayer.source.ClippingMediaSource
import androidx.media3.exoplayer.source.MediaSource
import androidx.media3.exoplayer.source.ProgressiveMediaSource
import androidx.media3.exoplayer.trackselection.DefaultTrackSelector
import java.io.File
import java.lang.Exception
import java.lang.IllegalStateException
import java.util.*
import kotlin.math.max
import kotlin.math.min
import androidx.core.net.toUri

@UnstableApi
internal class BetterPlayer(
    context: Context,
    private val eventChannel: EventChannel,
    private val videoOutput: VideoOutput,
    customDefaultLoadControl: CustomDefaultLoadControl?,
    preferSoftwareVideoDecoder: Boolean,
    // PILEUS PATCH: device-level video height cap (0 = none), kept through
    // every "auto" reset of the track selector — see setTrackParameters.
    private val maxVideoHeight: Int,
    // PILEUS PATCH: "videoStats" event period for field diagnostics (0 = off).
    private val statsIntervalMs: Int,
    result: MethodChannel.Result
) {
    private val exoPlayer: ExoPlayer?
    private val eventSink = QueuingEventSink()
    private val trackSelector: DefaultTrackSelector = DefaultTrackSelector(context)
    private val loadControl: LoadControl
    private var isInitialized = false
    private var key: String? = null
    private var playerNotificationManager: PlayerNotificationManager? = null
    private var refreshHandler: Handler? = null
    private var refreshRunnable: Runnable? = null
    private var exoPlayerEventListener: Player.Listener? = null
    private var bitmap: Bitmap? = null
    private var mediaSession: MediaSessionCompat? = null
    private var drmSessionManager: DrmSessionManager? = null
    private val workManager: WorkManager
    private val workerObserverMap: HashMap<UUID, Observer<WorkInfo?>>
    private val customDefaultLoadControl: CustomDefaultLoadControl =
        customDefaultLoadControl ?: CustomDefaultLoadControl()
    private var lastSendBufferedPosition = 0L

    // PILEUS PATCH: frozen-picture watchdog, see checkVideoFrozen().
    private val frozenHandler = Handler(Looper.getMainLooper())
    private val frozenRunnable = object : Runnable {
        override fun run() {
            checkVideoFrozen()
            checkDecoderStall()
            checkLiveLatency()
            maybeSendVideoStats()
            frozenHandler.postDelayed(this, FROZEN_CHECK_INTERVAL_MS)
        }
    }
    private var frozenLastRendered = -1
    private var frozenLastPosition = 0L
    private var frozenTicks = 0
    private var frozenReattached = false
    private var statsElapsedMs = 0L
    // PILEUS PATCH: decoder-stall detector, see checkDecoderStall().
    private var stallTicks = 0
    private var stallLastRendered = -1
    private var stallReported = false
    // PILEUS PATCH: BehindLiveWindowException recoveries, see onPlayerError.
    private val liveWindowRecoveries = ArrayDeque<Long>()
    // PILEUS PATCH: last jump back to the live target, see checkLiveLatency().
    private var lastLiveJump = 0L

    init {
        val loadBuilder = DefaultLoadControl.Builder()
        loadBuilder.setBufferDurationsMs(
            this.customDefaultLoadControl.minBufferMs,
            this.customDefaultLoadControl.maxBufferMs,
            this.customDefaultLoadControl.bufferForPlaybackMs,
            this.customDefaultLoadControl.bufferForPlaybackAfterRebufferMs
        )
        loadControl = loadBuilder.build()
        val renderersFactory = DefaultRenderersFactory(context)
            .setEnableDecoderFallback(true)
        // PILEUS PATCH: per-device "decodifica video software". Software
        // video decoders first, the hardware ones stay behind them as the
        // fallback (decoder fallback is on). Audio keeps the default order.
        if (preferSoftwareVideoDecoder) {
            renderersFactory.setMediaCodecSelector { mimeType, requiresSecureDecoder, requiresTunnelingDecoder ->
                val infos = MediaCodecUtil.getDecoderInfos(
                    mimeType, requiresSecureDecoder, requiresTunnelingDecoder
                )
                if (MimeTypes.isVideo(mimeType)) infos.sortedBy { if (it.softwareOnly) 0 else 1 } else infos
            }
        }
        exoPlayer = ExoPlayer.Builder(context)
            .setRenderersFactory(renderersFactory)
            .setTrackSelector(trackSelector)
            .setLoadControl(loadControl)
            .build()
        if (maxVideoHeight > 0) {
            trackSelector.setParameters(
                trackSelector.buildUponParameters().setMaxVideoSize(Int.MAX_VALUE, maxVideoHeight)
            )
        }
        workManager = WorkManager.getInstance(context)
        workerObserverMap = HashMap()
        setupVideoPlayer(eventChannel, result)
    }

    @OptIn(UnstableApi::class)
    fun setDataSource(
        context: Context,
        key: String?,
        dataSource: String?,
        formatHint: String?,
        result: MethodChannel.Result,
        headers: Map<String, String>?,
        useCache: Boolean,
        maxCacheSize: Long,
        maxCacheFileSize: Long,
        overriddenDuration: Long,
        licenseUrl: String?,
        drmHeaders: Map<String, String>?,
        cacheKey: String?,
        clearKey: String?
    ) {
        this.key = key
        isInitialized = false
        stallTicks = 0
        stallLastRendered = -1
        stallReported = false
        val uri = dataSource?.toUri()
        var dataSourceFactory: DataSource.Factory?
        val userAgent = getUserAgent(headers)
        if (!licenseUrl.isNullOrEmpty()) {
            val httpMediaDrmCallback =
                HttpMediaDrmCallback(licenseUrl, DefaultHttpDataSource.Factory())
            if (drmHeaders != null) {
                for ((drmKey, drmValue) in drmHeaders) {
                    httpMediaDrmCallback.setKeyRequestProperty(drmKey, drmValue)
                }
            }
            val drmSchemeUuid = Util.getDrmUuid("widevine")
            if (drmSchemeUuid != null) {
                drmSessionManager = DefaultDrmSessionManager.Builder()
                    .setUuidAndExoMediaDrmProvider(
                        drmSchemeUuid
                    ) { uuid: UUID? ->
                        try {
                            val mediaDrm = FrameworkMediaDrm.newInstance(uuid!!)
                            // Force L3.
                            mediaDrm.setPropertyString("securityLevel", "L3")
                            return@setUuidAndExoMediaDrmProvider mediaDrm
                        } catch (_: UnsupportedDrmException) {
                            return@setUuidAndExoMediaDrmProvider DummyExoMediaDrm()
                        }
                    }
                    .setMultiSession(false)
                    .build(httpMediaDrmCallback)
            }
        } else if (!clearKey.isNullOrEmpty()) {
            drmSessionManager = DefaultDrmSessionManager.Builder()
                .setUuidAndExoMediaDrmProvider(
                    C.CLEARKEY_UUID,
                    FrameworkMediaDrm.DEFAULT_PROVIDER
                ).build(LocalMediaDrmCallback(clearKey.toByteArray()))
        } else {
            drmSessionManager = null
        }
        if (isHTTP(uri)) {
            dataSourceFactory = getDataSourceFactory(userAgent, headers)
            if (useCache && maxCacheSize > 0 && maxCacheFileSize > 0) {
                dataSourceFactory = CacheDataSourceFactory(
                    context,
                    maxCacheSize,
                    maxCacheFileSize,
                    dataSourceFactory
                )
            }
        } else {
            dataSourceFactory = DefaultDataSource.Factory(context)
        }
        val mediaSource = buildMediaSource(uri, dataSourceFactory, formatHint, cacheKey, context)
        if (overriddenDuration != 0L) {
            val clippingMediaSource = ClippingMediaSource.Builder(mediaSource)
                .setStartPositionMs(0)
                .setEndPositionMs(overriddenDuration * 1000)
                .build()
            exoPlayer?.setMediaSource(clippingMediaSource)
        } else {
            exoPlayer?.setMediaSource(mediaSource)
        }
        exoPlayer?.prepare()
        result.success(null)
    }

    fun setupPlayerNotification(
        context: Context, title: String, author: String?,
        imageUrl: String?, notificationChannelName: String?,
        activityName: String
    ) {
        BetterPlayerForegroundService.start(context, title, activityName)
        val mediaDescriptionAdapter: MediaDescriptionAdapter = object : MediaDescriptionAdapter {
            override fun getCurrentContentTitle(player: Player): String {
                return title
            }

            @SuppressLint("UnspecifiedImmutableFlag")
            override fun createCurrentContentIntent(player: Player): PendingIntent? {
                val packageName = context.applicationContext.packageName
                val notificationIntent = Intent()
                notificationIntent.setClassName(
                    packageName,
                    "$packageName.$activityName"
                )
                notificationIntent.flags = (Intent.FLAG_ACTIVITY_CLEAR_TOP
                        or Intent.FLAG_ACTIVITY_SINGLE_TOP)
                return PendingIntent.getActivity(
                    context, 0,
                    notificationIntent,
                    PendingIntent.FLAG_IMMUTABLE
                )
            }

            override fun getCurrentContentText(player: Player): String? {
                return author
            }

            override fun getCurrentLargeIcon(
                player: Player,
                callback: BitmapCallback
            ): Bitmap? {
                if (imageUrl == null) {
                    return null
                }
                if (bitmap != null) {
                    return bitmap
                }
                val imageWorkRequest = OneTimeWorkRequest.Builder(ImageWorker::class.java)
                    .addTag(imageUrl)
                    .setInputData(
                        Data.Builder()
                            .putString(BetterPlayerPlugin.URL_PARAMETER, imageUrl)
                            .build()
                    )
                    .build()
                workManager.enqueue(imageWorkRequest)
                val workInfoObserver = Observer { workInfo: WorkInfo? ->
                    try {
                        if (workInfo != null) {
                            val state = workInfo.state
                            if (state == WorkInfo.State.SUCCEEDED) {
                                val outputData = workInfo.outputData
                                val filePath =
                                    outputData.getString(BetterPlayerPlugin.FILE_PATH_PARAMETER)
                                //Bitmap here is already processed and it's very small, so it won't
                                //break anything.
                                bitmap = BitmapFactory.decodeFile(filePath)
                                bitmap?.let { bitmap ->
                                    callback.onBitmap(bitmap)
                                }
                            }
                            if (state == WorkInfo.State.SUCCEEDED || state == WorkInfo.State.CANCELLED || state == WorkInfo.State.FAILED) {
                                val uuid = imageWorkRequest.id
                                val observer = workerObserverMap.remove(uuid)
                                if (observer != null) {
                                    workManager.getWorkInfoByIdLiveData(uuid)
                                        .removeObserver(observer)
                                }
                            }
                        }
                    } catch (exception: Exception) {
                        Log.e(TAG, "Image select error: $exception")
                    }
                }
                val workerUuid = imageWorkRequest.id
                workManager.getWorkInfoByIdLiveData(workerUuid)
                    .observeForever(workInfoObserver)
                workerObserverMap[workerUuid] = workInfoObserver
                return null
            }
        }
        var playerNotificationChannelName = notificationChannelName
        if (notificationChannelName == null) {
            if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O) {
                val importance = NotificationManager.IMPORTANCE_LOW
                val channel = NotificationChannel(
                    DEFAULT_NOTIFICATION_CHANNEL,
                    DEFAULT_NOTIFICATION_CHANNEL, importance
                )
                channel.description = DEFAULT_NOTIFICATION_CHANNEL
                val notificationManager = context.getSystemService(
                    NotificationManager::class.java
                )
                notificationManager.createNotificationChannel(channel)
                playerNotificationChannelName = DEFAULT_NOTIFICATION_CHANNEL
            }
        }

        playerNotificationManager = PlayerNotificationManager.Builder(
            context, NOTIFICATION_ID,
            playerNotificationChannelName!!
        ).setMediaDescriptionAdapter(mediaDescriptionAdapter).build()

        playerNotificationManager?.apply {

            exoPlayer?.let {
                setPlayer(ForwardingPlayer(exoPlayer))
                setUseNextAction(false)
                setUsePreviousAction(false)
                setUseStopAction(false)
            }
        }

        refreshHandler = Handler(Looper.getMainLooper())
        refreshRunnable = Runnable {
            val playbackState: PlaybackStateCompat = if (exoPlayer?.isPlaying == true) {
                PlaybackStateCompat.Builder()
                    .setActions(PlaybackStateCompat.ACTION_SEEK_TO)
                    .setState(PlaybackStateCompat.STATE_PLAYING, position, 1.0f)
                    .build()
            } else {
                PlaybackStateCompat.Builder()
                    .setActions(PlaybackStateCompat.ACTION_SEEK_TO)
                    .setState(PlaybackStateCompat.STATE_PAUSED, position, 1.0f)
                    .build()
            }
            mediaSession?.setPlaybackState(playbackState)
            refreshHandler?.postDelayed(refreshRunnable!!, 1000)
        }
        refreshHandler?.postDelayed(refreshRunnable!!, 0)
        exoPlayerEventListener = object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                mediaSession?.setMetadata(
                    MediaMetadataCompat.Builder()
                        .putLong(MediaMetadataCompat.METADATA_KEY_DURATION, getDuration())
                        .build()
                )
            }
        }
        exoPlayerEventListener?.let { exoPlayerEventListener ->
            exoPlayer?.addListener(exoPlayerEventListener)
        }
        exoPlayer?.seekTo(0)
    }

    fun disposeRemoteNotifications() {
        exoPlayerEventListener?.let { exoPlayerEventListener ->
            exoPlayer?.removeListener(exoPlayerEventListener)
        }
        if (refreshHandler != null) {
            refreshHandler?.removeCallbacksAndMessages(null)
            refreshHandler = null
            refreshRunnable = null
        }
        if (playerNotificationManager != null) {
            playerNotificationManager?.setPlayer(null)
        }
        bitmap = null
    }

    private fun buildMediaSource(
        uri: Uri?,
        mediaDataSourceFactory: DataSource.Factory,
        formatHint: String?,
        cacheKey: String?,
        context: Context
    ): MediaSource {
        val type: Int
        if (formatHint == null) {
            var lastPathSegment = uri?.lastPathSegment
            if (lastPathSegment == null) {
                lastPathSegment = ""
            }
            // PILEUS PATCH: a path without an extension (a proxied live,
            // "/stream/abc") has no [1]: the IndexOutOfBounds killed the whole
            // app. No extension → let ExoPlayer sniff the content.
            val ext = lastPathSegment.substringAfterLast('.', "")
            type = if (ext.isEmpty()) C.CONTENT_TYPE_OTHER
                else Util.inferContentTypeForExtension(ext)
        } else {
            type = when (formatHint) {
                FORMAT_SS -> C.CONTENT_TYPE_SS
                FORMAT_DASH -> C.CONTENT_TYPE_DASH
                FORMAT_HLS -> C.CONTENT_TYPE_HLS
                FORMAT_OTHER -> C.CONTENT_TYPE_OTHER
                else -> -1
            }
        }
        val mediaItemBuilder = MediaItem.Builder()
        mediaItemBuilder.setUri(uri)
        // PILEUS PATCH: live catch-up. ExoPlayer already steers a live
        // stream towards its target distance from the edge (the playlist's
        // HOLD-BACK / EXT-X-START) by nudging the speed; widen the default
        // 0.97–1.03 so a device that fell a few seconds behind rejoins the
        // others sooner. Pitch is preserved. No effect on VOD.
        mediaItemBuilder.setLiveConfiguration(
            MediaItem.LiveConfiguration.Builder()
                .setMinPlaybackSpeed(LIVE_MIN_SPEED)
                .setMaxPlaybackSpeed(LIVE_MAX_SPEED)
                .build()
        )
        if (!cacheKey.isNullOrEmpty()) {
            mediaItemBuilder.setCustomCacheKey(cacheKey)
        }
        val mediaItem = mediaItemBuilder.build()
        val drmSessionManagerProvider: DrmSessionManagerProvider? = drmSessionManager?.let { drmSessionManager ->
            DrmSessionManagerProvider { drmSessionManager }
        }

        return when (type) {
            C.CONTENT_TYPE_SS -> SsMediaSource.Factory(
                DefaultSsChunkSource.Factory(mediaDataSourceFactory),
                DefaultDataSource.Factory(context, mediaDataSourceFactory)
            ).apply {
                if (drmSessionManagerProvider != null) {
                    setDrmSessionManagerProvider(drmSessionManagerProvider)
                }
            }.createMediaSource(mediaItem)

            C.CONTENT_TYPE_DASH -> DashMediaSource.Factory(
                DefaultDashChunkSource.Factory(mediaDataSourceFactory),
                DefaultDataSource.Factory(context, mediaDataSourceFactory)
            ).apply {
                if (drmSessionManagerProvider != null) {
                    setDrmSessionManagerProvider(drmSessionManagerProvider)
                }
            }.createMediaSource(mediaItem)

            C.CONTENT_TYPE_HLS -> HlsMediaSource.Factory(mediaDataSourceFactory)
                .apply {
                    if (drmSessionManagerProvider != null) {
                        setDrmSessionManagerProvider(drmSessionManagerProvider)
                    }
                }.createMediaSource(mediaItem)

            C.CONTENT_TYPE_OTHER -> ProgressiveMediaSource.Factory(
                mediaDataSourceFactory,
                DefaultExtractorsFactory()
            ).apply {
                if (drmSessionManagerProvider != null) {
                    setDrmSessionManagerProvider(drmSessionManagerProvider)
                }
            }.createMediaSource(mediaItem)

            else -> {
                throw IllegalStateException("Unsupported type: $type")
            }
        }
    }

    private fun setupVideoPlayer(
        eventChannel: EventChannel, result: MethodChannel.Result
    ) {
        eventChannel.setStreamHandler(
            object : EventChannel.StreamHandler {
                override fun onListen(o: Any?, sink: EventSink) {
                    eventSink.setDelegate(sink)
                }

                override fun onCancel(o: Any?) {
                    eventSink.setDelegate(null)
                }
            },
        )
        exoPlayer?.let { videoOutput.attach(it) }
        frozenHandler.postDelayed(frozenRunnable, FROZEN_CHECK_INTERVAL_MS)
        // Pileus patch 15: audio focus handled (upstream passed `true`, i.e.
        // mix with others = no focus): a phone call, the assistant or
        // another app's audio pauses the video (and a transient loss
        // resumes it), instead of the system just muting it.
        setAudioAttributes(exoPlayer, false)
        exoPlayer?.addListener(object : Player.Listener {
            override fun onPlaybackStateChanged(playbackState: Int) {
                when (playbackState) {
                    Player.STATE_BUFFERING -> {
                        sendBufferingUpdate(true)
                        val event: MutableMap<String, Any> = HashMap()
                        event["event"] = "bufferingStart"
                        eventSink.success(event)
                    }

                    Player.STATE_READY -> {
                        if (!isInitialized) {
                            isInitialized = true
                            sendInitialized()
                        }
                        val event: MutableMap<String, Any> = HashMap()
                        event["event"] = "bufferingEnd"
                        eventSink.success(event)
                    }

                    Player.STATE_ENDED -> {
                        val event: MutableMap<String, Any?> = HashMap()
                        event["event"] = "completed"
                        event["key"] = key
                        eventSink.success(event)
                    }

                    Player.STATE_IDLE -> {
                        //no-op
                    }
                }
            }

            // PILEUS PATCH: upstream only ever reported the video size once,
            // in "initialized", from whatever videoFormat ExoPlayer had at the
            // first STATE_READY — 0x0 if the video format wasn't known yet
            // (Dart then laid the picture out as a 1x1 square), never updated
            // after an ABR switch to a variant with different proportions
            // (upstream issues #112/#113), and ignoring non-square pixels.
            override fun onVideoSizeChanged(videoSize: VideoSize) {
                val size = displaySize(
                    videoSize.width, videoSize.height, videoSize.pixelWidthHeightRatio,
                    exoPlayer?.videoFormat?.rotationDegrees ?: 0
                ) ?: return
                val event: MutableMap<String, Any> = HashMap()
                event["event"] = "videoSizeChanged"
                event["width"] = size.first
                event["height"] = size.second
                eventSink.success(event)
            }

            override fun onPlayerError(error: PlaybackException) {
                // PILEUS PATCH: a live stream that fell behind the playlist's
                // window (typically after a network dip) is not fatal —
                // rejoin the live edge in place, the way Media3's own docs
                // recommend. Rate-limited so a stream that keeps falling
                // behind still surfaces as an error.
                if (error.errorCode == PlaybackException.ERROR_CODE_BEHIND_LIVE_WINDOW &&
                    recoverBehindLiveWindow()
                ) {
                    return
                }
                eventSink.error("VideoError", "Video player had error $error", "")
            }

            // PILEUS PATCH (upstream 1.3.5–2.0.0 used onIsPlayingChanged here).
            // isPlaying also drops to false on every STATE_BUFFERING (rebuffer,
            // seek), and Dart's VideoPlayerController answers a "pause" event
            // by calling pause() → playWhenReady = false: every rebuffer left
            // the player paused for good once the buffer refilled.
            // playWhenReady only changes on a real pause/play — Dart's own
            // calls, audio focus loss, audio becoming noisy (headphones
            // unplugged), the media notification — so those still reach Dart
            // while a rebuffer no longer does.
            override fun onPlayWhenReadyChanged(playWhenReady: Boolean, reason: Int) {
                val event: MutableMap<String, Any> = HashMap()
                event["event"] = if (playWhenReady) "play" else "pause"
                eventSink.success(event)
            }
        })
        val reply: MutableMap<String, Any> = HashMap()
        reply["textureId"] = videoOutput.id()
        result.success(reply)
    }

    fun sendBufferingUpdate(isFromBufferingStart: Boolean) {
        val bufferedPosition = exoPlayer?.bufferedPosition ?: 0L
        if (isFromBufferingStart || bufferedPosition != lastSendBufferedPosition) {
            val event: MutableMap<String, Any> = HashMap()
            event["event"] = "bufferingUpdate"
            val range: List<Number?> = listOf(0, bufferedPosition)
            // iOS supports a list of buffered ranges, so here is a list with a single range.
            event["values"] = listOf(range)
            eventSink.success(event)
            lastSendBufferedPosition = bufferedPosition
        }
    }

    @Suppress("DEPRECATION")
    private fun setAudioAttributes(exoPlayer: ExoPlayer?, mixWithOthers: Boolean) {
        exoPlayer?.setAudioAttributes(
            AudioAttributes.Builder()
                .setContentType(C.AUDIO_CONTENT_TYPE_MOVIE)
                .build(),
            !mixWithOthers
        )
    }

    fun play() {
        exoPlayer?.playWhenReady = true
    }

    fun pause() {
        exoPlayer?.playWhenReady = false
    }

    fun setLooping(value: Boolean) {
        exoPlayer?.repeatMode = if (value) Player.REPEAT_MODE_ALL else Player.REPEAT_MODE_OFF
    }

    fun setVolume(value: Double) {
        val bracketedValue = max(0.0, min(1.0, value))
            .toFloat()
        exoPlayer?.volume = bracketedValue
    }

    fun setSpeed(value: Double) {
        val bracketedValue = value.toFloat()
        val playbackParameters = PlaybackParameters(bracketedValue)
        exoPlayer?.playbackParameters = playbackParameters
    }

    // PILEUS PATCH: a height cap for the automatic quality that changes
    // while playing — mycelium measures the real CDN speed (the proxy's
    // warm cache hides it from ExoPlayer's own bandwidth meter) and tells
    // the app the tallest variant it carries. 0 = none. Never above the
    // device's own cap (maxVideoHeight), never over a quality picked by hand.
    private var autoVideoCap: Int = 0
    private var manualTrack: Boolean = false

    private fun effectiveAutoCap(): Int = when {
        maxVideoHeight > 0 && autoVideoCap > 0 -> min(maxVideoHeight, autoVideoCap)
        maxVideoHeight > 0 -> maxVideoHeight
        else -> autoVideoCap
    }

    fun setAutoVideoCap(height: Int) {
        autoVideoCap = max(0, height)
        if (manualTrack) return
        val builder = trackSelector.buildUponParameters().clearVideoSizeConstraints()
        val cap = effectiveAutoCap()
        if (cap > 0) builder.setMaxVideoSize(Int.MAX_VALUE, cap)
        trackSelector.setParameters(builder)
    }

    fun setTrackParameters(width: Int, height: Int, bitrate: Int) {
        manualTrack = !(width == 0 && height == 0 && bitrate == 0)
        val parametersBuilder = trackSelector.buildUponParameters()
        if (width != 0 && height != 0) {
            parametersBuilder.setMaxVideoSize(width, height)
        }
        if (bitrate != 0) {
            parametersBuilder.setMaxVideoBitrate(bitrate)
        }
        if (width == 0 && height == 0 && bitrate == 0) {
            parametersBuilder.clearVideoSizeConstraints()
            parametersBuilder.setMaxVideoBitrate(Int.MAX_VALUE)
            // PILEUS PATCH: "auto" still honours the device's height cap
            // and the measured-speed one (setAutoVideoCap).
            val cap = effectiveAutoCap()
            if (cap > 0) {
                parametersBuilder.setMaxVideoSize(Int.MAX_VALUE, cap)
            }
        }
        trackSelector.setParameters(parametersBuilder)
    }

    fun seekTo(location: Int) {
        exoPlayer?.seekTo(location.toLong())
    }

    val position: Long
        get() = exoPlayer?.currentPosition ?: 0L

    val absolutePosition: Long
        get() {
            exoPlayer?.let { player ->
                val timeline = player.currentTimeline
                if (!timeline.isEmpty) {
                    val windowStartTimeMs =
                        timeline.getWindow(0, Timeline.Window()).windowStartTimeMs
                    val pos = player.currentPosition
                    return windowStartTimeMs + pos
                }
            }
            return exoPlayer?.currentPosition ?: 0L
        }

    private fun sendInitialized() {
        if (isInitialized) {
            val event: MutableMap<String, Any?> = HashMap()
            event["event"] = "initialized"
            event["key"] = key
            event["duration"] = getDuration()
            exoPlayer?.let { player ->
                player.videoFormat?.let { videoFormat ->
                    val rotationDegrees = videoFormat.rotationDegrees
                    // PILEUS PATCH: display size (pixel aspect ratio applied,
                    // swapped for portrait rotation) — see displaySize().
                    displaySize(
                        videoFormat.width, videoFormat.height,
                        videoFormat.pixelWidthHeightRatio, rotationDegrees
                    )?.let { (width, height) ->
                        event["width"] = width
                        event["height"] = height
                    }
                    // Unless the producer applies the rotation itself, frames arrive unrotated
                    // and the Dart side has to rotate the texture.
                    event["rotationCorrection"] =
                        if (videoOutput.handlesCropAndRotation()) 0 else rotationDegrees
                }
            }
            eventSink.success(event)
        }
    }

    private fun getDuration(): Long = exoPlayer?.duration ?: 0L

    /**
     * Create media session which will be used in notifications, pip mode.
     *
     * @param context                - android context
     * @return - configured MediaSession instance
     */
    @SuppressLint("InlinedApi")
    fun setupMediaSession(context: Context?): MediaSessionCompat? {
        mediaSession?.release()
        context?.let {

            val mediaButtonIntent = Intent(Intent.ACTION_MEDIA_BUTTON)
            val pendingIntent = PendingIntent.getBroadcast(
                context,
                0, mediaButtonIntent,
                PendingIntent.FLAG_IMMUTABLE
            )
            val mediaSession = MediaSessionCompat(context, TAG, null, pendingIntent)
            mediaSession.setCallback(object : MediaSessionCompat.Callback() {
                override fun onSeekTo(pos: Long) {
                    sendSeekToEvent(pos)
                    super.onSeekTo(pos)
                }
            })
            mediaSession.isActive = true
//            val mediaSessionConnector = MediaSessionConnector(mediaSession)
//            mediaSessionConnector.setPlayer(exoPlayer)
            this.mediaSession = mediaSession
            return mediaSession
        }
        return null

    }

    fun onPictureInPictureStatusChanged(inPip: Boolean) {
        val event: MutableMap<String, Any> = HashMap()
        event["event"] = if (inPip) "pipStart" else "pipStop"
        eventSink.success(event)
    }

    fun disposeMediaSession() {
        if (mediaSession != null) {
            mediaSession?.release()
        }
        mediaSession = null
    }

    fun setAudioTrack(name: String, index: Int) {
        try {
            val mappedTrackInfo = trackSelector.currentMappedTrackInfo
            if (mappedTrackInfo != null) {
                for (rendererIndex in 0 until mappedTrackInfo.rendererCount) {
                    if (mappedTrackInfo.getRendererType(rendererIndex) != C.TRACK_TYPE_AUDIO) {
                        continue
                    }
                    val trackGroupArray = mappedTrackInfo.getTrackGroups(rendererIndex)
                    var hasElementWithoutLabel = false
                    var hasStrangeAudioTrack = false
                    for (groupIndex in 0 until trackGroupArray.length) {
                        val group = trackGroupArray[groupIndex]
                        for (groupElementIndex in 0 until group.length) {
                            val format = group.getFormat(groupElementIndex)
                            if (format.label == null) {
                                hasElementWithoutLabel = true
                            }
                            if (format.id != null && format.id == "1/15") {
                                hasStrangeAudioTrack = true
                            }
                        }
                    }
                    for (groupIndex in 0 until trackGroupArray.length) {
                        val group = trackGroupArray[groupIndex]
                        for (groupElementIndex in 0 until group.length) {
                            val label = group.getFormat(groupElementIndex).label
                            // Exact match by label and provided group index
                            if (name == label && index == groupIndex) {
                                setAudioTrack(rendererIndex, groupIndex, groupElementIndex)
                                return
                            }

                            ///Fallback option
                            if (!hasStrangeAudioTrack && hasElementWithoutLabel && index == groupIndex) {
                                // When labels are missing, default to the first track within the group
                                val safeTrackIndex = if (group.length > 0) 0 else groupElementIndex
                                setAudioTrack(rendererIndex, groupIndex, safeTrackIndex)
                                return
                            }
                            ///Fallback option
                            if (hasStrangeAudioTrack && name == label) {
                                setAudioTrack(rendererIndex, groupIndex, groupElementIndex)
                                return
                            }
                        }
                    }
                }
            }
        } catch (exception: Exception) {
            Log.e(TAG, "setAudioTrack failed$exception")
        }
    }

    private fun setAudioTrack(rendererIndex: Int, groupIndex: Int, trackIndex: Int) {
        val mappedTrackInfo = trackSelector.currentMappedTrackInfo
        if (mappedTrackInfo != null) {
            val trackGroups = mappedTrackInfo.getTrackGroups(rendererIndex)
            if (groupIndex >= 0 && groupIndex < trackGroups.length) {
                val group = trackGroups.get(groupIndex)
                val safeTrackIndex = trackIndex.coerceIn(0, group.length - 1)

		val builder = trackSelector.parameters
    			.buildUpon()
    			.setTrackTypeDisabled(C.TRACK_TYPE_AUDIO, false)
    			.clearOverridesOfType(C.TRACK_TYPE_AUDIO)
    			.addOverride(
        			TrackSelectionOverride(group, safeTrackIndex)
    			)


                trackSelector.setParameters(builder)
            } else {
                Log.e(TAG, "setAudioTrack: groupIndex out of bounds: $groupIndex")
            }
        }
    }

    private fun sendSeekToEvent(positionMs: Long) {
        exoPlayer?.seekTo(positionMs)
        val event: MutableMap<String, Any> = HashMap()
        event["event"] = "seek"
        event["position"] = positionMs
        eventSink.success(event)
    }

    fun setMixWithOthers(mixWithOthers: Boolean) {
        setAudioAttributes(exoPlayer, mixWithOthers)
    }

    fun dispose() {
        disposeMediaSession()
        disposeRemoteNotifications()
        if (isInitialized) {
            exoPlayer?.stop()
        }
        frozenHandler.removeCallbacksAndMessages(null)
        videoOutput.detach()
        eventChannel.setStreamHandler(null)
        eventSink.setDelegate(null)
        // The player must be released before the producer that owns its surface.
        exoPlayer?.release()
        videoOutput.release()
    }

    // PILEUS PATCH: the size the picture should be shown at — non-square
    // pixels (anamorphic SD) stretched to their display width, swapped for
    // a 90/270° rotation. Null while the size is still unknown.
    private fun displaySize(width: Int, height: Int, pixelRatio: Float, rotation: Int): Pair<Int, Int>? {
        if (width <= 0 || height <= 0) return null
        val par = if (pixelRatio > 0f) pixelRatio else 1f
        val w = Math.round(width * par)
        return if (rotation == 90 || rotation == 270) Pair(height, w) else Pair(w, height)
    }

    // PILEUS PATCH (see onPlayerError). True when the player was sent back
    // to the live edge; false once 3 recoveries happened within a minute.
    private fun recoverBehindLiveWindow(): Boolean {
        val player = exoPlayer ?: return false
        val now = SystemClock.elapsedRealtime()
        while (liveWindowRecoveries.isNotEmpty() && now - liveWindowRecoveries.first() > 60_000L) {
            liveWindowRecoveries.removeFirst()
        }
        if (liveWindowRecoveries.size >= 3) {
            Log.w(TAG, "behind live window again (${liveWindowRecoveries.size}x in 60s) → error")
            return false
        }
        liveWindowRecoveries.addLast(now)
        Log.w(TAG, "behind live window → rejoining live edge (#${liveWindowRecoveries.size})")
        player.seekToDefaultPosition()
        player.prepare()
        return true
    }

    // PILEUS PATCH. Live too far behind its target (after a long
    // buffering): speeding up at ≤1.05× would take minutes, so jump straight
    // back to the target (the default position of a live window). "Too far"
    // = more than one more target behind, at least 12s — the same rule as
    // the other platforms (lib/features/player/live_sync.dart).
    private fun checkLiveLatency() {
        val player = exoPlayer ?: return
        if (!player.isCurrentMediaItemLive) return
        if (player.playbackState != Player.STATE_READY || !player.playWhenReady) return
        val now = SystemClock.elapsedRealtime()
        if (now - lastLiveJump < LIVE_JUMP_COOLDOWN_MS) return
        val offset = player.currentLiveOffset
        if (offset == C.TIME_UNSET) return
        val timeline = player.currentTimeline
        if (timeline.isEmpty) return
        val window = timeline.getWindow(player.currentMediaItemIndex, Timeline.Window())
        val target = window.liveConfiguration?.targetOffsetMs ?: return
        if (target == C.TIME_UNSET || target <= 0) return
        if (offset > target + max(target, LIVE_MIN_JUMP_MS)) {
            Log.w(TAG, "live ${offset}ms behind the edge (target ${target}ms) → jumping back")
            lastLiveJump = now
            player.seekToDefaultPosition()
        }
    }

    // PILEUS PATCH. A decoder that silently can't handle the stream (no
    // exception: e.g. a variant declared 1920x1080 in the playlist that is
    // really 1920x1440, on a stick whose decoder claims to cope) leaves
    // ExoPlayer in STATE_BUFFERING forever with a full buffer — the video
    // renderer never becomes ready. That combination is not the network:
    // ≥8s already buffered, wanting to play, and not one new frame for
    // ~8s. Reported once per source as "decoderStalled" so Dart can fall
    // back to a lower quality.
    private fun checkDecoderStall() {
        val player = exoPlayer ?: return
        val format = player.videoFormat
        val counters = player.videoDecoderCounters
        counters?.ensureUpdated()
        val rendered = counters?.renderedOutputBufferCount ?: 0
        val stuck = format != null && player.playWhenReady &&
            player.playbackState == Player.STATE_BUFFERING &&
            player.totalBufferedDuration >= 8000 &&
            rendered == stallLastRendered
        stallLastRendered = rendered
        if (!stuck) {
            stallTicks = 0
            return
        }
        stallTicks++
        if (stallTicks < 4 || stallReported || format == null) return
        stallReported = true
        Log.w(
            TAG, "decoder stalled: ${format.width}x${format.height} @${format.bitrate} " +
                "buffered=${player.totalBufferedDuration}ms rendered=$rendered"
        )
        val event: MutableMap<String, Any> = HashMap()
        event["event"] = "decoderStalled"
        event["width"] = format.width
        event["height"] = format.height
        event["bitrate"] = format.bitrate
        eventSink.success(event)
    }

    // PILEUS PATCH: field diagnostics. Cumulative decoder counters and the
    // current video format, every statsIntervalMs while a video is loaded.
    private fun maybeSendVideoStats() {
        if (statsIntervalMs <= 0) return
        statsElapsedMs += FROZEN_CHECK_INTERVAL_MS
        if (statsElapsedMs < statsIntervalMs) return
        statsElapsedMs = 0
        val player = exoPlayer ?: return
        val format = player.videoFormat ?: return
        val counters = player.videoDecoderCounters ?: return
        counters.ensureUpdated()
        val event: MutableMap<String, Any> = HashMap()
        event["event"] = "videoStats"
        event["position"] = player.currentPosition
        event["rendered"] = counters.renderedOutputBufferCount
        event["dropped"] = counters.droppedBufferCount
        event["skipped"] = counters.skippedOutputBufferCount
        event["width"] = format.width
        event["height"] = format.height
        event["bitrate"] = format.bitrate
        event["bufferedMs"] = player.totalBufferedDuration
        event["playing"] = player.isPlaying
        eventSink.success(event)
    }

    // PILEUS PATCH. Some Android TV boxes (Amlogic + Mali, e.g. Tanix W2)
    // stop showing new frames while audio — and so the position, which is
    // audio-clocked — keeps going, with no error raised. Detected here as:
    // playing, position advancing, but the video renderer has not released
    // a single new frame to the surface for FROZEN_TICKS checks in a row.
    // First time: re-attach the surface (fresh decoder output surface).
    // If that does not bring frames back: tell Dart ("videoFrozen"), which
    // can rebuild the whole player.
    private fun checkVideoFrozen() {
        val player = exoPlayer ?: return
        val counters = player.videoDecoderCounters
        val position = player.currentPosition
        if (counters == null || player.videoFormat == null || !videoOutput.hasSurface() ||
            player.playbackState != Player.STATE_READY || !player.playWhenReady
        ) {
            frozenTicks = 0
            frozenLastRendered = -1
            frozenLastPosition = position
            return
        }
        counters.ensureUpdated()
        val rendered = counters.renderedOutputBufferCount
        val advanced = position - frozenLastPosition
        if (rendered != frozenLastRendered) {
            frozenTicks = 0
            frozenReattached = false
        } else if (advanced >= FROZEN_CHECK_INTERVAL_MS / 2) {
            frozenTicks++
        }
        frozenLastRendered = rendered
        frozenLastPosition = position
        if (frozenTicks < FROZEN_TICKS) return
        frozenTicks = 0
        val dropped = counters.droppedBufferCount
        if (!frozenReattached) {
            frozenReattached = true
            Log.w(TAG, "video frozen at ${position}ms (rendered=$rendered dropped=$dropped) → re-attaching surface")
            videoOutput.reattach(player)
        } else {
            Log.w(TAG, "video still frozen at ${position}ms (rendered=$rendered dropped=$dropped) → videoFrozen")
            val event: MutableMap<String, Any> = HashMap()
            event["event"] = "videoFrozen"
            event["position"] = position
            event["rendered"] = rendered
            event["dropped"] = dropped
            eventSink.success(event)
        }
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other == null || javaClass != other.javaClass) return false
        val that = other as BetterPlayer
        return exoPlayer == that.exoPlayer
    }

    override fun hashCode(): Int {
        return exoPlayer?.hashCode() ?: 0
    }

    companion object {
        private const val TAG = "BetterPlayer"
        private const val FROZEN_CHECK_INTERVAL_MS = 2000L
        private const val LIVE_MIN_SPEED = 0.97f
        private const val LIVE_MAX_SPEED = 1.05f
        private const val LIVE_MIN_JUMP_MS = 12_000L
        private const val LIVE_JUMP_COOLDOWN_MS = 10_000L
        private const val FROZEN_TICKS = 3
        private const val FORMAT_SS = "ss"
        private const val FORMAT_DASH = "dash"
        private const val FORMAT_HLS = "hls"
        private const val FORMAT_OTHER = "other"
        private const val DEFAULT_NOTIFICATION_CHANNEL = "BETTER_PLAYER_NOTIFICATION"
        private const val NOTIFICATION_ID = 20772077

        //Clear cache without accessing BetterPlayerCache.
        fun clearCache(context: Context?, result: MethodChannel.Result) {
            try {
                context?.let {
                    val file = File(it.cacheDir, "betterPlayerCache")
                    deleteDirectory(file)
                }
                result.success(null)
            } catch (exception: Exception) {
                Log.e(TAG, exception.toString())
                result.error("", "", "")
            }
        }

        private fun deleteDirectory(file: File) {
            if (file.isDirectory) {
                val entries = file.listFiles()
                if (entries != null) {
                    for (entry in entries) {
                        deleteDirectory(entry)
                    }
                }
            }
            if (!file.delete()) {
                Log.e(TAG, "Failed to delete cache dir.")
            }
        }

        //Start pre cache of video. Invoke work manager job and start caching in background.
        fun preCache(
            context: Context?, dataSource: String?, preCacheSize: Long,
            maxCacheSize: Long, maxCacheFileSize: Long, headers: Map<String, String?>,
            cacheKey: String?, result: MethodChannel.Result
        ) {
            val dataBuilder = Data.Builder()
                .putString(BetterPlayerPlugin.URL_PARAMETER, dataSource)
                .putLong(BetterPlayerPlugin.PRE_CACHE_SIZE_PARAMETER, preCacheSize)
                .putLong(BetterPlayerPlugin.MAX_CACHE_SIZE_PARAMETER, maxCacheSize)
                .putLong(BetterPlayerPlugin.MAX_CACHE_FILE_SIZE_PARAMETER, maxCacheFileSize)
            if (cacheKey != null) {
                dataBuilder.putString(BetterPlayerPlugin.CACHE_KEY_PARAMETER, cacheKey)
            }
            for (headerKey in headers.keys) {
                dataBuilder.putString(
                    BetterPlayerPlugin.HEADER_PARAMETER + headerKey,
                    headers[headerKey]
                )
            }
            if (dataSource != null && context != null) {
                val cacheWorkRequest = OneTimeWorkRequest.Builder(CacheWorker::class.java)
                    .addTag(dataSource)
                    .setInputData(dataBuilder.build()).build()
                WorkManager.getInstance(context).enqueue(cacheWorkRequest)
            }
            result.success(null)
        }

        //Stop pre cache of video with given url. If there's no work manager job for given url, then
        //it will be ignored.
        fun stopPreCache(context: Context?, url: String?, result: MethodChannel.Result) {
            if (url != null && context != null) {
                WorkManager.getInstance(context).cancelAllWorkByTag(url)
            }
            result.success(null)
        }
    }

}