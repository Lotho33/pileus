package com.lotho33.pileus

import android.content.Context
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache

/**
 * The Flutter engine shared by the activity and audio_service's playback
 * service: closing the app while a song plays destroys the activity only,
 * and the service destroys the engine once it stops.
 *
 * Only created here, not started: FlutterActivity runs Dart as usual, after
 * MainActivity has registered its channels. (AudioServicePlugin's own
 * getFlutterEngine starts it at once, before those exist; that path is left
 * to a media button waking a closed app.)
 */
object AudioHost {
    fun provideEngine(context: Context): FlutterEngine? {
        val id = AudioServicePlugin.getFlutterEngineId()
        val cache = FlutterEngineCache.getInstance()
        return cache.get(id)
            ?: FlutterEngine(context.applicationContext).also { cache.put(id, it) }
    }

    fun beforePlugins(engine: FlutterEngine) {}

    fun onCleanUp() {}
}
