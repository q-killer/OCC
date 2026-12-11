package dev.occ.android

import com.google.ai.edge.litertlm.Backend
import com.google.ai.edge.litertlm.Engine
import com.google.ai.edge.litertlm.EngineConfig
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.withContext
import java.io.File

/** The model, on this phone (Gemma 4 E2B through Google's LiteRT-LM): GPU when it starts, else CPU. Nothing leaves the phone. */
object Brain {
    private var engine: Engine? = null
    var where = ""; private set

    val ready get() = engine != null

    suspend fun load(model: File): String = withContext(Dispatchers.IO) {
        if (engine != null) return@withContext "model already loaded ($where)"
        if (!model.exists()) return@withContext "no model at ${model.path}"
        for ((name, backend) in listOf("GPU" to Backend.GPU(), "CPU" to Backend.CPU())) {
            try {
                val e = Engine(EngineConfig(modelPath = model.path, backend = backend))
                e.initialize()
                engine = e; where = name
                return@withContext "model loaded ($name)"
            } catch (t: Throwable) {
                Occ.log("     $name did not start (${t.message?.lineSequence()?.firstOrNull()?.substringBefore(": ERROR")?.take(80) ?: t.javaClass.simpleName}); trying the next")
            }
        }
        "the model would not start on GPU or CPU"
    }

    /** One question, one answer: a fresh conversation each step, so the prompt holds everything the model needs. */
    suspend fun ask(prompt: String): String = withContext(Dispatchers.IO) {
        val e = engine ?: throw IllegalStateException("model not loaded")
        e.createConversation().use { c -> c.sendMessage(prompt).toString() }
    }

    fun close() { try { engine?.close() } catch (_: Throwable) { }; engine = null }
}
