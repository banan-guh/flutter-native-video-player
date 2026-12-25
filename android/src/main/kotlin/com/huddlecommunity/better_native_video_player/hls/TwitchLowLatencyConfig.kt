package com.huddlecommunity.better_native_video_player.hls

/**
 * Opt-in low-latency playback settings mirrored from Dart's
 * NativeVideoPlayerLowLatencyConfig.
 */
data class TwitchLowLatencyConfig(
    val enabled: Boolean = false,
    val targetOffsetMs: Long = 2_000L,
    val minOffsetMs: Long = 1_000L,
    val maxOffsetMs: Long = 30_000L,
    val minPlaybackSpeed: Float = 0.97f,
    val maxPlaybackSpeed: Float = 1.03f,
    val maxPrefetchSegments: Int = 1,
    val minBufferMs: Int = 2_000,
    val maxBufferMs: Int = 10_000,
    val bufferForPlaybackMs: Int = 1_000,
    val bufferForPlaybackAfterRebufferMs: Int = 1_500,
) {
    companion object {
        fun fromMap(map: Map<*, *>?): TwitchLowLatencyConfig {
            if (map == null) return TwitchLowLatencyConfig()
            fun long(key: String, fallback: Long): Long =
                (map[key] as? Number)?.toLong() ?: fallback
            fun int(key: String, fallback: Int): Int =
                (map[key] as? Number)?.toInt() ?: fallback
            fun float(key: String, fallback: Float): Float =
                (map[key] as? Number)?.toFloat() ?: fallback
            return TwitchLowLatencyConfig(
                enabled = map["enabled"] as? Boolean ?: false,
                targetOffsetMs = long("targetOffsetMs", 2_000L),
                minOffsetMs = long("minOffsetMs", 1_000L),
                maxOffsetMs = long("maxOffsetMs", 30_000L),
                minPlaybackSpeed = float("minPlaybackSpeed", 0.97f),
                maxPlaybackSpeed = float("maxPlaybackSpeed", 1.03f),
                maxPrefetchSegments = int("maxPrefetchSegments", 1),
                minBufferMs = int("minBufferMs", 2_000),
                maxBufferMs = int("maxBufferMs", 10_000),
                bufferForPlaybackMs = int("bufferForPlaybackMs", 1_000),
                bufferForPlaybackAfterRebufferMs =
                    int("bufferForPlaybackAfterRebufferMs", 1_500),
            )
        }
    }
}
