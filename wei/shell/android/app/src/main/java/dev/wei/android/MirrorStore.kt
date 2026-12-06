package dev.wei.android

import android.util.Log
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableLongStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.setValue
import org.json.JSONArray
import org.json.JSONObject

class MirrorStore {
    class MirrorNode(
        val id: Int,
        var parentId: Int,
        val kind: String,
        val key: String,
        var index: Int,
        initialProps: JSONArray?,
        initialText: String,
        initialOn: Map<String, Int>,
    ) {
        var props by mutableStateOf(initialProps)
        var text by mutableStateOf(initialText)
        var on by mutableStateOf(initialOn)
    }

    var revision by mutableLongStateOf(0L)
        private set

    private val nodes = mutableMapOf<Int, MirrorNode>()
    lateinit var core: WeiCore

    fun node(id: Int): MirrorNode? = nodes[id]

    fun childrenOf(parentId: Int): List<MirrorNode> {
        revision
        return nodes.values.filter { it.parentId == parentId }.sortedBy { it.index }
    }


    fun consumesBack(): Boolean {
        revision
        return nodes.values.any { it.key == "chat" || it.key == "global-search" }
    }

    fun apply(json: String): Long {
        return try {
            val doc = JSONObject(json)
            if (doc.optInt("version", 0) != 1) return 0
            val ops = doc.optJSONArray("ops")
            if (ops != null) {
                for (i in 0 until ops.length()) applyOp(ops.optJSONObject(i))
            }
            revision++
            doc.optLong("seq", 0)
        } catch (e: Exception) {
            Log.e("MirrorStore", "failed to apply semantic ops", e)
            0
        }
    }

    private fun applyOp(op: JSONObject?) {
        if (op == null) return
        val id = op.optInt("id", -1)
        if (id < 0) return
        when (op.optString("op")) {
            "create" -> {
                nodes[id] = MirrorNode(
                    id = id,
                    parentId = op.optInt("parent", 0),
                    kind = op.optString("kind", "column"),
                    key = op.optString("key", ""),
                    index = op.optInt("index", 0),
                    initialProps = op.optJSONArray("props"),
                    initialText = op.optString("text", ""),
                    initialOn = parseEvents(op.optJSONArray("on")),
                )
            }
            "update" -> {
                val node = nodes[id] ?: return
                node.props = op.optJSONArray("props")
                node.text = op.optString("text", "")
                node.on = parseEvents(op.optJSONArray("on"))
            }
            "remove" -> removeSubtree(id)
            "move" -> {
                val node = nodes[id] ?: return
                node.parentId = op.optInt("parent", node.parentId)
                node.index = op.optInt("index", node.index)
            }
        }
    }

    private fun removeSubtree(id: Int) {
        val childIds = nodes.values.filter { it.parentId == id }.map { it.id }
        childIds.forEach(::removeSubtree)
        nodes.remove(id)
    }

    private fun parseEvents(raw: JSONArray?): Map<String, Int> {
        val events = mutableMapOf<String, Int>()
        if (raw == null) return events
        for (i in 0 until raw.length()) {
            val pair = raw.optJSONArray(i) ?: continue
            if (pair.length() >= 2) events[pair.optString(0)] = pair.optInt(1)
        }
        return events
    }

    fun postUiEvent(handler: Int, payload: String) {
        if (::core.isInitialized) core.postUiEvent(handler, payload)
    }

    fun postInputFocused() {
        if (::core.isInitialized) core.postInputFocused()
    }
}
