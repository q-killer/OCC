package dev.occ.android

import android.Manifest
import android.app.Activity
import android.app.DownloadManager
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Typeface
import android.net.Uri
import android.os.Bundle
import android.provider.Settings
import android.view.View
import android.view.WindowInsets
import android.widget.Button
import android.widget.EditText
import android.widget.LinearLayout
import android.widget.ScrollView
import android.widget.TextView
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/** One screen: what's ready (screen access, model), the task box, Run / Stop, and the live log. */
class MainActivity : Activity() {
    companion object { val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main) }   // outlives the screen: runs keep going in other apps

    private lateinit var status: TextView
    private lateinit var log: TextView
    private lateinit var logScroll: ScrollView
    private lateinit var task: EditText
    private lateinit var run: Button
    private val onLog = { refresh() }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        Occ.init(this)
        val pad = (12 * resources.displayMetrics.density).toInt()
        fun button(text: String, f: () -> Unit) = Button(this).apply { this.text = text; isAllCaps = false; setOnClickListener { f() } }
        status = TextView(this).apply { textSize = 15f }
        task = EditText(this).apply { hint = "What should OCC do? e.g. Open Gmail and tell me the newest email's subject"; minLines = 3 }
        run = button("Run") { start() }
        val row = LinearLayout(this).apply {
            addView(run); addView(button("Stop") { Occ.stopRequested = true; Occ.answer(false) })
            addView(button("Screen access") { startActivity(Intent(Settings.ACTION_ACCESSIBILITY_SETTINGS)) })
            addView(button("Model") { model() })
        }
        log = TextView(this).apply { typeface = Typeface.MONOSPACE; textSize = 12f; setTextIsSelectable(true) }
        logScroll = ScrollView(this).apply { addView(log) }
        actionBar?.hide()                                  // the screen has its own title; the bar only covered it
        setContentView(LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL; setPadding(pad, pad, pad, pad)
            // Android 15+ draws apps edge to edge: keep the title, status and buttons clear of the status bar,
            // the navigation bar, a camera cutout and the keyboard.
            setOnApplyWindowInsetsListener { v, insets ->
                val b = insets.getInsets(WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout() or WindowInsets.Type.ime())
                v.setPadding(pad + b.left, pad + b.top, pad + b.right, pad + b.bottom); WindowInsets.CONSUMED
            }
            addView(TextView(context).apply { text = "Open Cruise Control"; textSize = 22f; typeface = Typeface.DEFAULT_BOLD })
            addView(status); addView(task); addView(row)
            addView(logScroll, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, 0, 1f))
        })
        takeTask(intent)
        if (checkSelfPermission(Manifest.permission.POST_NOTIFICATIONS) != PackageManager.PERMISSION_GRANTED)
            requestPermissions(arrayOf(Manifest.permission.POST_NOTIFICATIONS), 1)
    }

    override fun onNewIntent(intent: Intent) { super.onNewIntent(intent); setIntent(intent); takeTask(intent) }

    /** A task handed over when OCC is opened (adb: am start -n dev.occ.android/.MainActivity --es task "..."; a shortcut;
     *  another app). It only fills the box: nothing runs until the person presses Run, so no other app can make OCC act. */
    private fun takeTask(i: Intent?) {
        val t = i?.getStringExtra("task")?.trim()?.take(2000) ?: return
        if (t.isNotEmpty() && !Occ.running) { task.setText(t); task.setSelection(t.length); Occ.log("Task filled in from outside; press Run to start it.") }
        i.removeExtra("task")
    }

    override fun onResume() { super.onResume(); Occ.listen(onLog); refresh() }
    override fun onPause() { Occ.unlisten(onLog); super.onPause() }

    private fun refresh() {
        val m = Occ.modelFile(this)
        status.text = buildString {
            append("Screen access: ").append(if (Occ.service != null) "on" else "OFF - tap Screen access, then Installed apps > Open Cruise Control")
            append("\nModel: ").append(when {
                Brain.ready -> "loaded (${Brain.where})"
                m.exists() -> "downloaded (%.1f GB), loads on Run".format(m.length() / 1e9)
                else -> "not downloaded - tap Model (about 2.6 GB, once)"
            })
            if (Occ.running) append("\nRunning ...")
        }
        run.isEnabled = !Occ.running
        log.text = Occ.logText()
        logScroll.post { logScroll.fullScroll(View.FOCUS_DOWN) }
    }

    /** Downloads the model once with Android's own downloader (shows progress in notifications), or says where it is. */
    private fun model() {
        val m = Occ.modelFile(this)
        if (m.exists()) { Occ.log("Model file: ${m.path} (${m.length() / 1_000_000} MB)"); return }
        val req = DownloadManager.Request(Uri.parse(Occ.MODEL_URL))
            .setTitle("OCC model (Gemma 4 E2B)")
            .setNotificationVisibility(DownloadManager.Request.VISIBILITY_VISIBLE_NOTIFY_COMPLETED)
            .setDestinationInExternalFilesDir(this, null, Occ.MODEL_FILE)
        getSystemService(DownloadManager::class.java).enqueue(req)
        Occ.log("Downloading the model (about 2.6 GB) to ${m.path}. Wi-Fi recommended. Or copy it there from a PC with adb push.")
    }

    private fun start() {
        val t = task.text.toString().trim()
        if (t.isEmpty()) { Occ.log("Type a task first."); return }
        Occ.stopRequested = false; Occ.running = true; refresh()
        val app = applicationContext
        scope.launch {
            try {
                if (!Brain.ready) { Occ.log("Loading the model (up to a minute the first time) ..."); Occ.log("     " + Brain.load(Occ.modelFile(app))) }
                val result = if (Brain.ready) Agent(app, t).run() else "The model is not available."
                Occ.log("RESULT $result")
            } catch (e: Throwable) {
                Occ.log("ERROR ${e.javaClass.simpleName}: ${e.message}")
            } finally {
                Occ.running = false; Occ.clearRunning(app); refresh()
                try { startActivity(Intent(app, MainActivity::class.java).addFlags(Intent.FLAG_ACTIVITY_NEW_TASK or Intent.FLAG_ACTIVITY_REORDER_TO_FRONT)) } catch (_: Exception) { }   // back to the log
            }
        }
    }
}
