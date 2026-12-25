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
