package dev.occ.android

import android.content.Context
import kotlinx.coroutines.delay
import org.json.JSONObject

/**
 * The loop: read the screen, ask the model for one step, do it, repeat until done. Same rules as OCC on Windows:
 * it asks before anything that can't be undone, never types passwords, and stops on Stop or after it repeats itself.
 */
class Agent(private val ctx: Context, private val task: String, private val maxSteps: Int = 30) {

    private val history = mutableListOf<String>()

    // Words on a control that mean the tap could send, pay, publish or destroy something: ask first.
    private val cantUndo = Regex("""\b(send|pay|buy|purchase|order|checkout|check out|place|delete|remove|erase|post|publish|share|submit|confirm|transfer|accept|book|call|uninstall|reset|sign out|log out|unsubscribe)\b""", RegexOption.IGNORE_CASE)

    private fun prompt(screen: String) = """
You are Open Cruise Control on an Android phone. You do the person's task by operating the phone one step at a time.
TASK: $task

WHAT IS ON THE SCREEN NOW (numbered):
$screen
STEPS SO FAR (oldest first):
${if (history.isEmpty()) "(none yet)" else history.takeLast(10).joinToString("\n")}

Reply with ONE JSON object and nothing else. Choices:
{"do":"tap","n":3,"why":"..."}                 tap item [3]
{"do":"type","n":5,"text":"...","why":"..."}   put text into field [5] (never a password field)
{"do":"find","text":"About phone","why":"..."}  scroll this screen until something with that name shows, and get its number
{"do":"scroll","dir":"down","why":"..."}        see more (dir: down or up; add "n" for a specific list)
{"do":"open","app":"Gmail","why":"..."}         open an app by name
{"do":"key","key":"back","why":"..."}           back, home, recents or notifications
{"do":"wait","secs":2,"why":"..."}              let the screen load
{"do":"done","text":"what was done or found"}   the task is finished: say the result
{"do":"ask","text":"question"}                  you need the person to decide or tell you something
Use only numbers that are in the list above. If a step did not work, try something different.
To start an app use "open" with its name; do not tap icons or banners on the home screen.
To reach something by name that is not in the list, use "find" instead of scrolling yourself.
After you open something, its name usually shows at the top as a heading: you are on that screen now, so do not tap it again;
read the list for what the task asks, or "find" it by name (for example {"do":"find","text":"Battery"}).
If this screen is not on the way to the task, go back with {"do":"key","key":"back"}.
""".trimIndent()

    private fun parse(raw: String): JSONObject? {
        val a = raw.indexOf('{'); val b = raw.lastIndexOf('}')
        if (a < 0 || b <= a) return null
        return try { JSONObject(raw.substring(a, b + 1)) } catch (_: Exception) { null }
    }

    suspend fun run(): String {
        val svc = Occ.service ?: return "Screen access is off: switch on Open Cruise Control in Settings > Accessibility."
        if (!Brain.ready) return "The model is not loaded."
        Occ.log("TASK $task")
        if (svc.onOwnScreen()) { svc.global("home"); delay(1000) }   // start from the home screen, not from OCC's own Run button
        var last = ""; var same = 0; var bad = 0
        for (step in 1..maxSteps) {
            if (Occ.stopRequested) return "Stopped by you."
            val screen = svc.snapshot()
            Occ.showRunning(ctx, "Step $step: thinking")
            val t0 = System.currentTimeMillis()
            val raw = try { Brain.ask(prompt(screen)) } catch (e: Exception) { return "The model failed: ${e.message}" }
            if (Occ.stopRequested) return "Stopped by you."
            val d = parse(raw)
            if (d == null) {
                Occ.log("     the model's answer was not a step: ${raw.take(200)}")
                if (++bad >= 3) return "The model kept answering without a usable step."
                history += "$step. (answer was not one JSON step - reply with one JSON object only)"; continue
            }
            bad = 0
            val what = d.optString("do"); val n = d.optInt("n", -1)
            // the same step on the same screen three times is a loop; the same step on a changing screen (scrolling a long list) is not
            val key = "$what|$n|${d.optString("text")}|${d.optString("app")}|${d.optString("dir")}|${d.optString("key")}|${screen.hashCode()}"
            same = if (key == last) same + 1 else 0; last = key
            if (same >= 2) return "Stopped: it tried the same step three times ($what)."
            Occ.log("STEP $step (${(System.currentTimeMillis() - t0) / 1000} s): $what ${if (n > 0) "[$n] " else ""}${d.optString("text", d.optString("app", d.optString("key", d.optString("dir"))))}  -- ${d.optString("why")}")
            val result0 = when (what) {
                "tap" -> {
                    val it = svc.item(n)
                    if (it != null && cantUndo.containsMatchIn(it.label) && !Occ.approve(ctx, "Tap '${it.label}'? This may send, pay, post or delete something."))
                        "not approved by the person: do not try this again; choose another way or finish with ask"
                    else svc.tap(n)
                }
                "type" -> svc.type(n, d.optString("text"))
                "scroll" -> svc.scroll(if (n > 0) n else null, d.optString("dir", "down") != "up")
                "find" -> svc.find(d.optString("text"))
                "open" -> svc.open(d.optString("app"))
                "key" -> svc.global(d.optString("key"))
                "wait" -> { delay((d.optDouble("secs", 2.0).coerceIn(0.5, 15.0) * 1000).toLong()); "waited" }
                "done" -> return "Done: ${d.optString("text")}"
                "ask" -> return "Needs you: ${d.optString("text")}"
                else -> "unknown step '$what'"
            }
            // tell the model when its step changed nothing, so it tries something else instead of repeating it
            var note = if (what in setOf("tap", "type", "scroll", "key", "open")) { delay(800); if (svc.snapshot() == screen) ", but the screen did not change" else "" } else ""
            if (note.isNotEmpty() && what == "tap" && result0.startsWith("tapped") && !result0.contains("by touch")) {
                // some apps accept the accessibility click and ignore it: try once more with a real touch (the screen, so the numbers, are unchanged)
                svc.touch(n); delay(800)
                note = if (svc.snapshot() == screen) ", but the screen did not change (also tried a real touch; if its page is already showing, read it or use find)" else " (needed a real touch)"
            }
            val result = result0 + note
            Occ.log("     $result")
            history += "$step. $what${if (n > 0) " [$n]" else ""} -> $result"
            delay(1200)   // let the screen settle before reading it again
        }
        return "Not finished after $maxSteps steps."
    }
}
