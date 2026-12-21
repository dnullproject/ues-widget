package systems.dnull.ueswidget

import org.junit.Assert.assertEquals
import org.junit.Assert.assertNull
import org.junit.Test
import java.time.LocalTime
import java.time.ZoneId

class NowNotifierTest {
    @Test fun currentBlockUsesExplicitEndTime() {
        val items = listOf(
            TodayItem("1", "Deep work", "planned", "10:00", endTime = "11:30"),
            TodayItem("2", "Lunch", "planned", "12:00", endTime = "13:00"),
        )
        assertNull(currentTimedBlock(items, LocalTime.of(9, 59)))
        assertEquals("1", currentTimedBlock(items, LocalTime.of(10, 0))?.pageId)
        assertEquals("1", currentTimedBlock(items, LocalTime.of(11, 29))?.pageId)
        assertNull(currentTimedBlock(items, LocalTime.of(11, 30)))
    }

    @Test fun currentBlockUsesDurationMinAndDefault60Min() {
        val items = listOf(
            TodayItem("1", "Standup", "running", "09:00", durationMin = 15),
            TodayItem("2", "Code review", "planned", "14:00"),
        )
        assertEquals("1", currentTimedBlock(items, LocalTime.of(9, 14))?.pageId)
        assertNull(currentTimedBlock(items, LocalTime.of(9, 15)))
        assertEquals("2", currentTimedBlock(items, LocalTime.of(14, 59))?.pageId)
        assertNull(currentTimedBlock(items, LocalTime.of(15, 0)))
    }

    @Test fun ignoresDoneAndUntimedTasks() {
        val items = listOf(
            TodayItem("1", "Finished", "done", "10:00", endTime = "11:00"),
            TodayItem("2", "No time", "running", null),
            TodayItem("3", "Done next", "done", "12:00"),
        )
        assertNull(currentTimedBlock(items, LocalTime.of(10, 30)))
        assertNull(nextUpcomingTimedTask(items, LocalTime.of(10, 30)))
        assertEquals(
            NowNotificationContent("Зараз нічого за планом", ""),
            formatNowNotification(items, LocalTime.of(10, 30)),
        )
    }

    @Test fun formatsCurrentAndNextBlock() {
        val items = listOf(
            TodayItem("1", "Планування", "running", "10:00", endTime = "11:00"),
            TodayItem("2", "Дзвінок", "planned", "11:30", endTime = "12:00"),
            TodayItem("3", "Обід", "planned", "13:00"),
        )
        assertEquals(
            NowNotificationContent("Зараз: Планування", "Далі 11:30 Дзвінок"),
            formatNowNotification(items, LocalTime.of(10, 15)),
        )
        assertEquals(
            NowNotificationContent("Зараз нічого за планом", "Далі 11:30 Дзвінок"),
            formatNowNotification(items, LocalTime.of(11, 0)),
        )
        assertEquals(
            NowNotificationContent("Зараз: Обід", ""),
            formatNowNotification(items, LocalTime.of(13, 0)),
        )
    }

    @Test fun parseTodayReadsEndTimeAndDuration() {
        val kyiv = ZoneId.of("Europe/Kyiv")
        val r = parseToday(
            """{"plan":{"status":"active","items":[
              {"page_id":"1","title":"A","status":"planned","start_time":"10:00","end_time":"11:30"},
              {"page_id":"2","title":"B","status":"running","start_time":"12:00","duration_min":45},
              {"page_id":"3","title":"C","status":"planned","start_time":"14:00","end_time":"2026-10-29T13:30:00+00:00"}]}}""",
            kyiv,
        )
        assertEquals("11:30", r.items[0].endTime)
        assertNull(r.items[0].durationMin)
        assertNull(r.items[1].endTime)
        assertEquals(45, r.items[1].durationMin)
        assertEquals("15:30", r.items[2].endTime)
    }
}
