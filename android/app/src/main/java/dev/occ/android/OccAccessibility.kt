package dev.occ.android

import android.accessibilityservice.AccessibilityService
import android.accessibilityservice.GestureDescription
import android.content.Intent
import android.graphics.Path
import android.graphics.Rect
import android.os.Bundle
import android.view.accessibility.AccessibilityEvent
import android.view.accessibility.AccessibilityNodeInfo
import kotlinx.coroutines.delay
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume

/**
 * OCC's hands and eyes on the phone: reads the current screen as a numbered list of what is there (text, buttons,
 * fields), and taps, types, scrolls and opens apps. Android only lets it run after you switch it on in
 * Settings > Accessibility > Installed apps > Open Cruise Control.
 */
class OccAccessibility : AccessibilityService() {

    class Item(val n: Int, val node: AccessibilityNodeInfo, val label: String, val kind: String, val bounds: Rect,
               val password: Boolean)

    private var items: List<Item> = emptyList()

    override fun onServiceConnected() {
        Occ.init(this); Occ.service = this
        if (!Occ.logText().trimEnd().endsWith("Screen access is on.")) Occ.log("Screen access is on.")   // Android may reconnect it right away: say it once
    }
    override fun onDestroy() { if (Occ.service === this) Occ.service = null; super.onDestroy() }
    override fun onAccessibilityEvent(event: AccessibilityEvent?) { }
    override fun onInterrupt() { }

    /** The screen as text for the model: one line per thing, "[n] kind 'label'". */
    fun snapshot(): String {
        val root = rootInActiveWindow ?: return "(cannot read the screen right now)"
        val pkg = root.packageName?.toString() ?: ""
        if (pkg == packageName) {   // OCC itself is in front: its Run/Stop buttons are not part of any task
            items = emptyList()
            return "App: Open Cruise Control (this app, which is running your task; nothing here is part of the task)\n(open the app the task needs, or press home)\n"
        }
        val app = try { packageManager.getApplicationLabel(packageManager.getApplicationInfo(pkg, 0)).toString() } catch (_: Exception) { pkg }
        val out = mutableListOf<Item>()
        fun walk(node: AccessibilityNodeInfo?, depth: Int) {
            if (node == null || depth > 40 || out.size >= 150) return
            if (node.isVisibleToUser) {
                val text = listOf(node.text, node.contentDescription, node.hintText)
                    .mapNotNull { it?.toString()?.trim() }.firstOrNull { it.isNotEmpty() } ?: ""
                val id = node.viewIdResourceName?.substringAfterLast('/') ?: ""
                val kind = when {
                    node.isEditable -> "field"
                    node.isCheckable -> if (node.isChecked) "switch(on)" else "switch(off)"
                    node.isClickable || node.isLongClickable -> "button"
                    node.isScrollable -> "list"
                    else -> "text"
                }
                val label = (if (text.isNotEmpty()) text else if (kind != "text") id.replace('_', ' ') else "").replace('\n', ' ').take(90)
                if (label.isNotEmpty() || kind == "field" || kind == "list") {
                    val r = Rect(); node.getBoundsInScreen(r)
                    if (r.width() > 0 && r.height() > 0) out += Item(out.size + 1, node, label, kind, r, node.isPassword)
                }
            }
            for (i in 0 until node.childCount) walk(node.getChild(i), depth + 1)
        }
        walk(root, 0)
        items = out
        val sb = StringBuilder("App: $app ($pkg)\n")
        for (it in out) sb.append("[${it.n}] ${it.kind}${if (it.password) " (password - never type here)" else ""} '${it.label}'\n")
        if (out.isEmpty()) sb.append("(nothing readable on screen)\n")
        return sb.toString()
    }

    fun onOwnScreen(): Boolean = rootInActiveWindow?.packageName?.toString() == packageName

    fun item(n: Int): Item? = items.firstOrNull { it.n == n }

    /** Tap: the control's own click action, else its clickable parent, else a finger tap on its middle. */
    suspend fun tap(n: Int): String {
        val it = item(n) ?: return "no item [$n] on this screen"
        var node: AccessibilityNodeInfo? = it.node
        while (node != null && !node.isClickable) node = node.parent
        if (node != null && node.performAction(AccessibilityNodeInfo.ACTION_CLICK)) return "tapped '${it.label}'"
        return if (gesture(it.bounds.exactCenterX(), it.bounds.exactCenterY(), it.bounds.exactCenterX(), it.bounds.exactCenterY(), 60))
            "tapped '${it.label}' (by touch)" else "could not tap '${it.label}'"
    }

    /** A real touch at the item's centre, for controls that accept an accessibility click but ignore it. */
    suspend fun touch(n: Int): String {
        val it = item(n) ?: return "no item [$n] on this screen"
        return if (gesture(it.bounds.exactCenterX(), it.bounds.exactCenterY(), it.bounds.exactCenterX(), it.bounds.exactCenterY(), 60))
            "touched '${it.label}'" else "could not touch '${it.label}'"
    }

    fun type(n: Int, text: String): String {
        val it = item(n) ?: return "no item [$n] on this screen"
        if (it.password) return "refused: that is a password field (OCC never types passwords)"
        it.node.performAction(AccessibilityNodeInfo.ACTION_FOCUS)
        val args = Bundle().apply { putCharSequence(AccessibilityNodeInfo.ACTION_ARGUMENT_SET_TEXT_CHARSEQUENCE, text) }
        return if (it.node.performAction(AccessibilityNodeInfo.ACTION_SET_TEXT, args)) "typed into '${it.label}'"
        else "could not type into [$n] '${it.label}' (not a text field?)"
    }

    suspend fun scroll(n: Int?, down: Boolean): String {
        val target = n?.let { item(it)?.node } ?: items.firstOrNull { it.kind == "list" }?.node
        val act = if (down) AccessibilityNodeInfo.ACTION_SCROLL_FORWARD else AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
        if (target != null && target.performAction(act)) return "scrolled ${if (down) "down" else "up"}"
        val m = resources.displayMetrics; val x = m.widthPixels / 2f
        val (a, b) = if (down) m.heightPixels * 0.7f to m.heightPixels * 0.3f else m.heightPixels * 0.3f to m.heightPixels * 0.7f
        return if (gesture(x, a, x, b, 300)) "swiped ${if (down) "up (to see more below)" else "down"}" else "could not scroll"
    }

    /** Scrolls each list on the screen in turn (down, then back up) until an item whose name contains [text] shows; reports its number.
     *  Every list, not just the first: on a tablet or a landscape phone, Settings and mail show a menu and a page side by side. */
    suspend fun find(text: String): String {
        val want = text.trim().lowercase()
        if (want.isEmpty()) return "find needs a name"
        fun hit() = items.firstOrNull { it.label.lowercase().contains(want) }
        var before = snapshot()
        hit()?.let { return "found [${it.n}] ${it.kind} '${it.label}' (now on screen)" }
        val lists = items.count { it.kind == "list" }.coerceAtLeast(1)
        for (k in 0 until lists) for (down in listOf(true, false)) for (i in 0 until 12) {
            val node = items.filter { it.kind == "list" }.getOrNull(k)?.node
            val act = if (down) AccessibilityNodeInfo.ACTION_SCROLL_FORWARD else AccessibilityNodeInfo.ACTION_SCROLL_BACKWARD
            if (node == null || !node.performAction(act)) { if (k == 0 && down && i == 0) scroll(null, true) else break }
            delay(700)
            val now = snapshot()
            hit()?.let { return "found [${it.n}] ${it.kind} '${it.label}' (now on screen)" }
            if (now == before) break; before = now   // the end of this list in this direction
        }
        val app = appNamed(text)
        return "'$text' is not on this screen, even after scrolling all of it" +
            (if (app != null) ". '$app' is an app: start it with {\"do\":\"open\",\"app\":\"$app\"}" else "")
    }

    fun global(what: String): String {
        val a = when (what) {
            "back" -> GLOBAL_ACTION_BACK; "home" -> GLOBAL_ACTION_HOME
            "recents" -> GLOBAL_ACTION_RECENTS; "notifications" -> GLOBAL_ACTION_NOTIFICATIONS
            else -> return "unknown key '$what'"
        }
        return if (performGlobalAction(a)) "pressed $what" else "could not press $what"
    }

    @Suppress("DEPRECATION")   // the flags form needs Android 13
    private fun launchers() = packageManager.queryIntentActivities(Intent(Intent.ACTION_MAIN).addCategory(Intent.CATEGORY_LAUNCHER), 0)

    /** The exact label of an installed app with this name, or null. */
    fun appNamed(name: String): String? {
        val want = name.trim().lowercase()
        return launchers().map { it.loadLabel(packageManager).toString() }.firstOrNull { it.lowercase() == want }
    }

    /** Opens an installed app by (part of) its name, e.g. "Gmail", "Field Nation". */
    fun open(name: String): String {
        val pm = packageManager
        val apps = launchers()
        val want = name.trim().lowercase()
        val hit = apps.firstOrNull { it.loadLabel(pm).toString().lowercase() == want }
            ?: apps.firstOrNull { it.loadLabel(pm).toString().lowercase().contains(want) }
            ?: return "no app called '$name' (installed: ${apps.map { it.loadLabel(pm).toString() }.sorted().take(60).joinToString(", ")})"
        val i = pm.getLaunchIntentForPackage(hit.activityInfo.packageName) ?: return "'$name' cannot be opened"
        startActivity(i.addFlags(Intent.FLAG_ACTIVITY_NEW_TASK))
        return "opened ${hit.loadLabel(pm)}"
    }

    private suspend fun gesture(x1: Float, y1: Float, x2: Float, y2: Float, ms: Long): Boolean = suspendCancellableCoroutine { c ->
        val p = Path().apply { moveTo(x1, y1); lineTo(x2, y2) }
        val g = GestureDescription.Builder().addStroke(GestureDescription.StrokeDescription(p, 0, ms)).build()
        val ok = dispatchGesture(g, object : GestureResultCallback() {
            override fun onCompleted(d: GestureDescription?) { if (c.isActive) c.resume(true) }
            override fun onCancelled(d: GestureDescription?) { if (c.isActive) c.resume(false) }
        }, null)
        if (!ok && c.isActive) c.resume(false)
    }
}
