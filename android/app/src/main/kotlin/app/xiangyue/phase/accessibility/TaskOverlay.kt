package app.xiangyue.phase.accessibility

import android.animation.Animator
import android.animation.AnimatorListenerAdapter
import android.animation.ValueAnimator
import android.content.Context
import android.content.res.Configuration
import android.graphics.Bitmap
import android.graphics.PixelFormat
import android.graphics.Rect
import android.os.Build
import android.os.Handler
import android.os.Looper
import android.os.SystemClock
import android.util.DisplayMetrics
import android.view.Gravity
import android.view.MotionEvent
import android.view.View
import android.view.ViewConfiguration
import android.view.WindowInsets
import android.view.WindowInsetsAnimation
import android.view.WindowManager
import android.view.inputmethod.InputMethodManager
import app.xiangyue.phase.bridge.*
import kotlinx.coroutines.CompletableDeferred
import kotlinx.coroutines.suspendCancellableCoroutine
import kotlin.coroutines.resume
import kotlin.math.abs
import kotlin.math.hypot
import kotlin.math.roundToInt

/**
 * 巧月主屏悬浮窗主控制器（替换旧版蓝色玻璃底栏）：
 * - 三种形态：展开线卡（320dp 小窗，正文区封顶滚动）、收起结扣（高 44dp 最宽 240dp）、贴边半隐小签（28×64dp）；
 * - 线卡正文按聊天页编排呈现：针脚汇总、当前阶段、查阅聚合与最终回答，点按针脚行展开历史阶段；
 * - 四档物理弹簧：展开/收起 340ms、拖动吸附 420ms、避让换边 300ms；
 * - 独立覆层协作：落点提示层（不可触摸）+ 截图观察收卷/取景框层（不可触摸）；
 * - 输入让行 & 拖动让行：用户打字或拖动时挂起排队中的屏幕动作。
 */
class TaskOverlay(
    private val context: Context,
    private val windowType: Int = WindowManager.LayoutParams.TYPE_ACCESSIBILITY_OVERLAY,
) {
    private val manager = context.getSystemService(WindowManager::class.java)
    private val keyboard = context.getSystemService(InputMethodManager::class.java)
    private val handler = Handler(Looper.getMainLooper())
    private val touchSlop = ViewConfiguration.get(context).scaledTouchSlop
    private val layoutEngine = OverlayLayoutEngine()
    val indicators = TouchIndicatorOverlay(context, windowType)
    val captureEffect = CaptureObservationOverlay(context, windowType)

    private var rootView: OverlayCardView? = null
    private var params: WindowManager.LayoutParams? = null
    private var motion: ValueAnimator? = null
    private var targetFrame: TaskPanelFrame? = null
    private var run: String? = null
    private var finished = false
    private var submitting = false
    private var snapshot: TaskPanelSnapshot? = null
    private var confirmation: ExecutionConfirmation? = null
    private var lastConfirmationId: String? = null
    private var continuing = false
    private var darkOverride: Boolean? = null
    private var fallbackAppName: String? = null
    private var fallbackPackageName: String? = null
    private var latestThumbnail: Bitmap? = null
    private val seenRowIds = mutableSetOf<String>()

    /** 针脚行是否展开历史阶段：属于本轮的界面状态，新一轮开始时复位。 */
    private var processExpanded = false
    private var finishedAtMs: Long? = null

    private var draft = ""
    private var selectionStart = 0
    private var selectionEnd = 0
    private var inputError: String? = null
    private var editing: CompletableDeferred<Unit>? = null
    private var dragging: CompletableDeferred<Unit>? = null
    private var imeBottom = 0
    private var imeVisible = false
    private var detaching = false
    private var returningFromCapture = false
    private var captureHoldUntilMs = 0L
    private var captureHoldClearRunnable: Runnable? = null
    private var ticker: Runnable? = null

    private var decide: (ConfirmationDecision) -> Unit = {}
    private var stop: () -> Unit = {}
    private var resume: (String) -> Unit = {}
    private var send: (String) -> Unit = {}
    private var open: () -> Unit = {}
    private var close: () -> Unit = {}

    val dark: Boolean
        get() = darkOverride ?: (context.resources.configuration.uiMode and
            Configuration.UI_MODE_NIGHT_MASK == Configuration.UI_MODE_NIGHT_YES)

    /** 用户正在输入或拖动悬浮窗时，排队的屏幕动作等待交互空闲后再派发。 */
    suspend fun awaitInputIdle() {
        while (true) {
            val activeEdit = editing
            if (activeEdit != null) {
                activeEdit.await()
                continue
            }
            val activeDrag = dragging
            if (activeDrag != null) {
                activeDrag.await()
                continue
            }
            break
        }
    }

    /** 截图派发前同一帧立即移除线卡、落点层与旧取景框，不做淡出避免残影入镜。 */
    fun hideForCapture() {
        cancelCaptureHoldTimer()
        captureHoldUntilMs = 0L
        indicators.hideImmediate()
        captureEffect.hideImmediate()
        hideInternal(keepVisualEffects = false)
    }

    /** 截屏完成：保存轻量缩略图，立刻播放「收卷」扫线与取景框回弹，并保留宽限期避免被瞬态刷新打断。 */
    fun onCaptureCompleted(thumbnail: Bitmap?) {
        if (thumbnail != null && thumbnail !== latestThumbnail) {
            latestThumbnail?.recycle()
            latestThumbnail = thumbnail
        }
        returningFromCapture = true
        captureHoldUntilMs = SystemClock.uptimeMillis() + CAPTURE_OBSERVE_GRACE_MS
        captureEffect.playShutterAndHold(dark)
        cancelCaptureHoldTimer()
        val clearTask = Runnable {
            captureHoldClearRunnable = null
            if (rootView != null && buildModel().scene != OverlayScene.OBSERVING && captureEffect.isHoldingFrame) {
                captureEffect.fadeOutAndClear()
            }
        }
        captureHoldClearRunnable = clearTask
        handler.postDelayed(clearTask, CAPTURE_OBSERVE_GRACE_MS + 60L)
    }

    /** PNG 异步编码完成后就地刷新缩略图，不重新隐身或重放快门扫线。 */
    fun updateLatestThumbnail(thumbnail: Bitmap?) {
        if (thumbnail == null || thumbnail === latestThumbnail) return
        latestThumbnail?.recycle()
        latestThumbnail = thumbnail
        if (rootView != null) {
            render(animate = false)
        }
    }

    private fun cancelCaptureHoldTimer() {
        captureHoldClearRunnable?.let(handler::removeCallbacks)
        captureHoldClearRunnable = null
    }

    /** 下一步落点落在悬浮窗范围内时，以标准弹簧 300ms 移到另一半屏（或收成结扣）后再派发。 */
    suspend fun avoidTargets(targetRegions: List<OverlayRect>) {
        val current = currentFrame() ?: return
        val mode = layoutEngine.activeMode
        val area = safeArea()
        val (pillW, pillH) = measurePillSize()
        val result = layoutEngine.resolveAvoidance(
            currentFrame = current,
            currentMode = mode,
            targetRegions = targetRegions,
            screenWidthPx = screenWidth(),
            safeArea = area,
            pillWidth = pillW,
            pillHeight = pillH,
            edgeMarginPx = dp(8),
            bufferPx = dp(12),
        )
        if (!result.moved) return
        if (result.targetMode != mode) {
            render(animate = false, skipPlace = true)
        }
        animateWindowToAwait(result.targetFrame, OverlaySpring.STANDARD_AVOID, OverlaySpring.AVOID_DURATION_MS)
    }

    /** 常规隐藏（切回相月、锁屏、配置变化或销毁时立即移除）。 */
    fun hide() {
        returningFromCapture = false
        cancelCaptureHoldTimer()
        captureHoldUntilMs = 0L
        indicators.hideImmediate()
        captureEffect.hideImmediate()
        hideInternal(keepVisualEffects = false)
    }

    private fun hideInternal(keepVisualEffects: Boolean) {
        detaching = true
        rootView?.composerInput?.let {
            draft = it.text?.toString().orEmpty()
            selectionStart = it.selectionStart.coerceAtLeast(0)
            selectionEnd = it.selectionEnd.coerceAtLeast(0)
        }
        finishEditing()
        finishDragging()
        stopTicker()
        motion?.cancel(); motion = null; targetFrame = null
        rootView?.let { v ->
            try {
                manager.removeViewImmediate(v)
            } catch (_: IllegalArgumentException) {
            } catch (_: Exception) {
                try { manager.removeView(v) } catch (_: Exception) {}
            }
        }
        rootView = null; params = null
        imeBottom = 0; imeVisible = false
        if (!keepVisualEffects) {
            decide = {}; stop = {}; resume = {}; send = {}; open = {}; close = {}
        }
        detaching = false
    }

    fun show(
        runId: String,
        value: TaskPanelSnapshot?,
        pending: ExecutionConfirmation?,
        finished: Boolean,
        isContinuing: Boolean,
        isSubmitting: Boolean,
        fallbackAppName: String? = null,
        fallbackPackageName: String? = null,
        finishedAt: Long? = null,
        decide: (ConfirmationDecision) -> Unit,
        stop: () -> Unit,
        resume: (String) -> Unit,
        send: (String) -> Unit,
        open: () -> Unit,
        close: () -> Unit,
    ) {
        val wasDark = dark
        if (run != runId) {
            hide()
            run = runId
            lastConfirmationId = null
            latestThumbnail?.recycle(); latestThumbnail = null
            seenRowIds.clear()
            processExpanded = false
            layoutEngine.reset()
            if (!isSubmitting) {
                draft = ""; selectionStart = 0; selectionEnd = 0; inputError = null; darkOverride = null
            }
        }
        if (value != null && value.darkTheme != null) darkOverride = value.darkTheme
        if (rootView != null && wasDark != dark) {
            hideInternal(keepVisualEffects = true)
        }

        snapshot = value
        confirmation = pending
        continuing = isContinuing
        this.finished = finished
        submitting = isSubmitting
        this.fallbackAppName = fallbackAppName
        this.fallbackPackageName = fallbackPackageName
        finishedAtMs = if (finished) finishedAt else null
        this.decide = decide; this.stop = stop; this.resume = resume
        this.send = send; this.open = open; this.close = close

        val confirmChanged = pending?.toolCallId != lastConfirmationId
        lastConfirmationId = pending?.toolCallId

        val model = buildModel()
        val prevMode = layoutEngine.activeMode
        val nextMode = layoutEngine.syncModeForScene(model.requiresAutoExpand)
        val modeChanged = prevMode != nextMode

        // 退出看图观察态时平滑淡出四角取景框（截屏后宽限期内不误杀，等待 Dart 同步 observingCapture）
        if (model.scene == OverlayScene.OBSERVING) {
            captureEffect.cancelPendingFade()
        } else if (captureEffect.isHoldingFrame &&
            (model.ended || SystemClock.uptimeMillis() >= captureHoldUntilMs)
        ) {
            captureEffect.fadeOutAndClear()
        }

        // 等你确认时同步屏幕目标虚线框；退出确认态时仅清理确认框，不误杀点击/滑动示踪
        if (model.scene == OverlayScene.CONFIRM && pending != null) {
            showConfirmIndicator(pending)
        } else if (confirmChanged) {
            indicators.clearConfirmTarget()
        }

        if (rootView == null) {
            attach(model, confirmChanged)
        } else {
            render(
                animate = true,
                precomputedModel = model,
                confirmChanged = confirmChanged,
                spring = if (modeChanged) OverlaySpring.STANDARD_EXPAND else OverlaySpring.STANDARD_AVOID,
                durationMs = if (modeChanged) OverlaySpring.EXPAND_DURATION_MS else OverlaySpring.AVOID_DURATION_MS,
            )
        }

        syncTicker(model)
    }

    fun inputFinished(text: String, error: String?) {
        submitting = false
        inputError = error
        if (error == null && draft == text) {
            draft = ""; selectionStart = 0; selectionEnd = 0
            rootView?.setDraftText("")
        }
        render(animate = true)
    }

    fun dismiss() {
        hide()
        run = null; snapshot = null; confirmation = null; lastConfirmationId = null
        latestThumbnail?.recycle(); latestThumbnail = null
        seenRowIds.clear()
        processExpanded = false; finishedAtMs = null
        draft = ""; selectionStart = 0; selectionEnd = 0; inputError = null; darkOverride = null
        layoutEngine.reset()
    }

    private fun attach(model: OverlayCardModel, confirmChanged: Boolean) {
        val card = OverlayCardView(context, object : OverlayCardView.Callbacks {
            override fun onOpenApp() { finishEditing(); open() }
            override fun onCollapse() { switchModeByUser(OverlayMode.PILL) }
            override fun onExpand() { switchModeByUser(OverlayMode.CARD) }
            override fun onClose() { finishEditing(); close() }
            override fun onStop() { finishEditing(); stop() }
            override fun onApprove(forRun: Boolean) {
                finishEditing()
                decide(if (forRun) ConfirmationDecision.APPROVE_FOR_RUN else ConfirmationDecision.APPROVE)
            }
            override fun onReject() { finishEditing(); decide(ConfirmationDecision.REJECT) }
            override fun onResume() {
                snapshot?.waitingToolCallId?.let { callId ->
                    if (!continuing) { finishEditing(); resume(callId) }
                }
            }
            override fun onSubmitDraft(text: String) { submit(text) }
            override fun onDraftChanged(text: String) {
                draft = text; inputError = null
                render(animate = false)
            }
            override fun onEditStart() { startEditing() }
            override fun onEditFinish() { finishEditing() }
            override fun onOutsideTouch() { finishEditing() }
            override fun onToggleProcess() { toggleProcess() }
        })
        card.setDraftText(draft, selectionStart, selectionEnd)
        installDragBehavior(card.dragHandleArea, allowTapExpand = false)
        installDragBehavior(card.pillContainer, allowTapExpand = true)
        installDragBehavior(card.edgeTabContainer, allowTapExpand = true)
        rootView = card

        params = WindowManager.LayoutParams(
            dp(320), dp(180), windowType,
            WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE or
                WindowManager.LayoutParams.FLAG_NOT_TOUCH_MODAL or
                WindowManager.LayoutParams.FLAG_WATCH_OUTSIDE_TOUCH or
                WindowManager.LayoutParams.FLAG_LAYOUT_IN_SCREEN or
                WindowManager.LayoutParams.FLAG_LAYOUT_NO_LIMITS,
            PixelFormat.TRANSLUCENT,
        ).apply {
            gravity = Gravity.TOP or Gravity.START
            softInputMode = if (Build.VERSION.SDK_INT >= 30) {
                WindowManager.LayoutParams.SOFT_INPUT_ADJUST_NOTHING
            } else {
                WindowManager.LayoutParams.SOFT_INPUT_ADJUST_RESIZE
            }
            if (Build.VERSION.SDK_INT >= 30) setFitInsetsTypes(0)
        }

        if (Build.VERSION.SDK_INT >= 30) {
            card.setOnApplyWindowInsetsListener { _, insets -> updateInsets(insets); insets }
            card.setWindowInsetsAnimationCallback(object : WindowInsetsAnimation.Callback(DISPATCH_MODE_CONTINUE_ON_SUBTREE) {
                override fun onProgress(insets: WindowInsets, runningAnimations: MutableList<WindowInsetsAnimation>): WindowInsets {
                    updateInsets(insets)
                    return insets
                }
            })
        } else {
            card.viewTreeObserver.addOnGlobalLayoutListener {
                if (rootView !== card) return@addOnGlobalLayoutListener
                val visibleFrame = Rect().also(card::getWindowVisibleDisplayFrame)
                val metrics = DisplayMetrics().also {
                    @Suppress("DEPRECATION")
                    manager.defaultDisplay.getRealMetrics(it)
                }
                val covered = (metrics.heightPixels - visibleFrame.bottom).coerceAtLeast(0)
                updateKeyboardInset(if (covered > dp(120)) covered else 0, covered > dp(120))
            }
        }

        render(animate = false, precomputedModel = model, confirmChanged = confirmChanged)
        manager.addView(card, params)
        card.requestApplyInsets()
        if (returningFromCapture) {
            returningFromCapture = false
            if (QiaoyueOverlayDrawables.animatorsEnabled(context)) {
                val startOffset = dp(8).toFloat()
                card.alpha = 0f
                card.translationY = startOffset
                ValueAnimator.ofFloat(0f, 1f).apply {
                    duration = OverlaySpring.AVOID_DURATION_MS
                    addUpdateListener { anim ->
                        val t = anim.animatedFraction
                        val spring = OverlaySpring.STANDARD_AVOID.evaluate(t)
                        card.translationY = startOffset * (1f - spring)
                        card.alpha = (t * 1.6f).coerceIn(0f, 1f)
                    }
                    addListener(object : AnimatorListenerAdapter() {
                        override fun onAnimationEnd(animation: Animator) {
                            card.translationY = 0f
                            card.alpha = 1f
                        }
                    })
                    start()
                }
            }
        }
    }

    /** 点按针脚行 / 「收起过程」：内联展开或收起历史阶段，线卡高度随之弹簧过渡。 */
    private fun toggleProcess() {
        processExpanded = !processExpanded
        rootView?.setBodyFollowing(!processExpanded)
        render(animate = true, spring = OverlaySpring.STANDARD_EXPAND, durationMs = OverlaySpring.EXPAND_DURATION_MS)
    }

    private fun switchModeByUser(targetMode: OverlayMode) {
        if (targetMode != OverlayMode.CARD) finishEditing()
        val anchor = currentFrame()
        layoutEngine.setUserMode(targetMode)
        val model = buildModel()
        render(
            animate = true,
            precomputedModel = model,
            anchorFrame = anchor,
            spring = OverlaySpring.STANDARD_EXPAND,
            durationMs = OverlaySpring.EXPAND_DURATION_MS,
        )
    }

    private fun render(
        animate: Boolean,
        precomputedModel: OverlayCardModel? = null,
        confirmChanged: Boolean = false,
        anchorFrame: TaskPanelFrame? = null,
        spring: OverlaySpring = OverlaySpring.STANDARD_AVOID,
        durationMs: Long = OverlaySpring.AVOID_DURATION_MS,
        skipPlace: Boolean = false,
    ) {
        val card = rootView ?: return
        val model = precomputedModel ?: buildModel()
        val palette = QiaoyueOverlayPalette.of(dark)
        val reduced = !QiaoyueOverlayDrawables.animatorsEnabled(context)

        card.render(
            model = model,
            mode = layoutEngine.activeMode,
            dockRight = layoutEngine.dockRight,
            palette = palette,
            reducedMotion = reduced,
            draft = draft,
            submitting = submitting,
            continuing = continuing,
            inputError = inputError,
            editing = editing != null,
            latestThumbnail = latestThumbnail,
            confirmChanged = confirmChanged,
            seenRowIds = seenRowIds,
        )
        if (dragging == null && !skipPlace) {
            place(animate = animate, anchorFrame = anchorFrame, spring = spring, durationMs = durationMs)
        }
    }

    private fun place(
        animate: Boolean,
        anchorFrame: TaskPanelFrame? = null,
        spring: OverlaySpring = OverlaySpring.STANDARD_AVOID,
        durationMs: Long = OverlaySpring.AVOID_DURATION_MS,
    ) {
        val card = rootView ?: return
        val area = safeArea()
        val mode = layoutEngine.activeMode
        val (w, h) = measureForMode(card, mode, area)
        val target = if (anchorFrame != null) {
            layoutEngine.placeAnchored(mode, anchorFrame, screenWidth(), area, w, h, dp(8))
        } else {
            layoutEngine.place(mode, screenWidth(), area, w, h, dp(8))
        }
        // 当软键盘弹出且处于编辑态时，确保线卡底部贴在键盘上方可见区域内
        val adjusted = if (imeBottom > 0 && mode == OverlayMode.CARD) {
            val clampedY = target.y.coerceAtMost((area.bottom - target.height).coerceAtLeast(area.top))
            target.copy(y = clampedY)
        } else {
            target
        }
        if (adjusted != targetFrame || !animate) {
            animateWindowTo(adjusted, if (animate) spring else null, if (animate) durationMs else 0L)
        }
    }

    private fun measureForMode(card: OverlayCardView, mode: OverlayMode, area: OverlayRect): Pair<Int, Int> {
        return when (mode) {
            OverlayMode.CARD -> {
                val width = layoutEngine.cardWidth(screenWidth(), area.width, dp(320), dp(32))
                width to card.measureCard(width, area.height).coerceAtLeast(dp(80))
            }
            OverlayMode.PILL -> measurePillSize()
            OverlayMode.EDGE_TAB -> dp(28) to dp(64)
        }
    }

    private fun measurePillSize(): Pair<Int, Int> {
        val card = rootView ?: return dp(160) to dp(44)
        card.pillContainer.measure(
            View.MeasureSpec.makeMeasureSpec(dp(240), View.MeasureSpec.AT_MOST),
            View.MeasureSpec.makeMeasureSpec(dp(44), View.MeasureSpec.EXACTLY),
        )
        return card.pillContainer.measuredWidth.coerceIn(dp(84), dp(240)) to dp(44)
    }

    private fun animateWindowTo(
        target: TaskPanelFrame,
        spring: OverlaySpring?,
        durationMs: Long,
        onComplete: (() -> Unit)? = null,
    ) {
        val card = rootView ?: run { onComplete?.invoke(); return }
        val layout = params ?: run { onComplete?.invoke(); return }
        motion?.cancel(); motion = null
        targetFrame = target
        val start = TaskPanelFrame(layout.x, layout.y, layout.width, layout.height)
        val reduced = !QiaoyueOverlayDrawables.animatorsEnabled(context)
        val effectiveDuration = if (reduced || spring == null) 0L else durationMs

        fun applyProgress(p: Float) {
            if (rootView !== card) return
            // 允许物理弹簧微幅超调位移，宽/高夹紧不小于 1px。
            val x = (start.x + (target.x - start.x) * p).roundToInt()
            val y = (start.y + (target.y - start.y) * p).roundToInt()
            val w = (start.width + (target.width - start.width) * p).roundToInt().coerceAtLeast(1)
            val h = (start.height + (target.height - start.height) * p).roundToInt().coerceAtLeast(1)
            layout.x = x; layout.y = y; layout.width = w; layout.height = h
            if (card.isAttachedToWindow) {
                try { manager.updateViewLayout(card, layout) } catch (_: IllegalArgumentException) {}
            }
        }

        if (effectiveDuration <= 0L) {
            applyProgress(1f)
            onComplete?.invoke()
            return
        }
        motion = ValueAnimator.ofFloat(0f, 1f).apply {
            duration = effectiveDuration
            interpolator = spring
            addUpdateListener { applyProgress(it.animatedValue as Float) }
            addListener(object : AnimatorListenerAdapter() {
                private var cancelled = false
                override fun onAnimationCancel(animation: Animator) { cancelled = true }
                override fun onAnimationEnd(animation: Animator) {
                    if (!cancelled) applyProgress(1f)
                    if (motion === animation) motion = null
                    onComplete?.invoke()
                }
            })
            start()
        }
    }

    private suspend fun animateWindowToAwait(
        target: TaskPanelFrame,
        spring: OverlaySpring,
        durationMs: Long,
    ) = suspendCancellableCoroutine<Unit> { cont ->
        animateWindowTo(target, spring, durationMs) {
            if (cont.isActive) cont.resume(Unit)
        }
    }

    private fun installDragBehavior(handle: View, allowTapExpand: Boolean) {
        var downRawX = 0f
        var downRawY = 0f
        var startWinX = 0
        var startWinY = 0
        var moved = false

        handle.setOnTouchListener { _, event ->
            val layout = params ?: return@setOnTouchListener false
            val card = rootView ?: return@setOnTouchListener false
            when (event.actionMasked) {
                MotionEvent.ACTION_DOWN -> {
                    motion?.cancel(); motion = null
                    downRawX = event.rawX
                    downRawY = event.rawY
                    startWinX = layout.x
                    startWinY = layout.y
                    moved = false
                    startDragging()
                    true
                }
                MotionEvent.ACTION_MOVE -> {
                    val dx = event.rawX - downRawX
                    val dy = event.rawY - downRawY
                    if (!moved && hypot(dx.toDouble(), dy.toDouble()) >= touchSlop) {
                        moved = true
                        finishEditing()
                    }
                    if (moved) {
                        val area = safeArea()
                        val minX = if (layoutEngine.activeMode == OverlayMode.CARD) area.left else -layout.width / 2
                        val maxX = if (layoutEngine.activeMode == OverlayMode.CARD) {
                            (area.right - layout.width).coerceAtLeast(area.left)
                        } else {
                            screenWidth() - layout.width / 2
                        }
                        val minY = area.top
                        val maxY = (area.bottom - layout.height).coerceAtLeast(minY)
                        layout.x = (startWinX + dx).roundToInt().coerceIn(minX, maxX)
                        layout.y = (startWinY + dy).roundToInt().coerceIn(minY, maxY)
                        if (card.isAttachedToWindow) {
                            try { manager.updateViewLayout(card, layout) } catch (_: IllegalArgumentException) {}
                        }
                    }
                    true
                }
                MotionEvent.ACTION_UP, MotionEvent.ACTION_CANCEL -> {
                    finishDragging()
                    if (!moved) {
                        if (allowTapExpand && event.actionMasked == MotionEvent.ACTION_UP) {
                            switchModeByUser(OverlayMode.CARD)
                        }
                    } else {
                        val area = safeArea()
                        val prevMode = layoutEngine.activeMode
                        val nextMode = layoutEngine.settleDrag(
                            currentMode = prevMode,
                            dragX = layout.x,
                            dragY = layout.y,
                            width = layout.width,
                            height = layout.height,
                            screenWidthPx = screenWidth(),
                            safeArea = area,
                            edgeThresholdPx = dp(24),
                        )
                        val anchor = if (nextMode != prevMode) currentFrame() else null
                        render(
                            animate = true,
                            anchorFrame = anchor,
                            spring = OverlaySpring.BOUNCE,
                            durationMs = OverlaySpring.SNAP_DOCK_DURATION_MS,
                        )
                    }
                    true
                }
                else -> false
            }
        }
    }

    private fun showConfirmIndicator(pending: ExecutionConfirmation) {
        val bounds = pending.targetBounds?.takeIf { it.size == 4 }?.let {
            OverlayRect(it[0].toInt(), it[1].toInt(), it[2].toInt(), it[3].toInt())
        }
        val point = pending.targetPoint?.takeIf { it.size >= 2 }?.let {
            it[0].toFloat() to it[1].toFloat()
        }
        val label = when (pending.toolName) {
            "click_node" -> "将点击"
            "scroll" -> "将滚动"
            "input_text" -> "将输入"
            "perform_gestures" -> "将操作"
            else -> "将执行"
        }
        indicators.showConfirmTarget(bounds, point, label, dark)
    }

    private fun submit(text: String) {
        if (submitting || text.isBlank()) return
        inputError = null
        send(text)
        finishEditing()
    }

    private fun startEditing() {
        val card = rootView ?: return
        val layout = params ?: return
        val input = card.composerInput
        if (submitting || editing != null || detaching) return
        editing = CompletableDeferred()
        layout.flags = layout.flags and WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE.inv()
        if (card.isAttachedToWindow) {
            try { manager.updateViewLayout(card, layout) } catch (_: IllegalArgumentException) {}
        }
        input.requestFocus()
        input.post {
            if (rootView === card && editing != null) {
                keyboard.showSoftInput(input, InputMethodManager.SHOW_IMPLICIT)
            }
        }
        render(animate = false)
    }

    private fun finishEditing() {
        val pending = editing ?: return
        editing = null
        rootView?.composerInput?.let {
            keyboard.hideSoftInputFromWindow(it.windowToken, 0)
            it.clearFocus()
        }
        params?.let { layout ->
            layout.flags = layout.flags or WindowManager.LayoutParams.FLAG_NOT_FOCUSABLE
            rootView?.takeIf { it.isAttachedToWindow }?.let {
                try { manager.updateViewLayout(it, layout) } catch (_: IllegalArgumentException) {}
            }
        }
        pending.complete(Unit)
        if (!detaching) render(animate = false)
    }

    private fun startDragging() {
        if (dragging == null) dragging = CompletableDeferred()
    }

    private fun finishDragging() {
        val pending = dragging ?: return
        dragging = null
        pending.complete(Unit)
    }

    private fun syncTicker(model: OverlayCardModel) {
        if (!model.active) {
            stopTicker()
            return
        }
        if (ticker != null) return
        ticker = object : Runnable {
            override fun run() {
                if (rootView == null) {
                    ticker = null
                    return
                }
                val latest = buildModel()
                if (!latest.active) {
                    ticker = null
                    return
                }
                render(animate = false, precomputedModel = latest)
                handler.postDelayed(this, 1000L)
            }
        }.also { handler.postDelayed(it, 1000L) }
    }

    private fun stopTicker() {
        ticker?.let(handler::removeCallbacks)
        ticker = null
    }

    private fun buildModel(): OverlayCardModel = OverlayStateModelBuilder.build(
        snapshot = snapshot,
        confirmation = confirmation,
        finished = finished,
        continuing = continuing,
        submitting = submitting,
        nowMs = System.currentTimeMillis(),
        fallbackAppName = fallbackAppName,
        fallbackPackageName = fallbackPackageName,
        processExpanded = processExpanded,
        finishedAtMs = finishedAtMs,
    )

    private fun currentFrame(): TaskPanelFrame? {
        val layout = params ?: return null
        return TaskPanelFrame(layout.x, layout.y, layout.width, layout.height)
    }

    private fun updateInsets(insets: WindowInsets) {
        if (Build.VERSION.SDK_INT < 30) return
        val bottom = insets.getInsets(WindowInsets.Type.ime()).bottom
        val visible = insets.isVisible(WindowInsets.Type.ime())
        updateKeyboardInset(bottom, visible)
    }

    private fun updateKeyboardInset(bottom: Int, visible: Boolean) {
        val dismissed = imeVisible && !visible
        imeVisible = visible
        if (bottom != imeBottom) {
            imeBottom = bottom
            place(animate = false)
        }
        if (dismissed) finishEditing()
    }

    private fun screenWidth(): Int {
        if (Build.VERSION.SDK_INT >= 30) {
            return manager.currentWindowMetrics.bounds.width()
        }
        val metrics = DisplayMetrics().also {
            @Suppress("DEPRECATION")
            manager.defaultDisplay.getRealMetrics(it)
        }
        return metrics.widthPixels
    }

    private fun safeArea(): OverlayRect {
        if (Build.VERSION.SDK_INT >= 30) {
            val metrics = manager.currentWindowMetrics
            val insets = metrics.windowInsets.getInsetsIgnoringVisibility(
                WindowInsets.Type.systemBars() or WindowInsets.Type.displayCutout(),
            )
            val bounds = metrics.bounds
            val left = bounds.left + insets.left
            val top = bounds.top + insets.top + dp(8)
            val right = (bounds.right - insets.right).coerceAtLeast(left + 1)
            val bottom = (bounds.bottom - maxOf(insets.bottom, imeBottom) - dp(8)).coerceAtLeast(top + 1)
            return OverlayRect(left, top, right, bottom)
        }
        val metrics = DisplayMetrics().also {
            @Suppress("DEPRECATION")
            manager.defaultDisplay.getRealMetrics(it)
        }
        val left = 0
        val top = dp(32)
        val right = metrics.widthPixels.coerceAtLeast(1)
        val bottom = (metrics.heightPixels - maxOf(dp(48), imeBottom) - dp(8)).coerceAtLeast(top + 1)
        return OverlayRect(left, top, right, bottom)
    }

    private fun dp(value: Int): Int = (value * context.resources.displayMetrics.density).toInt()

    companion object {
        // 截屏回调到 Dart 下一轮进入 OBSERVING 之间留出宽限期，确保 480ms 扫光与取景框不被瞬态快照打断。
        private const val CAPTURE_OBSERVE_GRACE_MS = 1600L
    }
}
