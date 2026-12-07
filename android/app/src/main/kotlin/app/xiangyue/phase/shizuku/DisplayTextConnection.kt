package app.xiangyue.phase.shizuku

import android.app.UiAutomation
import android.content.Context
import android.view.Display

/** A short-lived, text-only automation connection in the already authorized UserService. */
internal class DisplayTextConnection(context: Context, target: String) {
    private val compat = UiAutomationCompat(
        context = context,
        targetPackage = target,
        includeViewIds = false,
    )

    fun open(display: Display): UiAutomation = try {
        compat.open(display)
    } catch (_: Throwable) {
        throw DisplayTextFault("textConnectionUnavailable")
    }

    fun close(): Boolean = compat.close()
}

internal class DisplayTextFault(val code: String) : Exception()
