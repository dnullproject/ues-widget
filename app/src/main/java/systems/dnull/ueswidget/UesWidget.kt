package systems.dnull.ueswidget

import android.content.Context
import android.content.Intent
import android.net.Uri
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import androidx.glance.GlanceId
import androidx.glance.GlanceModifier
import androidx.glance.action.ActionParameters
import androidx.glance.action.actionParametersOf
import androidx.glance.action.actionStartActivity
import androidx.glance.action.clickable
import androidx.glance.appwidget.GlanceAppWidget
import androidx.glance.appwidget.GlanceAppWidgetReceiver
import androidx.glance.appwidget.action.ActionCallback
import androidx.glance.appwidget.action.actionRunCallback
import androidx.glance.appwidget.action.actionStartActivity
import androidx.glance.appwidget.cornerRadius
import androidx.glance.appwidget.lazy.LazyColumn
import androidx.glance.appwidget.lazy.items
import androidx.glance.appwidget.provideContent
import androidx.glance.background
import androidx.glance.layout.Column
import androidx.glance.layout.Row
import androidx.glance.layout.fillMaxSize
import androidx.glance.layout.fillMaxWidth
import androidx.glance.layout.padding
import androidx.glance.text.FontWeight
import androidx.glance.text.Text
import androidx.glance.text.TextDecoration
import androidx.glance.text.TextStyle
import androidx.glance.unit.ColorProvider
import androidx.compose.runtime.Composable
import androidx.glance.action.Action
import androidx.glance.layout.Alignment
import androidx.glance.ColorFilter
import androidx.glance.Image
import androidx.glance.ImageProvider
import androidx.glance.appwidget.LinearProgressIndicator
import androidx.glance.layout.Box
import androidx.glance.layout.Spacer
import androidx.glance.layout.height
import androidx.glance.layout.size
import androidx.glance.layout.width
import java.time.ZoneId
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.async
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.launch
import android.appwidget.AppWidgetManager
import androidx.compose.runtime.getValue
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.datastore.preferences.core.longPreferencesKey
import androidx.glance.appwidget.GlanceAppWidgetManager
import androidx.glance.appwidget.state.updateAppWidgetState
import androidx.glance.currentState
import androidx.glance.state.PreferencesGlanceStateDefinition
import kotlinx.coroutines.withContext
import java.time.LocalTime
import java.time.format.DateTimeFormatter

// Monochrome look: bg/fg/muted/accent come from WidgetStyle; red is the only status colour.
private val RED = ColorProvider(Color(0xFFFF453A))
private val RULE = ColorProvider(Color(0xFF3A3A3C))
private val DIVIDER = ColorProvider(Color(0xFF2C2C2E))

private val PAGE_ID = ActionParameters.Key<String>("page_id")
private val IS_DONE = ActionParameters.Key<Boolean>("is_done")

class UesWidgetReceiver : GlanceAppWidgetReceiver() {
    override val glanceAppWidget = UesWidget()

    // The periodic APPWIDGET_UPDATE only recomposes a live Glance session; bump the tick so data reloads too.
    override fun onUpdate(context: Context, appWidgetManager: AppWidgetManager, appWidgetIds: IntArray) {
        super.onUpdate(context, appWidgetManager, appWidgetIds)
        RefreshService.start(context)
        val pending = goAsync()
        CoroutineScope(Dispatchers.Default).launch {
            try { refreshAll(context) } finally { pending.finish() }
        }
    }

    override fun onEnabled(context: Context) {
        super.onEnabled(context)
        RefreshService.start(context)
    }

    override fun onDisabled(context: Context) {
        super.onDisabled(context)
        RefreshService.stop(context)
    }
}

private val TICK = longPreferencesKey("tick")

// The last fetch. Fetching happens in the caller (receiver, action, settings), never in the composition: Glance
// cancels its session 45 s after a render (5 s when the phone idles), which silently dropped in-session fetches.
@Volatile private var latest: Snapshot? = null

/** Fetch fresh data, then redraw one widget from it. */
suspend fun refresh(context: Context, id: GlanceId) {
    latest = loadSnapshot(context)
    redraw(context, id)
}

suspend fun refreshAll(context: Context): TodayResult? {
    val snap = loadSnapshot(context)
    latest = snap
    GlanceAppWidgetManager(context).getGlanceIds(UesWidget::class.java).forEach { redraw(context, it) }
    return snap.result
}

// A Glance update alone would reuse what the running session already holds; the tick makes it pick up `latest`.
private suspend fun redraw(context: Context, id: GlanceId) {
    updateAppWidgetState(context, id) { it[TICK] = System.nanoTime() }
    UesWidget().update(context, id)
}

class RefreshCallback : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        RefreshService.start(context) // a widget tap may start it even when Android refused a background start
        refresh(context, glanceId)
    }
}

/** Tap on a task: done <-> reopen, then redraw from the server's state. */
class ToggleDoneCallback : ActionCallback {
    override suspend fun onAction(context: Context, glanceId: GlanceId, parameters: ActionParameters) {
        val id = parameters[PAGE_ID] ?: return
        val err = withContext(Dispatchers.IO) {
            try {
                toggleDone(Settings.baseUrl(context), Settings.apiKey(context), id, parameters[IS_DONE] ?: false)
                null
            } catch (e: Exception) {
                e.message ?: e.javaClass.simpleName
            }
        }
        if (err != null) UesWidget.lastError = "Не відмітилось: $err".take(48)
        refresh(context, glanceId)
    }
}

/** Everything one render needs, loaded together off the main thread. */
private data class Snapshot(
    val st: WidgetStyle,
    val dashboard: String,
    val result: TodayResult?,
    val vitals: Vitals,
    val system: SystemSnapshot?,
    val actionError: String?,
    val fetchedAt: String = LocalTime.now().format(DateTimeFormatter.ofPattern("HH:mm")),
)

private suspend fun loadSnapshot(context: Context): Snapshot = withContext(Dispatchers.IO) {
    val key = Settings.apiKey(context)
    val url = Settings.baseUrl(context)
    val dashboard = Settings.dashboardUrl(context)
    val st = WidgetStyle.load(context)
    val actionError = UesWidget.lastError.also { UesWidget.lastError = null }
    if (key.isBlank()) return@withContext Snapshot(st, dashboard, null, Vitals(), null, actionError)
    val today = async {
        try {
            fetchToday(url, key)
        } catch (e: Exception) {
            TodayResult(emptyList(), (e.message ?: e.javaClass.simpleName).take(40))
        }
    }
    val extras = async {
        val fetched = fetchVitals(url, key)
        InboxNotifier.notifyNew(context, fetched.inbox)
        fetched.vitals
    }
    val sys = async { if (st.showSystem || st.showAgents) fetchSystem(dashboard, key) else null }
    val alarms = async {
        try {
            AlarmScheduler.sync(context, fetchAlarms(url, key))
        } catch (_: Exception) {
        }
    }
    alarms.await()
    Snapshot(st, dashboard, today.await(), extras.await(), sys.await(), actionError)
}

class UesWidget : GlanceAppWidget() {
    companion object {
        // shortcut: in-memory only, lost if the process dies; fine for a one-shot hint.
        @Volatile var lastError: String? = null
    }

    override val stateDefinition = PreferencesGlanceStateDefinition

    override suspend fun provideGlance(context: Context, id: GlanceId) {
        val first = latest ?: loadSnapshot(context).also { latest = it }
        provideContent {
            val tick = currentState(TICK) ?: 0L
            // refresh() fetched before bumping the tick, so this only reads the cache.
            val startTick = remember { tick }
            val snap by produceState(first, tick) { if (tick != startTick) value = latest ?: first }
            Content(snap)
        }
    }
}


@Composable
private fun Content(snap: Snapshot) {
    val st = snap.st
    val result = snap.result
    val vitals = snap.vitals
    val system = snap.system
    val open = actionStartActivity(
        Intent(Intent.ACTION_VIEW, Uri.parse(snap.dashboard)).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
    )
    val nowMs = System.currentTimeMillis()
    val zone = ZoneId.systemDefault()
    val power = if (st.showSystem) system?.power else null
    val ok = result?.takeIf { it.error == null }
    val items = ok?.items.orEmpty()
    val timeline = buildTimeline(items, if (st.showStatus) ok?.events.orEmpty() else emptyList(), power?.outages.orEmpty(), nowMs, zone)
    val placed = timeline.rows.flatMap { it.tasks }.toSet()
    val untimed = items.filter { it.status != "done" && it !in placed }
    val done = items.filter { it.status == "done" }
    val msg = when {
        result == null -> "Налаштуй у застосунку"
        result.error != null -> "Помилка: ${result.error}"
        items.isEmpty() && timeline.rows.isEmpty() -> "Немає задач"
        else -> null
    }
    val needs = if (st.showSystem) system?.needsYou?.takeIf { it.any } else null
    val quota = if (st.showAgents) system?.quota.orEmpty() else emptyList()

    Column(GlanceModifier.fillMaxSize().background(st.bg).cornerRadius(st.corner.dp).padding(horizontal = 16.dp, vertical = 12.dp)) {
        Header(st, ok, vitals.bb ?: result?.bbLevel, snap.fetchedAt, open)
        if (snap.actionError != null) Text(snap.actionError, style = TextStyle(color = RED, fontSize = st.sp(12)))
        if (power != null) PowerBlock(st, power, nowMs, zone)
        LazyColumn(GlanceModifier.defaultWeight()) {
            if (msg != null) {
                item {
                    Text(
                        msg, GlanceModifier.padding(vertical = 4.dp),
                        style = TextStyle(color = if (result?.error != null) RED else st.muted, fontSize = st.sp(13))
                    )
                }
            }
            items(timeline.rows) { HourRow(st, it) }
            if (untimed.isNotEmpty() || done.isNotEmpty()) item { Spacer(GlanceModifier.height(6.dp)) }
            items(untimed) { OpenTaskRow(st, it) }
            items(done) { DoneTaskRow(st, it) }
        }
        if (needs != null) NeedsStrip(st, needs, open)
        if (system != null && quota.isNotEmpty()) QuotaBars(st, quota, nowMs)
        Metrics(st, vitals, system, nowMs, open)
    }
}

@Composable
private fun Icon(res: Int, tint: ColorProvider, size: Int, modifier: GlanceModifier = GlanceModifier) =
    Image(ImageProvider(res), null, modifier.size(size.dp), colorFilter = ColorFilter.tint(tint))

@Composable
private fun Header(st: WidgetStyle, result: TodayResult?, bb: Int?, fetchedAt: String, open: Action) {
    val counts = if (result != null && result.items.isNotEmpty()) "${result.done}/${result.items.size}" else null
    Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
        Row(GlanceModifier.defaultWeight().clickable(open), verticalAlignment = Alignment.CenterVertically) {
            Text("Сьогодні", style = TextStyle(color = st.fg, fontWeight = FontWeight.Bold, fontSize = st.sp(20)))
            if (counts != null) {
                Text(
                    " $counts",
                    style = TextStyle(color = if (result!!.won) st.accent else st.muted, fontWeight = FontWeight.Bold, fontSize = st.sp(20))
                )
            }
        }
        if (bb != null) {
            val c = if (bb < 25) RED else st.fg
            Icon(R.drawable.ic_bolt, c, 15)
            Text("$bb", style = TextStyle(color = c, fontWeight = FontWeight.Bold, fontSize = st.sp(15)))
        }
        // When the data was fetched, so a stale widget is visible at a glance.
        Text(" $fetchedAt", style = TextStyle(color = st.muted, fontSize = st.sp(11)))
        Spacer(GlanceModifier.width(8.dp))
        Box(GlanceModifier.size(44.dp).clickable(actionStartActivity<RecordActivity>()), contentAlignment = Alignment.Center) {
            Icon(R.drawable.ic_voice, st.fg, 44)
        }
        Box(GlanceModifier.size(40.dp).clickable(actionRunCallback<RefreshCallback>()), contentAlignment = Alignment.Center) {
            Icon(R.drawable.ic_refresh, st.muted, 20)
        }
    }
}

/** Cells laid out in equal columns, [columns] per row; the last row is padded so columns line up. */
@Composable
private fun Grid(columns: Int, top: Int, cells: List<@Composable () -> Unit>) {
    cells.chunked(columns).forEach { rowCells ->
        Row(GlanceModifier.fillMaxWidth().padding(top = top.dp), verticalAlignment = Alignment.CenterVertically) {
            rowCells.forEach { Row(GlanceModifier.defaultWeight(), verticalAlignment = Alignment.CenterVertically) { it() } }
            repeat(columns - rowCells.size) { Spacer(GlanceModifier.defaultWeight()) }
        }
    }
}

@Composable
private fun PowerBlock(st: WidgetStyle, power: SystemSnapshot.Power, nowMs: Long, zone: ZoneId) {
    val line = outageLine(power.outages, nowMs, zone)
    Column(GlanceModifier.fillMaxWidth().padding(top = 8.dp)) {
        if (line != null) {
            Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                Icon(R.drawable.ic_bolt_off, st.accent, 15)
                Text(" ${line.main}", style = TextStyle(color = st.accent, fontWeight = FontWeight.Bold, fontSize = st.sp(15)), maxLines = 1)
                Text("  ${line.detail}", GlanceModifier.defaultWeight(), style = TextStyle(color = st.muted, fontSize = st.sp(13)), maxLines = 1)
                if (line.next != null) Text(line.next, style = TextStyle(color = st.muted, fontSize = st.sp(13)), maxLines = 1)
            }
        }
        val cells = buildList<@Composable () -> Unit> {
            power.hosts.forEach { h ->
                add {
                    val c = if (h.on) st.fg else st.muted
                    Icon(if (h.on) R.drawable.ic_dot_on else R.drawable.ic_dot_off, c, 10)
                    Text(" ${h.name}", style = TextStyle(color = c, fontWeight = FontWeight.Medium, fontSize = st.sp(13)), maxLines = 1)
                }
            }
            power.ups?.let { u ->
                add {
                    val c = if (u.onBattery) RED else st.muted
                    Icon(R.drawable.ic_battery, c, 16)
                    if (u.chargePct != null) Text(" ${u.chargePct}%", style = TextStyle(color = c, fontSize = st.sp(13)), maxLines = 1)
                }
            }
        }
        Grid(4, 6, cells)
        Box(GlanceModifier.fillMaxWidth().height(1.dp).background(DIVIDER)) {}
    }
}

/** One hour of the timeline: label column, then hairline, optional now marker and the items starting in this hour. */
@Composable
private fun HourRow(st: WidgetStyle, row: TimelineRow) {
    val tint = when {
        row.outageStart && !row.outageEnd -> R.drawable.bg_outage_start
        row.outageEnd && !row.outageStart -> R.drawable.bg_outage_end
        row.inOutage -> R.drawable.bg_outage_mid
        else -> null
    }
    Row(GlanceModifier.fillMaxWidth()) {
        Text(
            row.label, GlanceModifier.width(44.dp).padding(top = 2.dp),
            style = TextStyle(
                color = if (row.inOutage) st.accent else st.muted,
                fontWeight = if (row.inOutage) FontWeight.Medium else FontWeight.Normal,
                fontSize = st.sp(12)
            )
        )
        val cell = GlanceModifier.defaultWeight()
        Column(if (tint != null) cell.background(ImageProvider(tint)) else cell) {
            Box(GlanceModifier.fillMaxWidth().height(if (row.outageStart) 2.dp else 1.dp).background(if (row.outageStart) st.accent else RULE)) {}
            if (row.isNow) {
                Row(GlanceModifier.fillMaxWidth(), verticalAlignment = Alignment.CenterVertically) {
                    Icon(R.drawable.ic_dot_on, st.fg, 10)
                    Box(GlanceModifier.defaultWeight().height(2.dp).background(st.fg)) {}
                }
            }
            if (row.tasks.isEmpty() && row.events.isEmpty()) Spacer(GlanceModifier.height(if (row.isNow) 14.dp else 26.dp))
            row.tasks.forEach { TaskBlock(st, it) }
            row.events.forEach { EventBlock(st, it) }
            if (row.outageEnd) {
                Spacer(GlanceModifier.height(4.dp))
                Box(GlanceModifier.fillMaxWidth().height(2.dp).background(st.accent)) {}
            }
        }
    }
}

private fun toggle(item: TodayItem) =
    actionRunCallback<ToggleDoneCallback>(actionParametersOf(PAGE_ID to item.pageId, IS_DONE to (item.status == "done")))

@Composable
private fun TaskBlock(st: WidgetStyle, item: TodayItem) {
    Box(GlanceModifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 3.dp)) {
        Row(
            GlanceModifier.fillMaxWidth().background(ImageProvider(R.drawable.bg_task)).padding(horizontal = 10.dp, vertical = 6.dp).clickable(toggle(item)),
            verticalAlignment = Alignment.CenterVertically
        ) {
            Icon(R.drawable.ic_circle_open, if (item.status == "running") st.accent else st.fg, 14)
            Text(
                item.title, GlanceModifier.defaultWeight().padding(start = 8.dp),
                style = TextStyle(color = st.fg, fontWeight = FontWeight.Medium, fontSize = st.sp(14)), maxLines = 2
            )
            if (st.showSp && item.sp > 0) Text(" ${item.sp}sp", style = TextStyle(color = st.muted, fontSize = st.sp(11)))
        }
    }
}

@Composable
private fun EventBlock(st: WidgetStyle, e: TodayEvent) {
    Box(GlanceModifier.fillMaxWidth().padding(horizontal = 6.dp, vertical = 3.dp)) {
        Text(
            "${e.start} ${e.title}",
            GlanceModifier.fillMaxWidth().background(ImageProvider(R.drawable.bg_event)).padding(horizontal = 10.dp, vertical = 5.dp),
            style = TextStyle(color = st.fg, fontSize = st.sp(13)), maxLines = 2
        )
    }
}

@Composable
private fun OpenTaskRow(st: WidgetStyle, item: TodayItem) {
    Row(GlanceModifier.fillMaxWidth().padding(vertical = 5.dp).clickable(toggle(item)), verticalAlignment = Alignment.CenterVertically) {
        Icon(R.drawable.ic_circle_open, if (item.status == "running") st.accent else st.fg, 14)
        Text(
            listOfNotNull(item.startTime, item.title).joinToString(" "), GlanceModifier.defaultWeight().padding(start = 10.dp),
            style = TextStyle(color = st.fg, fontWeight = FontWeight.Medium, fontSize = st.sp(15)), maxLines = 2
        )
        if (st.showSp && item.sp > 0) Text(" ${item.sp}sp", style = TextStyle(color = st.muted, fontSize = st.sp(11)))
    }
}

@Composable
private fun DoneTaskRow(st: WidgetStyle, item: TodayItem) {
    Row(GlanceModifier.fillMaxWidth().padding(vertical = 5.dp).clickable(toggle(item)), verticalAlignment = Alignment.CenterVertically) {
        Icon(R.drawable.ic_check, st.muted, 16)
        Text(
            listOfNotNull(item.startTime, item.title).joinToString(" "), GlanceModifier.defaultWeight().padding(start = 10.dp),
            style = TextStyle(color = st.muted, fontSize = st.sp(14), textDecoration = TextDecoration.LineThrough), maxLines = 2
        )
    }
}

/** Icon + number only; a chip is hidden at 0. */
@Composable
private fun NeedsStrip(st: WidgetStyle, n: SystemSnapshot.NeedsYou, open: Action) {
    Column(GlanceModifier.fillMaxWidth().padding(top = 6.dp)) {
        Box(GlanceModifier.fillMaxWidth().height(1.dp).background(DIVIDER)) {}
        Row(GlanceModifier.fillMaxWidth().padding(top = 8.dp).clickable(open), verticalAlignment = Alignment.CenterVertically) {
            listOf(
                Triple(R.drawable.ic_bell, RED, n.ntfy),
                Triple(R.drawable.ic_person, st.fg, n.ownerTasks),
                Triple(R.drawable.ic_robot, st.accent, n.agentsWaiting),
            ).filter { it.third > 0 }.forEach { (icon, c, count) ->
                Icon(icon, c, 18)
                Text(" $count", GlanceModifier.padding(end = 18.dp), style = TextStyle(color = c, fontWeight = FontWeight.Bold, fontSize = st.sp(15)))
            }
        }
    }
}

/** Per pool: used % of the 5h and 7d windows as bars, each labelled with the time to its reset. */
@Composable
private fun QuotaBars(st: WidgetStyle, quota: List<SystemSnapshot.Quota>, nowMs: Long) {
    Column(GlanceModifier.fillMaxWidth().padding(top = 8.dp)) {
        quotaGroups(quota).forEach { (label, windows) ->
            Row(GlanceModifier.fillMaxWidth().padding(top = 4.dp), verticalAlignment = Alignment.CenterVertically) {
                Text(label, GlanceModifier.width(18.dp), style = TextStyle(color = st.fg, fontWeight = FontWeight.Bold, fontSize = st.sp(13)))
                windows.take(2).forEach { q ->
                    val crit = q.state == "crit"
                    Column(GlanceModifier.defaultWeight().padding(end = 10.dp)) {
                        LinearProgressIndicator(
                            progress = q.usedPct.coerceIn(0, 100) / 100f,
                            modifier = GlanceModifier.fillMaxWidth().height(6.dp),
                            color = if (crit) RED else st.accent,
                            backgroundColor = DIVIDER,
                        )
                        Text(quotaLabel(q, nowMs), style = TextStyle(color = if (crit) RED else st.muted, fontSize = st.sp(11)), maxLines = 1)
                    }
                }
                repeat(2 - windows.take(2).size) { Spacer(GlanceModifier.defaultWeight()) }
            }
        }
    }
}

/** Icon + value cells, four per row; a cell with no data is left out. */
@Composable
private fun Metrics(st: WidgetStyle, v: Vitals, s: SystemSnapshot?, nowMs: Long, open: Action) {
    val cells = buildList<@Composable () -> Unit> {
        fun cell(icon: Int, text: String, color: ColorProvider = st.fg) = add {
            Icon(icon, if (color == RED) RED else st.muted, 14)
            Text(" $text", style = TextStyle(color = color, fontWeight = FontWeight.Medium, fontSize = st.sp(13)), maxLines = 1)
        }
        if (st.showFooter) {
            if (v.sleepScore != null) cell(R.drawable.ic_moon, "${v.sleepScore}" + (v.sleepHours?.let { " · ${hoursLabel(it)}" } ?: ""))
            if (v.steps != null) cell(R.drawable.ic_steps, stepsLabel(v.steps))
            if (v.habitsTotal != null) cell(R.drawable.ic_check, "${v.habitsDone ?: 0}/${v.habitsTotal}")
            if (v.inbox != null && v.inbox > 0) cell(R.drawable.ic_inbox, "${v.inbox}")
        }
        if (st.showSystem && s != null) {
            if (s.uptimeUp != null && s.uptimeTotal != null) {
                cell(R.drawable.ic_up, "${s.uptimeUp}/${s.uptimeTotal}", if (s.uptimeUp < s.uptimeTotal) RED else st.fg)
            }
            val fresh = s.errorsNew24h
            val errs = fresh ?: s.errors
            if (errs != null && errs > 0) cell(R.drawable.ic_bug, if (fresh != null) "+$errs" else "$errs")
            if (s.wellUpdatedAt != null) {
                val age = nowMs - s.wellUpdatedAt
                val level = s.wellLevel?.let { "%.2f%s".format(java.util.Locale.ROOT, it, if (s.wellUnit == "m") "м" else s.wellUnit) } ?: "?"
                if (age > WELL_STALE_MS) cell(R.drawable.ic_drop, "$level · ${ageLabel(age)}", RED) else cell(R.drawable.ic_drop, level)
            }
            s.backup?.let { b ->
                val age = b.lastSuccessAtMs?.let { ageLabel(nowMs - it) } ?: "?"
                cell(R.drawable.ic_history, age, if (backupBad(b, nowMs)) RED else st.fg)
            }
        }
    }
    if (cells.isEmpty()) return
    Column(GlanceModifier.fillMaxWidth().padding(top = 4.dp).clickable(open)) { Grid(4, 6, cells) }
}
