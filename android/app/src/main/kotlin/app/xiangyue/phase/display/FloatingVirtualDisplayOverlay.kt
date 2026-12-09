package app.xiangyue.phase.display

import android.animation.ValueAnimator
import android.content.Context
import android.graphics.Color
import android.graphics.Outline
import android.graphics.PixelFormat
import android.graphics.Rect
import android.graphics.SurfaceTexture
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.os.SystemClock
import android.text.TextUtils
import android.util.DisplayMetrics
import android.util.TypedValue
import android.view.Gravity
import android.view.MotionEvent
import android.view.Surface
import android.view.TextureView
import android.view.View
import android.view.ViewConfiguration
import android.view.ViewOutlineProvider
import android.view.WindowInsets
import android.view.WindowManager
import android.widget.FrameLayout
import android.widget.LinearLayout
import android.widget.TextView
import app.xiangyue.phase.accessibility.OverlaySpring
import app.xiangyue.phase.accessibility.QiaoyueOverlayDrawables
import app.xiangyue.phase.accessibility.QiaoyueOverlayPalette
import app.xiangyue.phase.accessibility.QiaoyueOverlayTypography
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

/** 悬浮虚拟屏窗口的三种呈现形态。 */
internal enum class FloatingDisplayForm {
    EXPANDED,
    MINIMIZED,
    DOCKED,
}

/**
 * 巧月风格系统悬浮虚拟屏窗口（零拷贝 `TextureView` 硬件渲染）：
 * - 输入：当前虚拟屏元信息（应用名、分辨率、是否由相月操作中、巧月深浅主题）与窗口类型；
 * - 输出：通过回调向 [VirtualDisplayPreviewController] 提供 `Surface` 生命周期、实时触控、按键、收起/还原与关闭信号；
 * - 性能优化：
 *   1. `TextureView` 直接接收特权进程 SurfaceFlinger 帧，不经过 Flutter 引擎；
 *   2. 拖动仅更新 `WindowManager.LayoutParams.x/y`，缩放复用同一 `TextureView` 与 `Surface` 零闪屏重建；
 *   3. 最小化为结扣或贴边小签时立刻通过 `onSurfaceUnavailable` 释放虚拟屏 Surface 推流，不可见期间 0 帧能耗。
 */
internal class FloatingVirtualDisplayOverlay(
    private val context: Context,
    private val windowType: Int,
    private val onSurfaceAvailable: (Surface) -> Unit,
    private val onSurfaceUnavailable: () -> Unit,
    private val onFormChanged: (FloatingDisplayForm) -> Unit,
    private val onReturnToWorkbench: () -> Unit,
    private val onCloseRequested: () -> Unit,
    private val onTouch: (action: Int, displayX: Float, displayY: Float) -> Unit,
    private val onKey: (key: String) -> Unit,
) {
    private val windowManager = context.getSystemService(WindowManager::class.java)
    private val density = context.resources.displayMetrics.density
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
    private val moveThrottle = TouchMoveThrottle()

    private var rootContainer: FrameLayout? = null
    private var params: WindowManager.LayoutParams? = null
    private var expandedPanel: LinearLayout? = null
    private var headerBar: LinearLayout? = null
    private var headerDot: FloatingStatusDotView? = null
    private var headerTitle: TextView? = null
    private var returnBtn: FloatingDisplayIconView? = null
    private var minimizeBtn: FloatingDisplayIconView? = null
    private var closeBtn: FloatingDisplayIconView? = null
    private var viewportFrame: FrameLayout? = null
    private var textureView: TextureView? = null
    private var agentMaskLabel: TextView? = null
    private var footerBar: LinearLayout? = null
    private var backBtn: FloatingDisplayIconView? = null
    private var homeBtn: FloatingDisplayIconView? = null
    private var resizePresetBtn: FloatingDisplayIconView? = null
    private var cornerGrip: FloatingDisplayIconView? = null
    private var headerDivider: View? = null
    private var footerDivider: View? = null

    private var minimizedPill: LinearLayout? = null
    private var minimizedDot: FloatingStatusDotView? = null
    private var minimizedLabel: TextView? = null
    private var minimizedExpandIcon: FloatingDisplayIconView? = null

    private var dockedTab: LinearLayout? = null
    private var dockedHandle: View? = null
    private var dockedDot: FloatingStatusDotView? = null

    private var previewSurface: Surface? = null
    private var snapAnimator: ValueAnimator? = null

    private var attached = false
    private var form: FloatingDisplayForm = FloatingDisplayForm.EXPANDED
    private var dockSide: Int = 1 // -1 左侧，1 右侧
    private var sizePreset: FloatingDisplaySizePreset = FloatingDisplaySizePreset.MEDIUM
    private var customViewportWidthPx: Int? = null
    private var lastExpandedX: Int? = null
    private var lastExpandedY: Int? = null

    private var darkTheme: Boolean = false
    private var displayTitle: String = "虚拟屏"
    private var displayWidth: Int = VirtualDisplayPreviewPolicy.DEFAULT_DISPLAY_WIDTH
    private var displayHeight: Int = VirtualDisplayPreviewPolicy.DEFAULT_DISPLAY_HEIGHT
    private var agentControlled: Boolean = false

    val isVisible: Boolean get() = attached
    val isExpanded: Boolean get() = attached && form == FloatingDisplayForm.EXPANDED
    val currentSurface: Surface? get() = previewSurface?.takeIf { it.isValid }

    fun show(
        title: String,
        displayWidth: Int,
        displayHeight: Int,
        agentControlled: Boolean,
        darkTheme: Boolean,
    ): Boolean {
        this.displayTitle = title.ifBlank { "虚拟屏" }
        this.displayWidth = displayWidth.coerceAtLeast(1)
        this.displayHeight = displayHeight.coerceAtLeast(1)
        this.agentControlled = agentControlled
        this.darkTheme = darkTheme

        if (!attached) {
            form = FloatingDisplayForm.EXPANDED
            val root = buildRootView()
            val bounds = computeExpandedBounds()
            lastExpandedX = bounds.x
            lastExpandedY = bounds.y
            val lp = WindowManager.LayoutParams(
                bounds.width,
                bounds.height,
                windowType,
                WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                    WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS or
                    WindowManager.LayoutParams.FLAG_HARDWARE_ACCELERATED,
                PixelFormat.TRANSLUCENT,
            ).apply {
                gravity = Gravity.TOP or Gravity.START
                x = bounds.x
                y = bounds.y
            }
            val added = runCatching {
                windowManager.addView(root, lp)
                true
            }.getOrDefault(false)
            if (!added) {
                releaseTextureSurface()
                rootContainer = null
                return false
            }
            rootContainer = root
            params = lp
            attached = true
            applyExpandedViewportSize(bounds.viewportWidth, bounds.viewportHeight)
            applyThemeAndContent()
            updateFormVisibility()
            return true
        }

        if (form != FloatingDisplayForm.EXPANDED) {
            switchForm(FloatingDisplayForm.EXPANDED)
        } else {
            applyThemeAndContent()
            relayoutForCurrentForm(animate = false)
        }
        return true
    }

    fun updateMetadata(
        title: String,
        displayWidth: Int,
        displayHeight: Int,
        agentControlled: Boolean,
    ) {
        val ratioChanged = this.displayWidth != displayWidth || this.displayHeight != displayHeight
        this.displayTitle = title.ifBlank { "虚拟屏" }
        this.displayWidth = displayWidth.coerceAtLeast(1)
        this.displayHeight = displayHeight.coerceAtLeast(1)
        this.agentControlled = agentControlled
        if (!attached) return
        applyThemeAndContent()
        if (ratioChanged && form == FloatingDisplayForm.EXPANDED) {
            relayoutForCurrentForm(animate = false)
        }
    }

    fun updateTheme(dark: Boolean) {
        if (darkTheme == dark) return
        darkTheme = dark
        if (attached) applyThemeAndContent()
    }

    fun onConfigurationChanged() {
        if (!attached) return
        relayoutForCurrentForm(animate = false)
    }

    fun dismiss() {
        snapAnimator?.cancel()
        snapAnimator = null
        val wasAttached = attached
        attached = false
        onSurfaceUnavailable()
        releaseTextureSurface()
        val view = rootContainer
        rootContainer = null
        params = null
        textureView = null
        expandedPanel = null
        minimizedPill = null
        dockedTab = null
        if (wasAttached && view != null) {
            runCatching { windowManager.removeViewImmediate(view) }
        }
    }

    private fun dp(value: Float): Int = (value * density).roundToInt()

    private fun safeInsetsAndScreen(): Pair<Pair<Int, Int>, Rect> {
        return if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.R) {
            val metrics = windowManager.currentWindowMetrics
            val bounds = metrics.bounds
            val insets = metrics.windowInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            (bounds.width() to bounds.height()) to Rect(insets.left, insets.top, insets.right, insets.bottom)
        } else {
            val dm = DisplayMetrics()
            @Suppress("DEPRECATION")
            windowManager.defaultDisplay.getRealMetrics(dm)
            (dm.widthPixels to dm.heightPixels) to Rect(0, dp(28f), 0, dp(24f))
        }
    }

    private fun chromeHeightPx(): Int = dp(HEADER_HEIGHT_DP + FOOTER_HEIGHT_DP)

    private fun computeExpandedBounds(): FloatingWindowBounds {
        val (screen, insets) = safeInsetsAndScreen()
        val desiredW = customViewportWidthPx ?: dp(sizePreset.widthDp.toFloat())
        return VirtualDisplayPreviewPolicy.resolveFloatingBounds(
            screenWidth = screen.first,
            screenHeight = screen.second,
            safeLeft = insets.left,
            safeTop = insets.top,
            safeRight = insets.right,
            safeBottom = insets.bottom,
            desiredViewportWidth = desiredW,
            minViewportWidth = dp(MIN_VIEWPORT_WIDTH_DP),
            chromeHeight = chromeHeightPx(),
            displayWidth = displayWidth,
            displayHeight = displayHeight,
            currentX = lastExpandedX,
            currentY = lastExpandedY,
            margin = dp(10f),
        )
    }

    private fun buildRootView(): FrameLayout {
        val root = FrameLayout(context).apply {
            clipToOutline = true
            elevation = dp(12f).toFloat()
            outlineProvider = object : ViewOutlineProvider() {
                override fun getOutline(view: View, outline: Outline) {
                    val radius = when (form) {
                        FloatingDisplayForm.EXPANDED -> dp(16f).toFloat()
                        FloatingDisplayForm.MINIMIZED -> dp(20f).toFloat()
                        FloatingDisplayForm.DOCKED -> dp(12f).toFloat()
                    }
                    outline.setRoundRect(0, 0, view.width, view.height, radius)
                }
            }
        }

        // 1. 展开实时预览面板
        val panel = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            )
        }

        val header = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(10f), 0, dp(4f), 0)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(HEADER_HEIGHT_DP),
            )
        }
        val dot = FloatingStatusDotView(context).apply {
            layoutParams = LinearLayout.LayoutParams(dp(14f), dp(14f))
        }
        val title = TextView(context).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 12.5f)
            typeface = QiaoyueOverlayTypography.serifSemibold()
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(6f)
                marginEnd = dp(4f)
            }
        }
        val toWorkbench = buildHeaderButton(FloatingDisplayIconKind.RETURN_WORKBENCH, "回到工作台") {
            onReturnToWorkbench()
        }
        val minimize = buildHeaderButton(FloatingDisplayIconKind.MINIMIZE, "收起为结扣") {
            switchForm(FloatingDisplayForm.MINIMIZED)
        }
        val close = buildHeaderButton(FloatingDisplayIconKind.CLOSE, "关闭悬浮窗") {
            onCloseRequested()
        }
        header.addView(dot)
        header.addView(title)
        header.addView(toWorkbench)
        header.addView(minimize)
        header.addView(close)
        attachDragTouch(header, allowEdgeDock = true)

        val hDiv = View(context).apply {
            layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(1f).coerceAtLeast(1))
        }

        val vpFrame = FrameLayout(context).apply {
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                0,
                1f,
            )
            setBackgroundColor(Color.BLACK)
        }
        val tv = TextureView(context).apply {
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            )
            isOpaque = true
            surfaceTextureListener = object : TextureView.SurfaceTextureListener {
                override fun onSurfaceTextureAvailable(st: SurfaceTexture, width: Int, height: Int) {
                    st.setDefaultBufferSize(displayWidth, displayHeight)
                    releaseTextureSurface()
                    val surface = Surface(st)
                    previewSurface = surface
                    if (attached && form == FloatingDisplayForm.EXPANDED) {
                        onSurfaceAvailable(surface)
                    }
                }

                override fun onSurfaceTextureSizeChanged(st: SurfaceTexture, width: Int, height: Int) {
                    // 仅由 GPU 纹理双线性缩放，不重建 Surface 或改变虚拟屏分辨率。
                }

                override fun onSurfaceTextureDestroyed(st: SurfaceTexture): Boolean {
                    onSurfaceUnavailable()
                    releaseTextureSurface()
                    return true
                }

                override fun onSurfaceTextureUpdated(st: SurfaceTexture) {
                    // 零拷贝硬件直推，逐帧回调不执行任何 Java/Kotlin 逻辑。
                }
            }
            setOnTouchListener { view, event ->
                if (agentControlled) {
                    return@setOnTouchListener true
                }
                val action = event.actionMasked
                if (action == MotionEvent.ACTION_DOWN ||
                    action == MotionEvent.ACTION_MOVE ||
                    action == MotionEvent.ACTION_UP ||
                    action == MotionEvent.ACTION_CANCEL
                ) {
                    val now = SystemClock.uptimeMillis()
                    if (moveThrottle.shouldDispatch(action, now)) {
                        val mapped = VirtualDisplayPreviewPolicy.mapViewportToDisplay(
                            localX = event.x,
                            localY = event.y,
                            viewWidth = view.width.toFloat(),
                            viewHeight = view.height.toFloat(),
                            displayWidth = displayWidth,
                            displayHeight = displayHeight,
                        )
                        onTouch(action, mapped.x, mapped.y)
                    }
                    true
                } else {
                    false
                }
            }
        }
        val maskLabel = TextView(context).apply {
            text = "相月操作中"
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 11f)
            setPadding(dp(8f), dp(3f), dp(8f), dp(3f))
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.WRAP_CONTENT,
                FrameLayout.LayoutParams.WRAP_CONTENT,
                Gravity.BOTTOM or Gravity.CENTER_HORIZONTAL,
            ).apply {
                bottomMargin = dp(8f)
            }
        }
        vpFrame.addView(tv)
        vpFrame.addView(maskLabel)

        val fDiv = View(context).apply {
            layoutParams = LinearLayout.LayoutParams(LinearLayout.LayoutParams.MATCH_PARENT, dp(1f).coerceAtLeast(1))
        }

        val footer = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6f), 0, dp(2f), 0)
            layoutParams = LinearLayout.LayoutParams(
                LinearLayout.LayoutParams.MATCH_PARENT,
                dp(FOOTER_HEIGHT_DP),
            )
        }
        val back = buildFooterButton(FloatingDisplayIconKind.BACK, "返回") {
            if (!agentControlled) onKey("back")
        }
        val home = buildFooterButton(FloatingDisplayIconKind.HOME, "主页") {
            if (!agentControlled) onKey("home")
        }
        val preset = buildFooterButton(FloatingDisplayIconKind.RESIZE_PRESET, "切换窗口尺寸") {
            cycleSizePreset()
        }
        val spacer = View(context).apply {
            layoutParams = LinearLayout.LayoutParams(0, 1, 1f)
        }
        val grip = FloatingDisplayIconView(context, FloatingDisplayIconKind.CORNER_GRIP, Color.GRAY).apply {
            contentDescription = "拖动调整窗口大小"
            layoutParams = LinearLayout.LayoutParams(dp(28f), dp(28f))
        }
        attachResizeTouch(grip)
        footer.addView(back)
        footer.addView(home)
        footer.addView(preset)
        footer.addView(spacer)
        footer.addView(grip)

        panel.addView(header)
        panel.addView(hDiv)
        panel.addView(vpFrame)
        panel.addView(fDiv)
        panel.addView(footer)

        // 2. 结扣收起态（高 40dp，0 帧推流能耗）
        val pill = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(12f), 0, dp(10f), 0)
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            )
        }
        val minDot = FloatingStatusDotView(context).apply {
            layoutParams = LinearLayout.LayoutParams(dp(14f), dp(14f))
        }
        val minLabel = TextView(context).apply {
            setTextSize(TypedValue.COMPLEX_UNIT_SP, 13f)
            typeface = QiaoyueOverlayTypography.serifSemibold()
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            layoutParams = LinearLayout.LayoutParams(0, LinearLayout.LayoutParams.WRAP_CONTENT, 1f).apply {
                marginStart = dp(6f)
                marginEnd = dp(4f)
            }
        }
        val minExpand = FloatingDisplayIconView(context, FloatingDisplayIconKind.EXPAND, Color.BLACK).apply {
            layoutParams = LinearLayout.LayoutParams(dp(20f), dp(20f))
        }
        pill.addView(minDot)
        pill.addView(minLabel)
        pill.addView(minExpand)
        attachDragTouch(pill, allowEdgeDock = true, onTap = { switchForm(FloatingDisplayForm.EXPANDED) })

        // 3. 贴边小签态（28×64dp，0 帧推流能耗）
        val dock = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            visibility = View.GONE
            layoutParams = FrameLayout.LayoutParams(
                FrameLayout.LayoutParams.MATCH_PARENT,
                FrameLayout.LayoutParams.MATCH_PARENT,
            )
        }
        val dDot = FloatingStatusDotView(context).apply {
            layoutParams = LinearLayout.LayoutParams(dp(12f), dp(12f)).apply {
                bottomMargin = dp(6f)
            }
        }
        val dHandle = View(context).apply {
            layoutParams = LinearLayout.LayoutParams(dp(3f), dp(22f))
        }
        dock.addView(dDot)
        dock.addView(dHandle)
        attachDragTouch(dock, allowEdgeDock = false, onTap = { switchForm(FloatingDisplayForm.EXPANDED) })

        root.addView(panel)
        root.addView(pill)
        root.addView(dock)

        expandedPanel = panel
        headerBar = header
        headerDot = dot
        headerTitle = title
        returnBtn = toWorkbench
        minimizeBtn = minimize
        closeBtn = close
        headerDivider = hDiv
        viewportFrame = vpFrame
        textureView = tv
        agentMaskLabel = maskLabel
        footerDivider = fDiv
        footerBar = footer
        backBtn = back
        homeBtn = home
        resizePresetBtn = preset
        cornerGrip = grip
        minimizedPill = pill
        minimizedDot = minDot
        minimizedLabel = minLabel
        minimizedExpandIcon = minExpand
        dockedTab = dock
        dockedDot = dDot
        dockedHandle = dHandle

        return root
    }

    private fun buildHeaderButton(
        kind: FloatingDisplayIconKind,
        desc: String,
        onClick: () -> Unit,
    ): FloatingDisplayIconView = FloatingDisplayIconView(context, kind, Color.BLACK).apply {
        contentDescription = desc
        layoutParams = LinearLayout.LayoutParams(dp(30f), dp(30f))
        setOnClickListener { onClick() }
    }

    private fun buildFooterButton(
        kind: FloatingDisplayIconKind,
        desc: String,
        onClick: () -> Unit,
    ): FloatingDisplayIconView = FloatingDisplayIconView(context, kind, Color.BLACK).apply {
        contentDescription = desc
        layoutParams = LinearLayout.LayoutParams(dp(32f), dp(30f)).apply {
            marginEnd = dp(2f)
        }
        setOnClickListener { onClick() }
    }

    private fun applyThemeAndContent() {
        val p = QiaoyueOverlayPalette.of(darkTheme)
        val animEnabled = QiaoyueOverlayDrawables.animatorsEnabled(context)
        val dotColor = if (agentControlled) p.accent else p.ready
        val haloColor = if (agentControlled) p.haloAlpha else Color.TRANSPARENT

        val radius = when (form) {
            FloatingDisplayForm.EXPANDED -> dp(16f).toFloat()
            FloatingDisplayForm.MINIMIZED -> dp(20f).toFloat()
            FloatingDisplayForm.DOCKED -> dp(12f).toFloat()
        }
        rootContainer?.background = QiaoyueOverlayDrawables.rounded(
            fillColor = p.surface,
            radiusPx = radius,
            strokeWidthPx = dp(1f).coerceAtLeast(1),
            strokeColor = p.line,
        )
        rootContainer?.invalidateOutline()

        headerTitle?.text = displayTitle
        headerTitle?.setTextColor(p.ink)
        headerDot?.configure(dotColor, haloColor, breathe = agentControlled, animationsEnabled = animEnabled)
        headerDivider?.setBackgroundColor(p.line)
        footerDivider?.setBackgroundColor(p.line)

        val btnRipple = { v: View? ->
            v?.background = QiaoyueOverlayDrawables.pressableRounded(
                fillColor = Color.TRANSPARENT,
                rippleColor = p.pressOverlay,
                radiusPx = dp(8f).toFloat(),
            )
        }
        listOf(returnBtn, minimizeBtn, closeBtn, backBtn, homeBtn, resizePresetBtn).forEach { btn ->
            btn?.setIconColor(p.ink2)
            btnRipple(btn)
        }
        closeBtn?.setIconColor(p.ink2)
        if (agentControlled) {
            backBtn?.setIconColor(p.disFg)
            homeBtn?.setIconColor(p.disFg)
        }
        cornerGrip?.setIconColor(p.outline)

        agentMaskLabel?.apply {
            visibility = if (agentControlled) View.VISIBLE else View.GONE
            setTextColor(p.accent)
            background = QiaoyueOverlayDrawables.rounded(
                fillColor = p.halo,
                radiusPx = dp(10f).toFloat(),
                strokeWidthPx = dp(1f).coerceAtLeast(1),
                strokeColor = p.accent,
            )
        }

        minimizedLabel?.text = displayTitle
        minimizedLabel?.setTextColor(p.ink)
        minimizedDot?.configure(dotColor, haloColor, breathe = agentControlled, animationsEnabled = animEnabled)
        minimizedExpandIcon?.setIconColor(p.ink2)

        dockedDot?.configure(dotColor, haloColor, breathe = agentControlled, animationsEnabled = animEnabled)
        dockedHandle?.background = GradientDrawable().apply {
            shape = GradientDrawable.RECTANGLE
            cornerRadius = dp(2f).toFloat()
            setColor(p.outline)
        }
    }

    private fun switchForm(target: FloatingDisplayForm) {
        if (form == target) return
        val wasExpanded = form == FloatingDisplayForm.EXPANDED
        form = target
        updateFormVisibility()
        applyThemeAndContent()
        relayoutForCurrentForm(animate = true)
        if (wasExpanded && target != FloatingDisplayForm.EXPANDED) {
            // 折叠/贴边即刻停流，释放 GPU 合成负载。
            onSurfaceUnavailable()
        } else if (!wasExpanded && target == FloatingDisplayForm.EXPANDED) {
            val active = previewSurface?.takeIf { it.isValid }
            if (active != null) {
                onSurfaceAvailable(active)
            } else {
                val st = textureView?.surfaceTexture
                if (st != null && textureView?.isAvailable == true) {
                    st.setDefaultBufferSize(displayWidth, displayHeight)
                    val recreated = Surface(st)
                    previewSurface = recreated
                    onSurfaceAvailable(recreated)
                }
            }
        }
        onFormChanged(target)
    }

    private fun updateFormVisibility() {
        expandedPanel?.visibility = if (form == FloatingDisplayForm.EXPANDED) View.VISIBLE else View.GONE
        minimizedPill?.visibility = if (form == FloatingDisplayForm.MINIMIZED) View.VISIBLE else View.GONE
        dockedTab?.visibility = if (form == FloatingDisplayForm.DOCKED) View.VISIBLE else View.GONE
    }

    private fun applyExpandedViewportSize(viewportW: Int, viewportH: Int) {
        val vp = viewportFrame ?: return
        val lp = vp.layoutParams
        if (lp.width != viewportW || lp.height != viewportH) {
            lp.width = viewportW
            lp.height = viewportH
            vp.layoutParams = lp
        }
    }

    private fun cycleSizePreset() {
        sizePreset = sizePreset.next()
        customViewportWidthPx = null
        relayoutForCurrentForm(animate = true)
    }

    private fun relayoutForCurrentForm(animate: Boolean) {
        val lp = params ?: return
        val root = rootContainer ?: return
        val (screen, insets) = safeInsetsAndScreen()
        val margin = dp(10f)

        val targetX: Int
        val targetY: Int
        val targetW: Int
        val targetH: Int

        when (form) {
            FloatingDisplayForm.EXPANDED -> {
                val b = computeExpandedBounds()
                targetX = b.x
                targetY = b.y
                targetW = b.width
                targetH = b.height
                lastExpandedX = b.x
                lastExpandedY = b.y
                applyExpandedViewportSize(b.viewportWidth, b.viewportHeight)
            }
            FloatingDisplayForm.MINIMIZED -> {
                targetW = dp(168f).coerceAtMost(screen.first - insets.left - insets.right - margin * 2)
                targetH = dp(40f)
                val minX = insets.left + margin
                val maxX = (screen.first - insets.right - margin - targetW).coerceAtLeast(minX)
                val minY = insets.top + margin
                val maxY = (screen.second - insets.bottom - margin - targetH).coerceAtLeast(minY)
                targetX = lp.x.coerceIn(minX, maxX)
                targetY = lp.y.coerceIn(minY, maxY)
            }
            FloatingDisplayForm.DOCKED -> {
                targetW = dp(28f)
                targetH = dp(64f)
                val minY = insets.top + dp(40f)
                val maxY = (screen.second - insets.bottom - dp(40f) - targetH).coerceAtLeast(minY)
                targetX = if (dockSide < 0) insets.left else (screen.first - insets.right - targetW)
                targetY = lp.y.coerceIn(minY, maxY)
            }
        }

        snapAnimator?.cancel()
        if (!animate || !QiaoyueOverlayDrawables.animatorsEnabled(context)) {
            lp.x = targetX
            lp.y = targetY
            lp.width = targetW
            lp.height = targetH
            runCatching { windowManager.updateViewLayout(root, lp) }
            return
        }

        val startX = lp.x
        val startY = lp.y
        val startW = lp.width
        val startH = lp.height
        snapAnimator = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = OverlaySpring.STANDARD_EXPAND.durationMs
            interpolator = OverlaySpring.STANDARD_EXPAND
            addUpdateListener { anim ->
                if (!attached) return@addUpdateListener
                val f = anim.animatedValue as Float
                lp.x = (startX + (targetX - startX) * f).roundToInt()
                lp.y = (startY + (targetY - startY) * f).roundToInt()
                lp.width = (startW + (targetW - startW) * f).roundToInt().coerceAtLeast(dp(28f))
                lp.height = (startH + (targetH - startH) * f).roundToInt().coerceAtLeast(dp(40f))
                runCatching { windowManager.updateViewLayout(root, lp) }
            }
            start()
        }
    }

    private fun attachDragTouch(
        handleView: View,
        allowEdgeDock: Boolean,
        onTap: (() -> Unit)? = null,
    ) {
        var startRawX = 0f
        var startRawY = 0f
        var startWinX = 0
        var startWinY = 0
        var dragging = false

        handleView.setOnTouchListener { _, event ->
            val lp = params ?: return@setOnTouchListener false
            val root = rootContainer ?: return@setOnTouchListener false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    snapAnimator?.cancel()
                    startRawX = event.rawX
                    startRawY = event.rawY
                    startWinX = lp.x
                    startWinY = lp.y
                    dragging = false
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - startRawX
                    val dy = event.rawY - startRawY
                    if (!dragging && hypot(dx.toDouble(), dy.toDouble()) >= touchSlop) {
                        dragging = true
                    }
                    if (dragging) {
                        lp.x = (startWinX + dx).roundToInt()
                        lp.y = (startWinY + dy).roundToInt()
                        runCatching { windowManager.updateViewLayout(root, lp) }
                    }
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    if (!dragging) {
                        onTap?.invoke()
                        return@setOnTouchListener true
                    }
                    if (form == FloatingDisplayForm.EXPANDED) {
                        lastExpandedX = lp.x
                        lastExpandedY = lp.y
                    }
                    val (screen, _) = safeInsetsAndScreen()
                    val edgeSide = if (allowEdgeDock) {
                        VirtualDisplayPreviewPolicy.resolveEdgeDockSide(
                            windowX = lp.x,
                            windowWidth = lp.width,
                            screenWidth = screen.first,
                            edgeThresholdPx = dp(36f),
                        )
                    } else null
                    if (edgeSide != null) {
                        dockSide = edgeSide
                        switchForm(FloatingDisplayForm.DOCKED)
                    } else {
                        relayoutForCurrentForm(animate = true)
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun attachResizeTouch(gripView: View) {
        var startRawX = 0f
        var startWidth = 0
        gripView.setOnTouchListener { _, event ->
            val lp = params ?: return@setOnTouchListener false
            val root = rootContainer ?: return@setOnTouchListener false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    snapAnimator?.cancel()
                    startRawX = event.rawX
                    startWidth = lp.width
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = (event.rawX - startRawX).roundToInt()
                    val (screen, insets) = safeInsetsAndScreen()
                    val b = VirtualDisplayPreviewPolicy.resolveFloatingBounds(
                        screenWidth = screen.first,
                        screenHeight = screen.second,
                        safeLeft = insets.left,
                        safeTop = insets.top,
                        safeRight = insets.right,
                        safeBottom = insets.bottom,
                        desiredViewportWidth = startWidth + dx,
                        minViewportWidth = dp(MIN_VIEWPORT_WIDTH_DP),
                        chromeHeight = chromeHeightPx(),
                        displayWidth = displayWidth,
                        displayHeight = displayHeight,
                        currentX = lp.x,
                        currentY = lp.y,
                        margin = dp(10f),
                    )
                    if (abs(b.width - lp.width) >= 2) {
                        customViewportWidthPx = b.viewportWidth
                        lp.width = b.width
                        lp.height = b.height
                        lp.x = b.x
                        lp.y = b.y
                        lastExpandedX = b.x
                        lastExpandedY = b.y
                        applyExpandedViewportSize(b.viewportWidth, b.viewportHeight)
                        runCatching { windowManager.updateViewLayout(root, lp) }
                    }
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> true
                else -> false
            }
        }
    }

    private fun releaseTextureSurface() {
        val stale = previewSurface
        previewSurface = null
        runCatching { stale?.release() }
    }

    companion object {
        private const val HEADER_HEIGHT_DP = 36f
        private const val FOOTER_HEIGHT_DP = 34f
        private const val MIN_VIEWPORT_WIDTH_DP = 156f
    }
}
