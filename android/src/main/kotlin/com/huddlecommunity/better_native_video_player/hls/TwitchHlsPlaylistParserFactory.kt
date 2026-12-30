package com.huddlecommunity.better_native_video_player.hls

import android.net.Uri
import androidx.media3.common.util.UnstableApi
import androidx.media3.exoplayer.hls.playlist.DefaultHlsPlaylistParserFactory
import androidx.media3.exoplayer.hls.playlist.HlsMediaPlaylist
import androidx.media3.exoplayer.hls.playlist.HlsMultivariantPlaylist
import androidx.media3.exoplayer.hls.playlist.HlsPlaylist
import androidx.media3.exoplayer.hls.playlist.HlsPlaylistParserFactory
import androidx.media3.exoplayer.upstream.ParsingLoadable
import java.io.ByteArrayInputStream
import java.io.InputStream
import java.util.Calendar
import java.util.Locale
import java.util.TimeZone

/** One stitched-ad range parsed from an HLS media playlist. */
data class TwitchAdPod(
    val startMs: Long,
    val endMs: Long,
    val position: Int,
    val total: Int,
    val durationMs: Long,
)

/** Active stitched ad at a point in time. */
data class TwitchAdBreak(
    val position: Int,
    val total: Int,
    val remainingMs: Long,
    val durationMs: Long,
)

/**
 * Tracks Twitch stitched-ad date ranges from parsed media playlists.
 *
 * Playlist parsing happens on a loader thread, while observers read on the
 * main thread, so the published state is volatile and immutable.
 */
class TwitchAdTracker {
    @Volatile private var pods: List<TwitchAdPod> = emptyList()
    @Volatile private var serverTimeOffsetMs: Long = 0L
    @Volatile private var hasServerTimeAnchor = false
    @Volatile private var lastServerTimeMs: Long = Long.MIN_VALUE

    fun clear() {
        pods = emptyList()
        serverTimeOffsetMs = 0L
        hasServerTimeAnchor = false
        lastServerTimeMs = Long.MIN_VALUE
    }

    fun updateFromPlaylist(playlist: String, localNowMs: Long = System.currentTimeMillis()) {
        val serverTime = SERVER_TIME_REGEX.find(playlist)?.groupValues?.get(1)
            ?.toDoubleOrNull()
        if (serverTime != null) {
            val serverTimeMs = (serverTime * 1000.0).toLong()
            // X-SERVER-TIME is the playlist session creation time and stays
            // fixed across playlist reloads. Recomputing the offset from it
            // every reload jumps the virtual clock back to session creation.
            if (!hasServerTimeAnchor || serverTimeMs > lastServerTimeMs) {
                serverTimeOffsetMs = serverTimeMs - localNowMs
                lastServerTimeMs = serverTimeMs
                hasServerTimeAnchor = true
            }
        }
        val parsed = ArrayList<TwitchAdPod>()
        for (line in playlist.lineSequence()) {
            if (!line.startsWith("#EXT-X-DATERANGE")) continue
            // Twitch has used CLASS, ID prefixes and X-TV-TWITCH-AD-* attributes
            // for stitched ads; accept any of them.
            if (!(line.contains("CLASS=\"twitch-stitched-ad\"") ||
                    line.contains("ID=\"stitched-ad-") ||
                    line.contains("X-TV-TWITCH-AD-"))) continue
            val startMs = parseIsoAttributeMs(line, "START-DATE") ?: continue
            val durationMs = parseSecondsAttributeMs(line, "DURATION")
                ?: parseSecondsAttributeMs(line, "X-TV-TWITCH-AD-POD-FILLED-DURATION")
                ?: parseIsoAttributeMs(line, "END-DATE")?.minus(startMs)
                ?: continue
            val endMs = parseIsoAttributeMs(line, "END-DATE") ?: (startMs + durationMs)
            val total = parseQuotedInt(line, "X-TV-TWITCH-AD-POD-LENGTH")
                ?.coerceAtLeast(1) ?: 1
            val zeroBased = parseQuotedInt(line, "X-TV-TWITCH-AD-POD-POSITION") ?: 0
            parsed.add(
                TwitchAdPod(
                    startMs = startMs,
                    endMs = endMs,
                    position = zeroBased + 1,
                    total = total,
                    durationMs = durationMs,
                )
            )
        }
        pods = parsed
    }

    /** Active ad at an absolute server/playback epoch time. */
    fun activeBreakAt(serverNowMs: Long): TwitchAdBreak? {
        val pod = pods.firstOrNull { serverNowMs >= it.startMs && serverNowMs < it.endMs }
            ?: return null
        return TwitchAdBreak(
            position = pod.position,
            total = pod.total,
            remainingMs = (pod.endMs - serverNowMs).coerceAtLeast(0L),
            durationMs = pod.durationMs,
        )
    }

    fun activeBreak(nowMs: Long = System.currentTimeMillis()): TwitchAdBreak? =
        activeBreakAt(nowMs + serverTimeOffsetMs)

    private companion object {
        val SERVER_TIME_REGEX = Regex("X-SERVER-TIME=\"([0-9.]+)\"")
        val ISO_REGEX = Regex(
            "^(\\d{4})-(\\d{2})-(\\d{2})T(\\d{2}):(\\d{2}):(\\d{2})(?:\\.(\\d+))?Z$"
        )

        fun parseIsoAttributeMs(tag: String, attribute: String): Long? {
            val value = parseQuoted(tag, attribute) ?: return null
            val match = ISO_REGEX.matchEntire(value) ?: return null
            val parts = match.groupValues
            val cal = Calendar.getInstance(TimeZone.getTimeZone("UTC"), Locale.US)
            cal.clear()
            cal.set(
                parts[1].toInt(),
                parts[2].toInt() - 1,
                parts[3].toInt(),
                parts[4].toInt(),
                parts[5].toInt(),
                parts[6].toInt(),
            )
            val fraction = parts[7]
            val millis = if (fraction.isEmpty()) 0 else {
                fraction.padEnd(3, '0').take(3).toInt()
            }
            return cal.timeInMillis + millis
        }

        fun parseSecondsAttributeMs(tag: String, attribute: String): Long? {
            val pattern = Regex("$attribute=\"?([0-9.]+)\"?")
            val seconds = pattern.find(tag)?.groupValues?.get(1)?.toDoubleOrNull()
                ?: return null
            return (seconds * 1000).toLong()
        }

        fun parseQuoted(tag: String, attribute: String): String? =
            Regex("$attribute=\"([^\"]+)\"").find(tag)?.groupValues?.get(1)

        fun parseQuotedInt(tag: String, attribute: String): Int? =
            parseQuoted(tag, attribute)?.toIntOrNull()
    }
}

/**
 * Wraps media3's HLS parser to read Twitch stitched-ad date ranges and,
 * when opted in, apply Twitch live low-latency playlist rewriting.
 *
 * The prefetch/target-duration rewriting is adapted from
 * tommyxchow/flutter-native-video-player (frosty-patches), MIT License,
 * Copyright (c) 2025 Better Native Video Player Contributors.
 */
@UnstableApi
class TwitchHlsPlaylistParserFactory(
    private val isLowLatencyEnabled: () -> Boolean = { false },
    private val maxPromoted: () -> Int = { 1 },
    private val adTracker: TwitchAdTracker? = null,
    private val delegate: HlsPlaylistParserFactory = DefaultHlsPlaylistParserFactory(),
) : HlsPlaylistParserFactory {

    override fun createPlaylistParser(): ParsingLoadable.Parser<HlsPlaylist> =
        RewritingParser(delegate.createPlaylistParser())

    override fun createPlaylistParser(
        multivariantPlaylist: HlsMultivariantPlaylist,
        previousMediaPlaylist: HlsMediaPlaylist?,
    ): ParsingLoadable.Parser<HlsPlaylist> =
        RewritingParser(
            delegate.createPlaylistParser(multivariantPlaylist, previousMediaPlaylist),
        )

    private inner class RewritingParser(
        private val inner: ParsingLoadable.Parser<HlsPlaylist>,
    ) : ParsingLoadable.Parser<HlsPlaylist> {
        override fun parse(uri: Uri, inputStream: InputStream): HlsPlaylist {
            val text = inputStream.readBytes().toString(Charsets.UTF_8)
            adTracker?.updateFromPlaylist(text)
            val rewritten = if (isLowLatencyEnabled()) {
                promotePrefetch(text, maxPromoted().coerceAtLeast(0))
            } else {
                text
            }
            return inner.parse(
                uri,
                ByteArrayInputStream(rewritten.toByteArray(Charsets.UTF_8)),
            )
        }
    }

    companion object {
        private const val PREFETCH_TAG = "#EXT-X-TWITCH-PREFETCH:"
        private const val EXTINF_TAG = "#EXTINF:"
        private const val TARGETDURATION_TAG = "#EXT-X-TARGETDURATION:"
        private const val DEFAULT_SEGMENT_DURATION = "2.000"

        /**
         * Promotes the first [maxPromoted] `#EXT-X-TWITCH-PREFETCH:<url>` lines
         * into normal segments, drops the rest, and rewrites target duration to
         * the real segment cadence so media3 reloads in step with segments.
         * Streams without prefetch lines still get the target-duration rewrite,
         * since Twitch often reports 6 while serving 2-second segments.
         */
        fun promotePrefetch(playlist: String, maxPromoted: Int): String {
            val lines = playlist.split("\n")
            val duration = lines
                .lastOrNull { it.startsWith(EXTINF_TAG) }
                ?.substringAfter(EXTINF_TAG)
                ?.substringBefore(",")
                ?.trim()
                ?.takeIf { it.isNotEmpty() }
                ?: DEFAULT_SEGMENT_DURATION
            val reloadTarget =
                kotlin.math.max(1, kotlin.math.ceil(duration.toFloatOrNull() ?: 2f).toInt())
            val out = StringBuilder(playlist.length + 128)
            var promoted = 0
            for (line in lines) {
                when {
                    line.startsWith(PREFETCH_TAG) -> {
                        val url = line.substringAfter(PREFETCH_TAG).trim()
                        if (url.isNotEmpty() && promoted < maxPromoted) {
                            out.append(EXTINF_TAG).append(duration).append(",\n")
                            out.append(url).append('\n')
                            promoted++
                        }
                    }
                    line.startsWith(TARGETDURATION_TAG) ->
                        out.append(TARGETDURATION_TAG).append(reloadTarget).append('\n')
                    else -> out.append(line).append('\n')
                }
            }
            return out.toString()
        }


    }
}
