package systems.dnull.ueswidget

import org.json.JSONObject
import java.time.LocalTime
import java.time.OffsetDateTime
import java.time.ZoneId
import java.time.temporal.ChronoUnit

data class TodayItem(
    val pageId: String,
    val title: String,
    val status: String,
    val startTime: String?,
    val sp: Int = 0,
    val endTime: String? = null,
    val durationMin: Int? = null,
)

/** A calendar event of today; [start]/[end] are local HH:mm. */
data class TodayEvent(val start: String, val end: String?, val title: String, val allDay: Boolean)

data class NextEvent(val time: String, val title: String)

data class TodayResult(
    val items: List<TodayItem>,
    val error: String? = null,
    val won: Boolean = false,
    val nextEvent: NextEvent? = null,
    val bbLevel: Int? = null,
    val events: List<TodayEvent> = emptyList(),
) {
    val done get() = items.count { it.status == "done" }
}

private val SHOWN = setOf("planned", "running", "done")

private fun JSONObject.str(key: String): String? = if (isNull(key)) null else optString(key).ifBlank { null }
private fun JSONObject.int(key: String): Int? = if (isNull(key) || !has(key)) null else optDouble(key).toInt()

/** "2026-10-29T14:00:00+02:00" -> "14:00" in the device zone; falls back to the raw HH:MM. */
internal fun localHm(iso: String, zone: ZoneId = ZoneId.systemDefault()): String =
    try {
        OffsetDateTime.parse(iso).atZoneSameInstant(zone).toLocalTime().toString().take(5)
    } catch (e: Exception) {
        iso.substringAfter('T', iso).take(5)
    }

/** Parses the /api/today response; keeps only planned/running/done items. */
fun parseToday(json: String, zone: ZoneId = ZoneId.systemDefault()): TodayResult {
    val root = JSONObject(json)
    root.str("error")?.let { return TodayResult(emptyList(), it) }
    val plan = root.optJSONObject("plan") ?: return TodayResult(emptyList())
    val arr = plan.optJSONArray("items")
    val items = (0 until (arr?.length() ?: 0)).map { arr!!.getJSONObject(it) }.mapNotNull { o ->
        val status = o.optString("status")
        if (status !in SHOWN) return@mapNotNull null
        val startTime = o.str("start_time") ?: o.str("scheduled_date")?.takeIf { 'T' in it }?.let { localHm(it, zone) }
        val endTime = o.str("end_time")?.let { if ('T' in it) localHm(it, zone) else it.take(5) }
        val durationMin = o.int("duration_min")
        TodayItem(o.optString("page_id"), o.optString("title"), status, startTime, o.int("sp") ?: 0, endTime, durationMin)
    }
    val next = root.optJSONObject("next_event")?.let { e ->
        e.str("start")?.let { NextEvent(localHm(it, zone), e.optString("title")) }
    }
    val events = root.optJSONArray("events").let { a ->
        (0 until (a?.length() ?: 0)).mapNotNull { a!!.optJSONObject(it) }.mapNotNull { e ->
            val start = e.str("start") ?: return@mapNotNull null
            TodayEvent(localHm(start, zone), e.str("end")?.let { localHm(it, zone) }, e.optString("title"), e.optBoolean("all_day", false))
        }
    }
    return TodayResult(
        events = events,
        items = items,
        won = plan.optString("status") == "won",
        nextEvent = next,
        bbLevel = root.optJSONObject("bb")?.int("level"),
    )
}

/** Everything around the task list. Each field is optional: a failing endpoint just hides its bit. */
data class Vitals(
    val bb: Int? = null,
    val sleepScore: Int? = null,
    val sleepHours: Double? = null,
    val steps: Int? = null,
    val habitsDone: Int? = null,
    val habitsTotal: Int? = null,
    val inbox: Int? = null,
)

fun Vitals.withBodyBattery(json: String): Vitals {
    val o = JSONObject(json)
    if (!o.optBoolean("available", false)) return this
    return copy(bb = o.int("level"))
}

fun Vitals.withDailySummary(json: String): Vitals {
    val o = JSONObject(json)
    val body = o.optJSONObject("body")
    val h = o.optJSONObject("habits")
    val total = h?.let { (it.int("done") ?: 0) + (it.int("skipped") ?: 0) + (it.int("missed") ?: 0) }
    return copy(
        sleepScore = body?.int("sleep_score"),
        sleepHours = body?.takeUnless { it.isNull("sleep_duration_h") }?.optDouble("sleep_duration_h"),
        habitsDone = h?.int("done")?.takeIf { (total ?: 0) > 0 },
        habitsTotal = total?.takeIf { it > 0 },
    )
}

fun Vitals.withHealth(json: String): Vitals = copy(steps = JSONObject(json).int("steps"))

fun Vitals.withInbox(json: String): Vitals = copy(inbox = parseInbox(json).count)

/** 3.13 -> "3г08", the way the dashboard writes durations. */
fun hoursLabel(h: Double): String {
    val min = Math.round(h * 60).toInt()
    return "%dг%02d".format(java.util.Locale.ROOT, min / 60, min % 60)
}

fun stepsLabel(n: Int): String = if (n < 1000) "$n" else "%.1fk".format(java.util.Locale.ROOT, n / 1000.0)

internal fun parseHm(s: String?): LocalTime? =
    if (s == null || s.length < 5) null
    else try { LocalTime.parse(s.take(5)) } catch (_: Exception) { null }

/** Picks the earliest not-done item whose scheduled time is >= [now]. */
fun nextTimedTask(items: List<TodayItem>, now: LocalTime = LocalTime.now()): Pair<TodayItem, LocalTime>? =
    items
        .asSequence()
        .filter { it.status != "done" }
        .mapNotNull { item -> parseHm(item.startTime)?.let { item to it } }
        .filter { (_, time) -> !time.isBefore(now) }
        .minByOrNull { (_, time) -> time }

/** Formats the next timed task line for the widget, or null when there is none. */
fun formatNextTimedTask(items: List<TodayItem>, now: LocalTime = LocalTime.now()): String? {
    val (item, time) = nextTimedTask(items, now) ?: return null
    val hm = time.toString().take(5)
    val mins = ChronoUnit.MINUTES.between(now, time)
    return if (mins in 0..60) "⏰ $hm ${item.title} · через $mins хв" else "⏰ $hm ${item.title}"
}
