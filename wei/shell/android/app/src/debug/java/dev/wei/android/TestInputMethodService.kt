package dev.wei.android

import android.inputmethodservice.InputMethodService
import android.view.View
import android.widget.Button
import android.widget.LinearLayout

class TestInputMethodService : InputMethodService() {
    private var composing = ""
    private var compositionMode = false

    override fun onCreateInputView(): View {
        val root = LinearLayout(this).apply {
            orientation = LinearLayout.VERTICAL
        }
        listOf(
            listOf("q", "w", "e", "r", "t", "y", "u", "i", "o", "p"),
            listOf("a", "s", "d", "f", "g", "h", "j", "k", "l"),
            listOf("z", "x", "c", "v", "b", "n", "m", "compose"),
            listOf("space")
        ).forEach { keys ->
            val row = LinearLayout(this).apply {
                orientation = LinearLayout.HORIZONTAL
            }
            keys.forEach { label ->
                val button = Button(this).apply {
                    text = label
                    setOnClickListener { press(label) }
                }
                row.addView(button, LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f))
            }
            root.addView(row, LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, LinearLayout.LayoutParams.WRAP_CONTENT))
        }
        return root
    }

    override fun onStartInput(attribute: android.view.inputmethod.EditorInfo?, restarting: Boolean) {
        super.onStartInput(attribute, restarting)
        composing = ""
        compositionMode = false
    }

    private fun press(label: String) {
        val connection = currentInputConnection ?: return
        when {
            label == "compose" -> {
                compositionMode = true
                composing = ""
            }
            label == "space" -> {
                if (compositionMode && composing.isNotEmpty()) {
                    connection.commitText("你好", 1)
                    composing = ""
                    compositionMode = false
                } else {
                    connection.commitText(" ", 1)
                }
            }
            compositionMode -> {
                composing += label
                connection.setComposingText(composing, 1)
            }
            else -> connection.commitText(label, 1)
        }
    }
}
