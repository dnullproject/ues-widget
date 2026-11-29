package systems.dnull.ueswidget

import org.junit.Assert.assertEquals
import org.junit.Assert.assertFalse
import org.junit.Assert.assertNull
import org.junit.Assert.assertTrue
import org.junit.Test
import java.time.LocalDateTime
import java.time.ZoneId

class WidgetFormatTest {
    private val zone = ZoneId.of("Europe/Kyiv")
    private fun ms(h: Int, m: Int = 0, dayOffset: Long = 0) =
        LocalDateTime.of(2026, 11, 29, h, m).plusDays(dayOffset).atZone(zone).toInstant().toEpochMilli()
    private fun outage(h1: Int, h2: Int, m1: Int = 0, m2: Int = 0, endDay: Long = 0) = Outage(ms(h1, m1), ms(h2, m2, endDay))
    private fun task(id: String, time: String?, status: String = "planned") = TodayItem(id, "t$id", status, time, 2)

    @Test fun countdowns() {
        assertEquals("0хв", countdown(-5))
        assertEquals("40хв", countdown(40 * 60_000L))
        assertEquals("1г 40хв", countdown(100 * 60_000L))
        assertEquals("2г", countdown(120 * 60_000L))
        assertEquals("3д 13г", countdown((3 * 24 + 13) * 60 * 60_000L))
        assertEquals("2д", countdown(48 * 60 * 60_000L))
    }

    @Test fun outageLineUpcomingWithNext() {
        val l = outageLine(listOf(outage(22, 0, endDay = 1), outage(14, 18)), ms(13, 20), zone)!!
        assertEquals("14:00–18:00", l.main)
        assertEquals("2.1 · через 40хв", l.detail)
        assertEquals("далі 22–24", l.next)
    }

    @Test fun outageLineInside() {
        val l = outageLine(listOf(outage(14, 18)), ms(15), zone)!!
        assertEquals("зараз до 18:00", l.main)
        assertEquals("2.1", l.detail)
        assertNull(l.next)
    }

    @Test fun outageLineNoneOrOver() {
        assertNull(outageLine(emptyList(), ms(12), zone))
        assertNull(outageLine(listOf(outage(8, 10)), ms(12), zone))
    }

    @Test fun quotaLabels() {
        val now = ms(12)
        val q = SystemSnapshot.Quota("claude", "5h", 4, "ok", resetsAtMs = now + 100 * 60_000L, resetsIn = "9h")
        assertEquals("5г · 1г 40хв", quotaLabel(q, now))
        assertEquals("7д · 3д", quotaLabel(SystemSnapshot.Quota("c", "7d", 1, "ok", resetsIn = "3д"), now))
        assertEquals("7д", quotaLabel(SystemSnapshot.Quota("c", "weekly", 1, "ok"), now))
    }

    @Test fun backupBadness() {
        val now = ms(12)
        assertFalse(backupBad(SystemSnapshot.Backup(now - 6 * 3_600_000L, false), now))
        assertTrue(backupBad(SystemSnapshot.Backup(now - 25 * 3_600_000L, false), now))
        assertTrue(backupBad(SystemSnapshot.Backup(now, true), now))
        assertTrue(backupBad(SystemSnapshot.Backup(null, false), now))
    }

    @Test fun timelineMockup() {
        // 13:20, outage 14-18, task 15:xx, event 16:30
        val t = buildTimeline(
            listOf(task("1", "15:00"), task("2", null), task("3", "10:00", "done")),
            listOf(TodayEvent("16:30", "17:00", "ev", false), TodayEvent("00:00", null, "all day", true)),
            listOf(outage(14, 18)), ms(13, 20), zone,
        )
        assertEquals(listOf("13:00", "14:00", "15:00", "16:00", "17:00"), t.rows.map { it.label })
        assertEquals(listOf(true, false, false, false, false), t.rows.map { it.isNow })
        assertEquals(listOf(false, true, true, true, true), t.rows.map { it.inOutage })
        assertEquals(listOf(false, true, false, false, false), t.rows.map { it.outageStart })
        assertEquals(listOf(false, false, false, false, true), t.rows.map { it.outageEnd })
        assertEquals(listOf("t1"), t.rows[2].tasks.map { it.title })
        assertEquals(listOf("ev"), t.rows[3].events.map { it.title })
        assertTrue(t.leftover.isEmpty())
    }

    @Test fun timelineSkippedWhenNothingTimed() {
        val t = buildTimeline(listOf(task("1", null)), emptyList(), emptyList(), ms(9), zone)
        assertTrue(t.rows.isEmpty())
    }

    @Test fun timelinePastAndRunningItems() {
        val t = buildTimeline(
            listOf(task("1", "08:00"), task("2", "10:15")),
            listOf(TodayEvent("09:00", "10:30", "running", false), TodayEvent("07:00", "08:00", "over", false)),
            emptyList(), ms(10, 5), zone,
        )
        assertEquals(listOf("10:00"), t.rows.map { it.label })
        assertEquals(listOf("t2"), t.rows[0].tasks.map { it.title })
        assertEquals(listOf("running"), t.rows[0].events.map { it.title })
        assertEquals(listOf("t1"), t.leftover.map { it.title })
    }

    @Test fun timelineCapAndLateOutage() {
        val t = buildTimeline(listOf(task("1", "22:00")), emptyList(), emptyList(), ms(8), zone)
        assertTrue(t.rows.isEmpty())
        assertEquals(listOf("t1"), t.leftover.map { it.title })
        // outage crossing midnight from inside it: tinted rows, wraps the hour label
        val o = buildTimeline(emptyList(), emptyList(), listOf(outage(22, 1, endDay = 1)), ms(23, 10), zone)
        assertEquals(listOf("23:00", "00:00"), o.rows.map { it.label })
        assertEquals(listOf(true, true), o.rows.map { it.inOutage })
        assertEquals(listOf(false, true), o.rows.map { it.outageEnd })
        assertEquals(listOf(false, false), o.rows.map { it.outageStart })
    }

    @Test fun timelineOutageFarAwayIgnored() {
        val t = buildTimeline(emptyList(), emptyList(), listOf(outage(20, 22)), ms(8), zone)
        assertTrue(t.rows.isEmpty())
    }
}
