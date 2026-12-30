package com.huddlecommunity.better_native_video_player

import com.huddlecommunity.better_native_video_player.hls.TwitchAdTracker
import com.huddlecommunity.better_native_video_player.hls.TwitchHlsPlaylistParserFactory
import java.time.Instant
import java.time.temporal.ChronoUnit
import kotlin.test.Test
import kotlin.test.assertEquals
import kotlin.test.assertNotNull
import kotlin.test.assertNull
import kotlin.test.assertTrue

class TwitchHlsTest {
    @Test
    fun `promotes requested prefetch segments and lowers target duration`() {
        val playlist = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:6
            #EXTINF:2.000,
            https://video.example/old.ts
            #EXT-X-TWITCH-PREFETCH:https://video.example/p1.ts
            #EXT-X-TWITCH-PREFETCH:https://video.example/p2.ts
        """.trimIndent() + "\n"

        val rewritten = TwitchHlsPlaylistParserFactory.promotePrefetch(playlist, 1)
        assertTrue(rewritten.contains("#EXT-X-TARGETDURATION:2\n"))
        assertTrue(rewritten.contains("#EXTINF:2.000,\nhttps://video.example/p1.ts\n"))
        assertTrue(!rewritten.contains("p2.ts"))
    }

    @Test
    fun `lowers inflated target duration when there are no prefetch lines`() {
        val playlist = """
            #EXTM3U
            #EXT-X-VERSION:3
            #EXT-X-TARGETDURATION:6
            #EXTINF:2.000,live
            https://video.example/a.ts
            #EXT-X-PROGRAM-DATE-TIME:2026-12-29T00:31:37.055Z
            #EXTINF:2.000,live
            https://video.example/b.ts
        """.trimIndent() + "\n"

        val rewritten = TwitchHlsPlaylistParserFactory.promotePrefetch(playlist, 1)
        assertTrue(rewritten.contains("#EXT-X-TARGETDURATION:2\n"))
        assertTrue(rewritten.contains("https://video.example/a.ts\n"))
        assertTrue(rewritten.contains("https://video.example/b.ts\n"))
    }

    @Test
    fun `stale server time does not reset countdown on playlist reload`() {
        val now = Instant.parse("2026-12-26T11:37:34Z")
        val t0 = now.toEpochMilli()
        val start = now.minusSeconds(10)
        val end = now.plusSeconds(20)
        val playlist = """
            #EXTM3U
            #EXT-X-DATERANGE:ID="playlist-creation-1",CLASS="timestamp",START-DATE="$now",END-ON-NEXT=YES,X-SERVER-TIME="${now.epochSecond}"
            #EXT-X-DATERANGE:ID="stitched-ad-1",CLASS="twitch-stitched-ad",START-DATE="$start",END-DATE="$end",DURATION=30.000,X-TV-TWITCH-AD-POD-LENGTH="1",X-TV-TWITCH-AD-POD-POSITION="0"
        """.trimIndent()

        val tracker = TwitchAdTracker()
        tracker.updateFromPlaylist(playlist, localNowMs = t0)
        assertEquals(20_000, tracker.activeBreak(t0)?.remainingMs)

        tracker.updateFromPlaylist(playlist, localNowMs = t0 + 5_000)
        assertEquals(15_000, tracker.activeBreak(t0 + 5_000)?.remainingMs)

        tracker.clear()
        assertNull(tracker.activeBreak(t0 + 5_000))
    }

    @Test
    fun `pod position advances with playback time`() {
        val now = Instant.parse("2026-12-26T11:37:34Z")
        val t0 = now.toEpochMilli()
        val playlist = """
            #EXTM3U
            #EXT-X-DATERANGE:ID="stitched-ad-1",CLASS="twitch-stitched-ad",START-DATE="${now.minusSeconds(10)}",DURATION=15.000,X-TV-TWITCH-AD-POD-LENGTH="2",X-TV-TWITCH-AD-POD-POSITION="0"
            #EXT-X-DATERANGE:ID="stitched-ad-2",CLASS="twitch-stitched-ad",START-DATE="${now.plusSeconds(5)}",DURATION=15.000,X-TV-TWITCH-AD-POD-LENGTH="2",X-TV-TWITCH-AD-POD-POSITION="1"
        """.trimIndent()

        val tracker = TwitchAdTracker()
        tracker.updateFromPlaylist(playlist)
        val first = tracker.activeBreakAt(t0)
        assertNotNull(first)
        assertEquals(1, first.position)
        assertEquals(2, first.total)
        assertEquals(5_000, first.remainingMs)

        val second = tracker.activeBreakAt(t0 + 5_000)
        assertNotNull(second)
        assertEquals(2, second.position)
        assertEquals(2, second.total)
        assertEquals(15_000, second.remainingMs)
    }

    @Test
    fun `detects stitched ad ranges by id when class is absent`() {
        val now = Instant.now().truncatedTo(ChronoUnit.SECONDS)
        val playlist = """
            #EXTM3U
            #EXT-X-DATERANGE:ID="stitched-ad-1",START-DATE="${now.minusSeconds(5)}",DURATION=20.000
        """.trimIndent()

        val tracker = TwitchAdTracker()
        tracker.updateFromPlaylist(playlist)
        assertNotNull(tracker.activeBreak())
    }

    @Test
    fun `parses stitched ad pod position length and remaining time`() {
        val now = Instant.now().truncatedTo(ChronoUnit.SECONDS)
        val start = now.minusSeconds(10)
        val end = now.plusSeconds(20)
        val playlist = """
            #EXTM3U
            #EXT-X-DATERANGE:ID="playlist-creation-1",CLASS="timestamp",START-DATE="${now}",END-ON-NEXT=YES,X-SERVER-TIME="${now.epochSecond}"
            #EXT-X-DATERANGE:ID="stitched-ad-1",CLASS="twitch-stitched-ad",START-DATE="${start}",END-DATE="${end}",DURATION=30.000,X-TV-TWITCH-AD-POD-LENGTH="7",X-TV-TWITCH-AD-POD-POSITION="2"
        """.trimIndent()

        val tracker = TwitchAdTracker()
        tracker.updateFromPlaylist(playlist)
        val active = tracker.activeBreak()
        assertNotNull(active)
        assertEquals(3, active.position)
        assertEquals(7, active.total)
        assertTrue(active.remainingMs in 18_000..30_000)

        tracker.clear()
        assertNull(tracker.activeBreak())
    }
}
