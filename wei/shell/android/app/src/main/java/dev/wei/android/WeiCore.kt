package dev.wei.android

import android.os.Handler
import android.os.Looper
import android.util.Log
import java.util.concurrent.LinkedBlockingQueue
import java.util.concurrent.TimeUnit
import java.util.concurrent.atomic.AtomicBoolean

class WeiCore(private val store: MirrorStore) {
    private data class Event(
        val type: Int,
        val handler: Int,
        val payload: String,
        val seq: Long,
    )

    private val events = LinkedBlockingQueue<Event>()
    private val wakePosted = AtomicBoolean(false)
    private val mainHandler = Handler(Looper.getMainLooper())

    companion object {
        init {
            System.loadLibrary("wei_core")
        }
    }

    fun start(homeDir: String, debugPort: Int) = nativeStart(homeDir, debugPort)

    fun postUiEvent(handler: Int, payload: String) {
        events.offer(Event(0, handler, payload, 0))
    }

    fun postKey(name: String) {
        events.offer(Event(1, 0, name, 0))
    }

    fun postInputFocused() {
        events.offer(Event(2, 0, "", 0))
    }

    fun postPlatformInfo(json: String) {
        events.offer(Event(5, 0, json, 0))
    }

    private fun postDrawAck(seq: Long) {
        events.offer(Event(3, 0, "", seq))
    }

    @Suppress("unused")
    private fun pollEvent(waitMillis: Long): Array<Any>? {
        val event = if (waitMillis < 0) {
            events.take()
        } else {
            events.poll(waitMillis, TimeUnit.MILLISECONDS)
        } ?: return null
        if (event.type == 4) wakePosted.set(false)
        return arrayOf(event.type, event.handler, event.payload, event.seq)
    }

    @Suppress("unused")
    private fun onOps(json: String) {
        mainHandler.post {
            val seq = store.apply(json)
            postDrawAck(seq)
        }
    }

    @Suppress("unused")
    private fun wakeup() {
        if (wakePosted.compareAndSet(false, true)) {
            events.offer(Event(4, 0, "", 0))
        }
    }

    @Suppress("unused")
    private fun onCoreExit(code: Int) {
        Log.i("WeiCore", "MoonBit core exited with $code")
    }

    private external fun nativeStart(homeDir: String, debugPort: Int)
}
