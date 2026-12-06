package dev.wei.android

import android.content.pm.ApplicationInfo
import android.os.Bundle
import androidx.activity.ComponentActivity
import androidx.activity.OnBackPressedCallback
import androidx.activity.compose.setContent
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.safeDrawingPadding
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.runtime.Composable
import androidx.compose.ui.Modifier
import java.io.File

class MainActivity : ComponentActivity() {
    private lateinit var core: WeiCore
    private lateinit var store: MirrorStore

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        store = MirrorStore()
        core = WeiCore(store)
        store.core = core
        setContent {
            WeiAppShell(store)
        }
        val home = File(filesDir, "wei-home")
        if (!home.exists()) home.mkdirs()
        val debugPort = if ((applicationInfo.flags and ApplicationInfo.FLAG_DEBUGGABLE) != 0) 9879 else -1
        core.start(home.absolutePath, debugPort)
        onBackPressedDispatcher.addCallback(this, object : OnBackPressedCallback(true) {
            override fun handleOnBackPressed() {
                if (store.consumesBack()) {
                    core.postKey("escape")
                } else {
                    isEnabled = false
                    onBackPressedDispatcher.onBackPressed()
                }
            }
        })
    }
}

@Composable
private fun WeiAppShell(store: MirrorStore) {
    MaterialTheme {
        Surface(Modifier.fillMaxSize()) {
            Box(Modifier.fillMaxSize().safeDrawingPadding()) {
                SemanticRoot(store)
            }
        }
    }
}
