package dev.wei.android

import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ColumnScope
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.RowScope
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxHeight
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.horizontalScroll
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.text.KeyboardActions
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Text
import androidx.compose.material3.TextField
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateListOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.focus.onFocusChanged
import androidx.compose.ui.graphics.Color
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.TextRange
import androidx.compose.ui.text.input.ImeAction
import androidx.compose.ui.text.input.TextFieldValue
import androidx.compose.ui.semantics.contentDescription
import androidx.compose.ui.semantics.semantics
import androidx.compose.ui.semantics.testTag
import androidx.compose.ui.semantics.testTagsAsResourceId
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import org.json.JSONObject

private fun prop(node: MirrorStore.MirrorNode, type: String): JSONObject? {
    val props = node.props ?: return null
    for (i in 0 until props.length()) {
        val item = props.optJSONObject(i) ?: continue
        if (item.optString("type") == type) return item
    }
    return null
}

private fun numberProp(node: MirrorStore.MirrorNode, type: String, fallback: Float = 0f): Float =
    prop(node, type)?.optDouble("value", fallback.toDouble())?.toFloat() ?: fallback

private fun boolProp(node: MirrorStore.MirrorNode, type: String): Boolean =
    prop(node, type)?.optBoolean("value", false) == true

private fun stringProp(node: MirrorStore.MirrorNode, type: String): String =
    prop(node, type)?.optString("value", "") ?: ""

private fun colorProp(node: MirrorStore.MirrorNode, type: String): Color? {
    val item = prop(node, type) ?: return null
    return Color(item.optLong("value", 0).toInt())
}

private fun sizeType(node: MirrorStore.MirrorNode, type: String): String? =
    prop(node, type)?.optJSONObject("size")?.optString("type")

private fun sizeValue(node: MirrorStore.MirrorNode, type: String): Float =
    prop(node, type)?.optJSONObject("size")?.optDouble("value", 0.0)?.toFloat() ?: 0f

private fun layoutModifier(
    node: MirrorStore.MirrorNode,
    base: Modifier,
    inScroll: Boolean,
    clickHandler: Int?,
    store: MirrorStore,
): Modifier {
    var modifier = base
    clickHandler?.let { handler ->
        modifier = modifier.clickable { store.postUiEvent(handler, "") }
    }
    when (sizeType(node, "width")) {
        "fill" -> modifier = modifier.fillMaxWidth()
        "px" -> modifier = modifier.width(sizeValue(node, "width").dp)
    }
    when (sizeType(node, "height")) {
        "fill" -> if (!inScroll) modifier = modifier.fillMaxHeight()
        "px" -> modifier = modifier.height(sizeValue(node, "height").dp)
    }
    val testId = stringProp(node, "test-id")
    val label = stringProp(node, "accessibility-label")
    val hint = stringProp(node, "accessibility-hint")
    if (testId.isNotEmpty() || label.isNotEmpty() || hint.isNotEmpty()) {
        modifier = modifier.semantics {
            if (testId.isNotEmpty()) testTag = testId
            val description = listOf(label, hint).filter { it.isNotEmpty() }.joinToString(", ")
            if (description.isNotEmpty()) contentDescription = description
        }
    }
    val padding = numberProp(node, "padding")
    if (padding > 0f) modifier = modifier.padding(padding.dp)
    val background = colorProp(node, "background")
    if (background != null) {
        modifier = modifier.background(background, androidx.compose.foundation.shape.RoundedCornerShape(numberProp(node, "corner-radius").dp))
    }
    return modifier
}

@Composable
fun SemanticRoot(store: MirrorStore) {
    val revision = store.revision
    Box(Modifier.fillMaxSize().semantics { testTagsAsResourceId = true }) {
        store.childrenOf(0).forEach { node ->
            key(node.id) {
                RenderNode(store, node, Modifier, inScroll = false)
            }
        }
    }
}

@Composable
private fun RenderNode(
    store: MirrorStore,
    node: MirrorStore.MirrorNode,
    modifier: Modifier,
    inScroll: Boolean,
) {
    val revision = store.revision
    val clickHandler = node.on["click"]
    val base = layoutModifier(node, modifier, inScroll, clickHandler, store)
    when (node.kind) {
        "column" -> {
            Column(
                modifier = base,
                verticalArrangement = Arrangement.spacedBy(numberProp(node, "gap").dp),
            ) {
                ColumnChildren(store, node.id, inScroll)
            }
        }
        "row" -> {
            val children = store.childrenOf(node.id)
            val canScrollHorizontally = children.none {
                it.kind == "spacer" || sizeType(it, "width") == "fill"
            }
            val rowModifier = if (canScrollHorizontally) {
                base.horizontalScroll(rememberScrollState())
            } else {
                base
            }
            Row(
                modifier = rowModifier,
                horizontalArrangement = Arrangement.spacedBy(numberProp(node, "gap").dp),
            ) {
                RowChildren(store, node.id, inScroll)
            }
        }
        "overlay" -> {
            Box(base) {
                SimpleChildren(store, node.id, inScroll)
            }
        }
        "scroll" -> {
            val scroll = rememberScrollState()
            val anchor = boolProp(node, "anchor-bottom")
            LaunchedEffect(anchor, revision) {
                if (anchor) scroll.scrollTo(scroll.maxValue)
            }
            Column(
                modifier = base.verticalScroll(scroll),
                verticalArrangement = Arrangement.spacedBy(numberProp(node, "gap").dp),
            ) {
                SimpleChildren(store, node.id, inScroll = true)
            }
        }
        "text" -> SemanticText(node, base)
        "button" -> SemanticButton(store, node, base)
        "text-input" -> SemanticInput(store, node, base)
        "spacer" -> Spacer(base)
        "image" -> Box(base)
        else -> Text(node.text.ifEmpty { node.kind }, modifier = base, color = Color.Gray)
    }
}

@Composable
private fun ColumnScope.ColumnChildren(store: MirrorStore, parentId: Int, inScroll: Boolean) {
    store.childrenOf(parentId).forEach { child ->
        key(child.id) {
            val weighted = !inScroll && (child.kind == "spacer" || sizeType(child, "height") == "fill")
            RenderNode(store, child, if (weighted) Modifier.weight(1f) else Modifier, inScroll)
        }
    }
}

@Composable
private fun RowScope.RowChildren(store: MirrorStore, parentId: Int, inScroll: Boolean) {
    store.childrenOf(parentId).forEach { child ->
        key(child.id) {
            val weighted = !inScroll && (child.kind == "spacer" || sizeType(child, "width") == "fill")
            RenderNode(store, child, if (weighted) Modifier.weight(1f) else Modifier, inScroll)
        }
    }
}

@Composable
private fun SimpleChildren(store: MirrorStore, parentId: Int, inScroll: Boolean) {
    store.childrenOf(parentId).forEach { child ->
        key(child.id) {
            RenderNode(store, child, Modifier, inScroll)
        }
    }
}

@Composable
private fun SemanticText(node: MirrorStore.MirrorNode, modifier: Modifier) {
    Text(
        text = node.text,
        modifier = modifier,
        color = colorProp(node, "color") ?: Color.Unspecified,
        fontSize = numberProp(node, "font-size", 14f).sp,
        fontWeight = if (boolProp(node, "bold")) FontWeight.Bold else FontWeight.Normal,
    )
}

private fun readableContentColor(background: Color): Color {
    if (background.alpha < 0.1f) return Color(0xff1d1b20)
    val luminance = 0.2126f * background.red + 0.7152f * background.green + 0.0722f * background.blue
    return if (luminance > 0.45f) Color(0xff1d1b20) else Color.White
}

@Composable
private fun SemanticButton(store: MirrorStore, node: MirrorStore.MirrorNode, modifier: Modifier) {
    val click = node.on["click"] ?: return
    val background = colorProp(node, "background")
    val colors = if (background != null) {
        ButtonDefaults.buttonColors(containerColor = background, contentColor = readableContentColor(background))
    } else {
        ButtonDefaults.buttonColors()
    }
    Button(onClick = { store.postUiEvent(click, "") }, modifier = modifier, colors = colors) {
        Text(
            node.text,
            color = colorProp(node, "color") ?: Color.Unspecified,
            fontSize = numberProp(node, "font-size", 14f).sp,
            fontWeight = if (boolProp(node, "bold")) FontWeight.Bold else FontWeight.Normal,
        )
    }
}

@Composable
private fun SemanticInput(store: MirrorStore, node: MirrorStore.MirrorNode, modifier: Modifier) {
    var localValue by remember(node.id) {
        mutableStateOf(TextFieldValue(node.text, selection = TextRange(node.text.length)))
    }
    val pendingEchoes = remember(node.id) { mutableStateListOf<String>() }
    LaunchedEffect(node.id, node.text) {
        val echoIndex = pendingEchoes.lastIndexOf(node.text)
        if (echoIndex >= 0) {
            repeat(echoIndex + 1) { pendingEchoes.removeAt(0) }
        } else if (localValue.text != node.text) {
            pendingEchoes.clear()
            if (localValue.composition == null) {
                localValue = TextFieldValue(node.text, selection = TextRange(node.text.length))
            }
        }
    }
    val focusRequester = remember(node.id) { FocusRequester() }
    val focused = boolProp(node, "focused")
    LaunchedEffect(focused) {
        if (focused) focusRequester.requestFocus()
    }
    TextField(
        value = localValue,
        onValueChange = { value ->
            val textChanged = value.text != localValue.text
            val compositionEnded = localValue.composition != null && value.composition == null
            localValue = value
            // Composition text is transient platform-editor state. It must not
            // cross the semantic bridge before the IME commits it.
            if (value.composition == null && (textChanged || compositionEnded)) {
                pendingEchoes.add(value.text)
                node.on["input"]?.let { handler -> store.postUiEvent(handler, value.text) }
            }
        },
        modifier = modifier
            .focusRequester(focusRequester)
            .onFocusChanged { state -> if (state.isFocused) store.postInputFocused() },
        placeholder = { Text(stringProp(node, "placeholder")) },
        singleLine = true,
        keyboardOptions = KeyboardOptions(imeAction = ImeAction.Done),
        keyboardActions = KeyboardActions(onDone = {
            node.on["submit"]?.let { handler -> store.postUiEvent(handler, "") }
        }),
    )
}
