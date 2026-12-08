package app.xiangyue.phase.browser

import android.content.Context
import android.graphics.Color
import android.view.View
import android.widget.FrameLayout
import io.flutter.plugin.common.StandardMessageCodec
import io.flutter.plugin.platform.PlatformView
import io.flutter.plugin.platform.PlatformViewFactory

/**
 * 将 [BrowserSessionHost] 中持久存活的原生 WebView 挂载到工作台前景的 PlatformView 工厂。
 *
 * 挂载与卸载均复用同一个 WebView 实例，收起工作台或切换标签时不销毁页面状态与登录态。
 */
class BrowserPlatformViewFactory(
    private val host: BrowserSessionHost,
) : PlatformViewFactory(StandardMessageCodec.INSTANCE) {

    override fun create(context: Context, viewId: Int, args: Any?): PlatformView {
        val params = args as? Map<*, *>
        val ownerId = (params?.get("ownerId") as? String)?.trim().orEmpty()
        val tabId = (params?.get("tabId") as? String)?.trim().orEmpty()
        return BrowserPlatformView(context, host, ownerId, tabId)
    }

    companion object {
        const val VIEW_TYPE = "phase/browser_view"
    }
}

private class BrowserPlatformView(
    context: Context,
    private val host: BrowserSessionHost,
    private val ownerId: String,
    private val tabId: String,
) : PlatformView {

    private val container = FrameLayout(context).apply {
        // 第三方网页内容区始终使用中性白底，不叠加巧月暖纸色。
        setBackgroundColor(Color.WHITE)
    }

    init {
        if (ownerId.isNotEmpty()) {
            host.attachTabToContainer(ownerId, tabId, container)
        }
    }

    override fun getView(): View = container

    override fun dispose() {
        if (ownerId.isNotEmpty()) {
            host.detachTabFromContainer(ownerId, tabId, container)
        }
    }
}
