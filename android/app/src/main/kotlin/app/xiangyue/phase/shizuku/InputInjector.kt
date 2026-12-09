package app.xiangyue.phase.shizuku

import android.os.SystemClock
import android.view.Display
import android.view.InputDevice
import android.view.InputEvent
import android.view.MotionEvent
import app.xiangyue.phase.vision.GestureStep
import kotlinx.coroutines.delay

/**
 * Cross-version privileged input injection for Android 10–17.
 *
 * Uses `InputManagerGlobal` on Android 14+ and falls back to `InputManager` on older releases.
 */
internal object InputInjector {
    private const val INJECT_INPUT_EVENT_MODE_ASYNC = 0
    private const val INJECT_INPUT_EVENT_MODE_WAIT_FOR_FINISH = 2

    private val setDisplayIdMethod by lazy {
        runCatching {
            InputEvent::class.java.getDeclaredMethod("setDisplayId", Int::class.javaPrimitiveType).apply {
                isAccessible = true
            }
        }.getOrNull()
    }

    private data class Backend(val instance: Any, val inject: java.lang.reflect.Method)

    private val backend: Backend? by lazy {
        findBackend("android.hardware.input.InputManagerGlobal")
            ?: findBackend("android.hardware.input.InputManager")
    }

    private fun findBackend(className: String): Backend? = runCatching {
        val type = Class.forName(className)
        val instance = type.getDeclaredMethod("getInstance").apply { isAccessible = true }.invoke(null)
            ?: return@runCatching null
        val inject = type.getMethod("injectInputEvent", InputEvent::class.java, Int::class.javaPrimitiveType)
        Backend(instance, inject)
    }.getOrNull()

    fun inject(event: InputEvent, displayId: Int): Boolean =
        injectWithMode(event, displayId, INJECT_INPUT_EVENT_MODE_WAIT_FOR_FINISH)

    /** 实时预览触控/按键使用非阻塞 ASYNC 注入，避免高刷滑动期间阻塞调用线程。 */
    fun injectAsync(event: InputEvent, displayId: Int): Boolean =
        injectWithMode(event, displayId, INJECT_INPUT_EVENT_MODE_ASYNC)

    private fun injectWithMode(event: InputEvent, displayId: Int, mode: Int): Boolean {
        val setter = setDisplayIdMethod
        if (setter != null) {
            setter.invoke(event, displayId)
        } else if (displayId != Display.DEFAULT_DISPLAY) {
            return false
        }
        val target = backend ?: return false
        return target.inject.invoke(target.instance, event, mode) == true
    }

    suspend fun stroke(
        displayId: Int,
        x: Float,
        y: Float,
        endX: Float,
        endY: Float,
        durationMs: Long,
        checkpoint: suspend () -> Unit,
    ): Boolean {
        val down = SystemClock.uptimeMillis()
        var pressed = false
        fun send(action: Int, px: Float, py: Float): Boolean {
            val event = MotionEvent.obtain(down, SystemClock.uptimeMillis(), action, px, py, 0)
            event.source = InputDevice.SOURCE_TOUCHSCREEN
            return try {
                inject(event, displayId)
            } finally {
                event.recycle()
            }
        }
        try {
            if (!send(MotionEvent.ACTION_DOWN, x, y)) return false
            pressed = true
            val steps = (durationMs / 16L).coerceAtLeast(1L).toInt()
            val stepDelay = (durationMs / steps).coerceAtLeast(1L)
            for (step in 1..steps) {
                delay(stepDelay)
                checkpoint()
                if (step < steps) {
                    val fraction = step.toFloat() / steps
                    val px = x + (endX - x) * fraction
                    val py = y + (endY - y) * fraction
                    if (!send(MotionEvent.ACTION_MOVE, px, py)) return false
                }
            }
            val lifted = send(MotionEvent.ACTION_UP, endX, endY)
            pressed = false
            return lifted
        } finally {
            if (pressed) runCatching { send(MotionEvent.ACTION_CANCEL, x, y) }
        }
    }

    suspend fun gestureStep(
        displayId: Int,
        step: GestureStep,
        checkpoint: suspend () -> Unit,
    ): Boolean {
        if (step.type == "wait") {
            var remaining = step.durationMs
            while (remaining > 0L) {
                val slice = minOf(remaining, 50L)
                delay(slice)
                checkpoint()
                remaining -= slice
            }
            return true
        }
        val x = step.x!!.toFloat()
        val y = step.y!!.toFloat()
        return when (step.type) {
            "tap" -> stroke(displayId, x, y, x, y, 60L, checkpoint)
            "long_press" -> stroke(displayId, x, y, x, y, step.durationMs, checkpoint)
            "swipe" -> stroke(
                displayId,
                x,
                y,
                step.endX!!.toFloat(),
                step.endY!!.toFloat(),
                step.durationMs,
                checkpoint,
            )
            "double_tap" -> {
                if (!stroke(displayId, x, y, x, y, 60L, checkpoint)) return false
                delay(100L)
                checkpoint()
                stroke(displayId, x, y, x, y, 60L, checkpoint)
            }
            else -> false
        }
    }
}
