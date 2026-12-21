package systems.dnull.ueswidget

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.app.RemoteInput
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import java.time.LocalTime
import java.time.format.DateTimeFormatter

data class NowNotificationContent(
    val title: String,
    val text: String,
)

private const val DEFAULT_BLOCK_MINUTES = 60L

internal fun itemEndTime(start: LocalTime, item: TodayItem): LocalTime {
    val explicitEnd = parseHm(item.endTime)
    if (explicitEnd != null && explicitEnd.isAfter(start)) return explicitEnd
    val mins = item.durationMin?.takeIf { it > 0 }?.toLong() ?: DEFAULT_BLOCK_MINUTES
    val endMin = start.hour * 60L + start.minute + mins
    return if (endMin >= 24 * 60L) LocalTime.MAX else start.plusMinutes(mins)
}

/** Open timed task whose [start, end) contains [now]. */
fun currentTimedBlock(items: List<TodayItem>, now: LocalTime = LocalTime.now()): TodayItem? =
    items
        .asSequence()
        .filter { it.status != "done" }
        .mapNotNull { item ->
            val start = parseHm(item.startTime) ?: return@mapNotNull null
            val end = itemEndTime(start, item)
            if (!now.isBefore(start) && now.isBefore(end)) item to start else null
        }
        .maxByOrNull { (_, start) -> start }
        ?.first

/** Earliest open timed task starting strictly after [now]. */
fun nextUpcomingTimedTask(items: List<TodayItem>, now: LocalTime = LocalTime.now()): Pair<TodayItem, LocalTime>? =
    items
        .asSequence()
        .filter { it.status != "done" }
        .mapNotNull { item -> parseHm(item.startTime)?.let { item to it } }
        .filter { (_, start) -> start.isAfter(now) }
        .minByOrNull { (_, start) -> start }

/** Builds the title and text for the ongoing "now + journal" shade notification. */
fun formatNowNotification(items: List<TodayItem>, now: LocalTime = LocalTime.now()): NowNotificationContent {
    val current = currentTimedBlock(items, now)
    val title = if (current != null) "Зараз: ${current.title}" else "Зараз нічого за планом"
    val next = nextUpcomingTimedTask(items, now)
    val text = if (next != null) "Далі ${next.second.toString().take(5)} ${next.first.title}" else ""
    return NowNotificationContent(title, text)
}

/**
 * Silent ongoing foreground notification showing the current/next planned block
 * with an inline-reply action ("Що робиш?") that posts to /api/journal.
 */
object NowNotifier {
    const val OLD_CHANNEL = "refresh"
    const val CHANNEL = "now_journal"
    const val NOTIFICATION_ID = 1
    const val KEY_REPLY = "journal_text"
    private const val ACTION_REPLY = "systems.dnull.ueswidget.JOURNAL_REPLY"

    private val EMPTY_CONTENT = NowNotificationContent("Зараз нічого за планом", "")

    @Volatile
    private var lastContent: NowNotificationContent? = null

    fun currentContent(): NowNotificationContent = lastContent ?: EMPTY_CONTENT

    fun ensureChannel(context: Context) {
        val nm = context.getSystemService(NotificationManager::class.java)
        nm.deleteNotificationChannel(OLD_CHANNEL)
        val ch = NotificationChannel(CHANNEL, "UES · зараз", NotificationManager.IMPORTANCE_LOW).apply {
            setSound(null, null)
            enableVibration(false)
        }
        nm.createNotificationChannel(ch)
    }

    fun initialNotification(context: Context): Notification {
        ensureChannel(context)
        val content = lastContent ?: EMPTY_CONTENT
        lastContent = content
        return build(context, content)
    }

    fun updateIfChanged(context: Context, today: TodayResult?, now: LocalTime = LocalTime.now()) {
        if (today == null || today.error != null) return
        val content = formatNowNotification(today.items, now)
        if (content == lastContent) return
        lastContent = content
        ensureChannel(context)
        context.getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, build(context, content))
    }

    fun postReplyResult(context: Context, replyText: String, subText: String) {
        val content = currentContent()
        ensureChannel(context)
        context.getSystemService(NotificationManager::class.java)
            .notify(NOTIFICATION_ID, build(context, content, subText, arrayOf(replyText)))
    }

    fun build(
        context: Context,
        content: NowNotificationContent,
        subText: String? = null,
        history: Array<CharSequence>? = null,
    ): Notification {
        val remoteInput = RemoteInput.Builder(KEY_REPLY)
            .setLabel("Що робиш зараз?")
            .build()
        val replyIntent = Intent(context, JournalReplyReceiver::class.java).apply {
            action = ACTION_REPLY
        }
        val replyPending = PendingIntent.getBroadcast(
            context,
            NOTIFICATION_ID,
            replyIntent,
            PendingIntent.FLAG_MUTABLE or PendingIntent.FLAG_UPDATE_CURRENT,
        )
        val replyAction = Notification.Action.Builder(null, "Що робиш?", replyPending)
            .addRemoteInput(remoteInput)
            .build()
        val builder = Notification.Builder(context, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_popup_sync)
            .setContentTitle(content.title)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .addAction(replyAction)
        if (content.text.isNotEmpty()) builder.setContentText(content.text)
        if (subText != null) builder.setSubText(subText)
        if (history != null) builder.setRemoteInputHistory(history)
        return builder.build()
    }
}

/** Handles the inline journal reply off the main thread and re-posts the notification with status. */
class JournalReplyReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        val text = RemoteInput.getResultsFromIntent(intent)
            ?.getCharSequence(NowNotifier.KEY_REPLY)
            ?.toString()
            ?.trim()
            .orEmpty()
        if (text.isEmpty()) {
            NowNotifier.ensureChannel(context)
            context.getSystemService(NotificationManager::class.java)
                .notify(NowNotifier.NOTIFICATION_ID, NowNotifier.build(context, NowNotifier.currentContent()))
            return
        }
        val pending = goAsync()
        CoroutineScope(Dispatchers.IO).launch {
            try {
                val ok = try {
                    postJournal(Settings.baseUrl(context), Settings.apiKey(context), text, "shade")
                    true
                } catch (_: Exception) {
                    false
                }
                val subText = if (ok) {
                    val hm = LocalTime.now().format(DateTimeFormatter.ofPattern("HH:mm"))
                    "Записано $hm ✓"
                } else {
                    "Не записано, спробуй ще"
                }
                NowNotifier.postReplyResult(context, text, subText)
            } finally {
                pending.finish()
            }
        }
    }
}
