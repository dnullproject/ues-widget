package systems.dnull.ueswidget

import java.time.Instant
import java.time.ZoneId

// Pure formatting and layout helpers for the widget; no Android or Glance types so they are unit-testable.

private const val MIN_MS = 60_000L

/** 40 min -> "40хв", 100 min -> "1г 40хв", 3d13h -> "3д 13г". */
fun countdown(ms: Long): String {
    val min = (ms / MIN_MS).coerceAtLeast(0)
    fun two(big: Long, bigU: String, small: Long, smallU: String) = "$big$bigU" + if (small > 0) " $small$smallU" else ""
    return when {
        min >= 24 * 60 -> two(min / (24 * 60), "д", min / 60 % 24, "г")
        min >= 60 -> two(min / 60, "г", min % 60, "хв")
        else -> "${min}хв"
    }
}

/** Minutes since the device-local midnight of the day containing [nowMs]; may be negative or >= 1440 for other days. */
fun minutesSinceMidnight(ms: Long, nowMs: Long, zone: ZoneId): Long {
    val midnight = Instant.ofEpochMilli(nowMs).atZone(zone).toLocalDate().atStartOfDay(zone).toInstant().toEpochMilli()
    return Math.floorDiv(ms - midnight, MIN_MS)
}

private fun hm(min: Long): String {
    val m = min.mod(1440L)
    return "%02d:%02d".format(java.util.Locale.ROOT, m / 60, m % 60)
}

/** "22–24", "22:30–24": the compact range used for the outage after the current one. */
private fun shortRange(startMin: Long, endMin: Long): String {
    fun h(m: Long): String = when {
        m == 1440L -> "24"
        m % 60 == 0L -> (m / 60 % 24).toString()
        else -> hm(m).trimStart('0')
    }
    return "${h(startMin)}–${h(endMin)}"
}

/** What the teal power line shows. [main] teal, [detail] muted, [next] muted on the right. */
data class OutageLine(val main: String, val detail: String, val next: String?)

/** The current or next outage plus the one after it; null when there is none in the list that has not ended. */
fun outageLine(outages: List<Outage>, nowMs: Long, zone: ZoneId, group: String = "2.1"): OutageLine? {
    val live = outages.filter { it.endMs > nowMs }.sortedBy { it.startMs }
    val first = live.firstOrNull() ?: return null
    fun m(ms: Long) = minutesSinceMidnight(ms, nowMs, zone)
    val next = live.getOrNull(1)?.let { "далі " + shortRange(m(it.startMs), m(it.endMs)) }
    return if (first.startMs <= nowMs) {
        OutageLine("зараз до ${hm(m(first.endMs))}", group, next)
    } else {
        OutageLine(
            "${hm(m(first.startMs))}–${hm(m(first.endMs))}",
            "$group · через ${countdown(first.startMs - nowMs)}",
            next,
        )
    }
}

/** "5h" -> "5г", anything else is the long window -> "7д". */
fun windowLabel(window: String): String = if (window == "5h") "5г" else "7д"

/** "5г · 1г 40хв": time to reset counted from resets_at, falling back to the server's resets_in text. */
fun quotaLabel(q: SystemSnapshot.Quota, nowMs: Long): String {
    val left = q.resetsAtMs?.let { countdown(it - nowMs) } ?: q.resetsIn
    return if (left.isNullOrBlank()) windowLabel(q.window) else "${windowLabel(q.window)} · $left"
}

/** Backup age as the grid shows it, red-flag included. */
fun backupBad(b: SystemSnapshot.Backup, nowMs: Long): Boolean =
    b.failed || b.lastSuccessAtMs == null || nowMs - b.lastSuccessAtMs > 24 * 60 * MIN_MS

// ---- timeline -------------------------------------------------------------------------------------------------

/** One hour row. [hour] is the hour of the day, 24+ means after midnight; [startMin] is its minute since today's midnight. */
data class TimelineRow(
    val startMin: Long,
    val tasks: List<TodayItem> = emptyList(),
    val events: List<TodayEvent> = emptyList(),
    val isNow: Boolean = false,
    /** Any outage overlaps this hour. */
    val inOutage: Boolean = false,
    /** An outage starts inside this hour: crisp line at the top. */
    val outageStart: Boolean = false,
    /** An outage ends inside this hour: crisp line at the bottom. */
    val outageEnd: Boolean = false,
) {
    val label get() = hm(startMin)
}

data class Timeline(val rows: List<TimelineRow>, val leftover: List<TodayItem>)

const val MAX_TIMELINE_ROWS = 8

private fun hmMinutes(s: String?): Int? =
    s?.takeIf { it.length >= 5 && it[2] == ':' }?.let {
        val h = it.substring(0, 2).toIntOrNull()
        val m = it.substring(3, 5).toIntOrNull()
        if (h == null || m == null) null else h * 60 + m
    }

/**
 * Hour rows from the current hour to the last timed item or outage (at most [MAX_TIMELINE_ROWS]).
 * Open timed tasks that do not fit (earlier than the current hour or past the cap) come back in [Timeline.leftover].
 * Returns null rows when there is nothing timed and no outage, so the caller skips the timeline.
 */
fun buildTimeline(
    items: List<TodayItem>,
    events: List<TodayEvent>,
    outages: List<Outage>,
    nowMs: Long,
    zone: ZoneId,
): Timeline {
    val nowMin = minutesSinceMidnight(nowMs, nowMs, zone)
    val firstHour = nowMin / 60 * 60
    val limit = firstHour + MAX_TIMELINE_ROWS * 60L
    val out = outages.map { minutesSinceMidnight(it.startMs, nowMs, zone) to minutesSinceMidnight(it.endMs, nowMs, zone) }
        .filter { (s, e) -> e > firstHour && s < limit }

    val timed = items.filter { it.status != "done" }.mapNotNull { t -> hmMinutes(t.startTime)?.let { t to it.toLong() } }
    // An event still running is parked in the current hour row; one that is over is dropped.
    val evs = events.filter { !it.allDay }.mapNotNull { e ->
        val s = hmMinutes(e.start) ?: return@mapNotNull null
        val end = hmMinutes(e.end) ?: s
        if (end < nowMin && s < nowMin) null else e to maxOf(s.toLong(), firstHour)
    }
    val fitTasks = timed.filter { (_, m) -> m >= firstHour && m < limit }
    val fitEvents = evs.filter { (_, m) -> m < limit }
    val leftover = timed.filter { it !in fitTasks }.map { it.first }

    val lastMin = (fitTasks.map { it.second } + fitEvents.map { it.second } + out.map { (_, e) -> e - 1 }).maxOrNull()
        ?: return Timeline(emptyList(), leftover)
    val count = (((minOf(lastMin, limit - 1) - firstHour) / 60) + 1).toInt()
    val rows = (0 until count).map { i ->
        val rs = firstHour + i * 60L
        val re = rs + 60
        TimelineRow(
            startMin = rs,
            tasks = fitTasks.filter { (_, m) -> m >= rs && m < re }.sortedBy { it.second }.map { it.first },
            events = fitEvents.filter { (_, m) -> m >= rs && m < re }.sortedBy { it.second }.map { it.first },
            isNow = i == 0,
            inOutage = out.any { (s, e) -> s < re && e > rs },
            outageStart = out.any { (s, _) -> s >= rs && s < re },
            outageEnd = out.any { (_, e) -> e > rs && e <= re },
        )
    }
    return Timeline(rows, leftover)
}
