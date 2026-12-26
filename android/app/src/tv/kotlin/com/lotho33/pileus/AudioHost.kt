package com.lotho33.pileus

import android.content.Context
import com.ryanheise.audioservice.AudioServicePlugin
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.embedding.engine.FlutterEngineCache

/**
 * The TV app has no background playback and keeps the engine FlutterActivity
 * makes. It only has to be known to audio_service, which otherwise creates
 * (and runs) a second one as soon as it is attached to the activity.
 */
object AudioHost {
    fun provideEngine(context: Context): FlutterEngine? = null

    fun beforePlugins(engine: FlutterEngine) {
        FlutterEngineCache.getInstance().put(AudioServicePlugin.getFlutterEngineId(), engine)
    }

    fun onCleanUp() {
        FlutterEngineCache.getInstance().remove(AudioServicePlugin.getFlutterEngineId())
    }
}
