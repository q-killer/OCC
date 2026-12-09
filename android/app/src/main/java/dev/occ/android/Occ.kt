package dev.occ.android

import android.app.Notification
import android.app.NotificationChannel
import android.app.NotificationManager
import android.app.PendingIntent
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Handler
import android.os.Looper
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.withTimeoutOrNull
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/** What the app, the accessibility service and the agent share: the run log, Stop, and approvals. */
object Occ {
    const val MODEL_FILE = "gemma-4-E2B-it.litertlm"
    const val MODEL_URL = "https://huggingface.co/litert-community/gemma-4-E2B-it-litert-lm/resolve/main/gemma-4-E2B-it.litertlm"
    private const val CHANNEL = "occ"
    private const val NOTE_RUN = 1
    private const val NOTE_ASK = 2

    @Volatile var service: OccAccessibility? = null
    @Volatile var stopRequested = false
    @Volatile var running = false
    private var pending: CompletableDeferred<Boolean>? = null

    private val lines = ArrayDeque<String>()
    private val listeners = mutableListOf<() -> Unit>()
    private val main = Handler(Looper.getMainLooper())
    private var logFile: File? = null

    fun init(ctx: Context) {
        if (logFile == null) logFile = File(ctx.getExternalFilesDir(null) ?: ctx.filesDir, "occ-log.txt")
        val nm = ctx.getSystemService(NotificationManager::class.java)
        if (nm.getNotificationChannel(CHANNEL) == null)
            nm.createNotificationChannel(NotificationChannel(CHANNEL, "Open Cruise Control", NotificationManager.IMPORTANCE_HIGH))
    }

    fun log(text: String) {
        val line = SimpleDateFormat("HH:mm:ss", Locale.US).format(Date()) + "  " + text
        synchronized(lines) { lines.addLast(line); while (lines.size > 400) lines.removeFirst() }
        try { logFile?.appendText(line + "\n") } catch (_: Exception) { }
        main.post { listeners.toList().forEach { it() } }
    }

    fun logText(): String = synchronized(lines) { lines.joinToString("\n") }
    fun listen(f: () -> Unit) { listeners += f }
    fun unlisten(f: () -> Unit) { listeners -= f }

    fun modelFile(ctx: Context): File = File(ctx.getExternalFilesDir(null) ?: ctx.filesDir, MODEL_FILE)

    private fun action(ctx: Context, what: String, code: Int): PendingIntent =
        PendingIntent.getBroadcast(ctx, code, Intent(ctx, Actions::class.java).setAction(what),
            PendingIntent.FLAG_IMMUTABLE or PendingIntent.FLAG_UPDATE_CURRENT)

    private fun openApp(ctx: Context): PendingIntent =
        PendingIntent.getActivity(ctx, 9, Intent(ctx, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK),
            PendingIntent.FLAG_IMMUTABLE)

    /** The "running" notification with its Stop button (shown while a task runs). */
    fun showRunning(ctx: Context, text: String) {
        val n = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_media_play)
            .setContentTitle("OCC is working")
            .setContentText(text)
            .setOngoing(true)
            .setOnlyAlertOnce(true)
            .setContentIntent(openApp(ctx))
            .addAction(Notification.Action.Builder(null, "Stop", action(ctx, "stop", 1)).build())
            .build()
        ctx.getSystemService(NotificationManager::class.java).notify(NOTE_RUN, n)
    }

    fun clearRunning(ctx: Context) = ctx.getSystemService(NotificationManager::class.java).cancel(NOTE_RUN)

    /** Asks the person (notification with Approve / Don't) and waits up to 5 minutes; no answer means no. */
    suspend fun approve(ctx: Context, question: String): Boolean {
        val d = CompletableDeferred<Boolean>(); pending = d
        val n = Notification.Builder(ctx, CHANNEL)
            .setSmallIcon(android.R.drawable.ic_dialog_alert)
            .setContentTitle("OCC asks before this")
            .setContentText(question)
            .setStyle(Notification.BigTextStyle().bigText(question))
            .setAutoCancel(true)
            .setContentIntent(openApp(ctx))
            .addAction(Notification.Action.Builder(null, "Approve", action(ctx, "yes", 2)).build())
            .addAction(Notification.Action.Builder(null, "Don't", action(ctx, "no", 3)).build())
            .build()
        val nm = ctx.getSystemService(NotificationManager::class.java)
        nm.notify(NOTE_ASK, n)
        log("ASK  $question")
        val ok = withTimeoutOrNull(5 * 60 * 1000L) { d.await() } ?: false
        nm.cancel(NOTE_ASK); pending = null
        log(if (ok) "     approved" else "     not approved")
        return ok
    }

    fun answer(yes: Boolean) { pending?.complete(yes) }
}

/** Taps on the notification buttons. */
class Actions : BroadcastReceiver() {
    override fun onReceive(ctx: Context, intent: Intent) {
        when (intent.action) {
            "stop" -> { Occ.stopRequested = true; Occ.answer(false); Occ.log("Stop pressed.") }
            "yes" -> Occ.answer(true)
            "no" -> Occ.answer(false)
        }
    }
}
