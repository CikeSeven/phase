package app.xiangyue.phase.accessibility

import android.content.Context
import android.content.res.ColorStateList
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.drawable.GradientDrawable
import android.os.Build
import android.text.Editable
import android.text.InputFilter
import android.text.InputType
import android.text.TextUtils
import android.text.TextWatcher
import android.view.Gravity
import android.view.KeyEvent
import android.view.MotionEvent
import android.view.View
import android.view.inputmethod.EditorInfo
import android.widget.EditText
import android.widget.FrameLayout
import android.widget.ImageButton
import android.widget.ImageView
import android.widget.LinearLayout
import android.widget.TextView

/**
 * 悬浮窗三种形态（展开线卡 / 结扣 / 贴边半隐小签）的纯巧月原生视图装配。
 *
 * 展开线卡按「小窗」组织：顶栏与底部操作（确认 / 交还 / 中断 / 输入）常驻，
 * 中间正文区（任务指令 + 编排条目）封顶高度并可滚动，生成中自动贴底跟随。
 * 所有尺寸、间距、圆角、色彩与字体对照 DESIGN.md，无渐变、毛玻璃或按压缩放。
 */
class OverlayCardView(
    private val context: Context,
    private val callbacks: Callbacks,
) : FrameLayout(context) {

    interface Callbacks {
        fun onOpenApp()
        fun onCollapse()
        fun onExpand()
        fun onClose()
        fun onStop()
        fun onApprove(forRun: Boolean)
        fun onReject()
        fun onResume()
        fun onSubmitDraft(text: String)
        fun onDraftChanged(text: String)
        fun onEditStart()
        fun onEditFinish()
        fun onOutsideTouch()
        fun onToggleProcess()
    }

    private val density = context.resources.displayMetrics.density
    private var palette = QiaoyueOverlayPalette.LIGHT
    private var reducedMotion = false
    private var approveForRun = false
    private var suppressTextWatcher = false
    private var lastChromePalette: QiaoyueOverlayPalette? = null
    private var lastChromeDockRight: Boolean? = null
    private var lastChromeEditing: Boolean? = null

    // 三种形态根容器
    val cardContainer: LinearLayout
    val dragHandleArea: LinearLayout
    val pillContainer: LinearLayout
    val edgeTabContainer: LinearLayout

    // 线卡子视图
    private val dragBar: View
    private val appBadge: TextView
    private val statusBadgeContainer: LinearLayout
    private val statusDot: View
    private val statusBadgeText: TextView
    private val headerMetaText: TextView
    private val openAppButton: ImageButton
    private val collapseButton: ImageButton
    private val closeButton: ImageButton
    private val bodyScroll: OverlayBodyScrollView
    private val taskBubble: TextView
    private val timelineView: OverlayTimelineView
    private var taskBubbleExpanded = false
    private var taskBubblePalette: QiaoyueOverlayPalette? = null
    private var readingMode = false

    // 等你确认区
    private val confirmSection: LinearLayout
    private val confirmSummaryText: TextView
    private val confirmParamsCard: LinearLayout
    private val confirmScopeView: SegmentedScopeView
    private val confirmStopBtn: ImageButton
    private val confirmRejectBtn: TextView
    private val confirmAllowBtn: TextView

    // 等你操作区
    private val handoffSection: LinearLayout
    private val handoffPromptText: TextView
    private val handoffPauseIcon: ImageView
    private val handoffPauseText: TextView
    private val handoffStopBtn: ImageButton
    private val handoffResumeBtn: LinearLayout
    private val handoffResumeIcon: ImageView
    private val handoffResumeText: TextView

    // 已中断错误区
    private val failedSection: LinearLayout
    private val failedBanner: LinearLayout
    private val failedIcon: ImageView
    private val failedTitleText: TextView
    private val failedDetailText: TextView
    private val failedReturnBtn: TextView

    // 底部输入区
    private val composerSection: LinearLayout
    private val composerInputBox: FrameLayout
    val composerInput: OverlayEditText
    private val composerActionBtn: ImageButton
    private val composerErrorText: TextView

    // 结扣子视图
    private val pillRail: ThreadRailView
    private val pillLabelText: ShimmerTextView
    private val pillMetaText: TextView

    // 贴边小签子视图
    private val edgeTabRail: ThreadRailView
    private val edgeTabCountdownText: TextView

    // 读屏 polite 播报隐藏视图
    private val liveAnnouncer: TextView
    private var lastAnnouncement: String? = null

    init {
        clipChildren = false
        clipToPadding = false
        setOnTouchListener { _, event ->
            if (event.actionMasked == MotionEvent.ACTION_OUTSIDE) callbacks.onOutsideTouch()
            false
        }

        liveAnnouncer = TextView(context).apply {
            layoutParams = LayoutParams(1, 1)
            alpha = 0f
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
        }
        addView(liveAnnouncer)

        // ===== 1. 展开线卡（小窗：顶栏常驻 / 正文滚动 / 底部操作常驻）=====
        cardContainer = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(14), dp(6), dp(14), dp(14))
            clipToOutline = true
            elevation = dp(8).toFloat()
        }

        dragHandleArea = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER_HORIZONTAL
            setPadding(0, dp(2), 0, dp(2))
        }
        dragBar = View(context).apply {
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        dragHandleArea.addView(dragBar, LinearLayout.LayoutParams(dp(32), dp(4)))

        val headerRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            minimumHeight = dp(44)
        }
        appBadge = TextView(context).apply {
            gravity = Gravity.CENTER
            textSize = 12f
            typeface = QiaoyueOverlayTypography.sansSemibold()
            setTextColor(Color.WHITE)
        }
        headerRow.addView(appBadge, LinearLayout.LayoutParams(dp(24), dp(24)).apply { marginEnd = dp(8) })

        statusBadgeContainer = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(8), 0, dp(8), 0)
        }
        statusDot = View(context).apply { importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO }
        statusBadgeText = TextView(context).apply {
            textSize = 12f
            typeface = QiaoyueOverlayTypography.sansSemibold()
            includeFontPadding = false
        }
        statusBadgeContainer.addView(statusDot, LinearLayout.LayoutParams(dp(6), dp(6)).apply { marginEnd = dp(6) })
        statusBadgeContainer.addView(statusBadgeText, LinearLayout.LayoutParams(-2, -2))
        headerRow.addView(statusBadgeContainer, LinearLayout.LayoutParams(-2, dp(22)).apply { marginEnd = dp(8) })

        headerMetaText = TextView(context).apply {
            textSize = 12f
            typeface = QiaoyueOverlayTypography.monoRegular()
            fontFeatureSettings = "tnum"
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
        }
        headerRow.addView(headerMetaText, LinearLayout.LayoutParams(0, -2, 1f))

        openAppButton = headerIconButton(app.xiangyue.phase.R.drawable.ic_task_open_app, "打开相月") { callbacks.onOpenApp() }
        collapseButton = headerIconButton(app.xiangyue.phase.R.drawable.ic_task_collapse, "收起为结扣") { callbacks.onCollapse() }
        closeButton = headerIconButton(app.xiangyue.phase.R.drawable.ic_task_close, "关闭悬浮窗") { callbacks.onClose() }
        headerRow.addView(openAppButton)
        headerRow.addView(collapseButton)
        headerRow.addView(closeButton)
        dragHandleArea.addView(headerRow, LinearLayout.LayoutParams(-1, -2))
        cardContainer.addView(dragHandleArea, LinearLayout.LayoutParams(-1, -2))

        // 正文区：任务指令气泡 + 编排条目，封顶高度后滚动并在生成中平滑贴底。
        taskBubble = TextView(context).apply {
            textSize = 13f
            typeface = QiaoyueOverlayTypography.sansRegular()
            includeFontPadding = false
            applyLineHeight(this, dp(20))
            maxLines = 3
            ellipsize = TextUtils.TruncateAt.END
            setPadding(dp(12), dp(8), dp(12), dp(8))
            isClickable = true
            isFocusable = true
            // 指令较长时点按展开全文，再次点按收起。
            setOnClickListener {
                taskBubbleExpanded = !taskBubbleExpanded
                maxLines = if (taskBubbleExpanded) Int.MAX_VALUE else 3
            }
        }
        timelineView = OverlayTimelineView(context) { callbacks.onToggleProcess() }
        val bodyColumn = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            addView(
                taskBubble,
                LinearLayout.LayoutParams(-2, -2).apply {
                    gravity = Gravity.END
                    topMargin = dp(2)
                    bottomMargin = dp(8)
                },
            )
            addView(timelineView, LinearLayout.LayoutParams(-1, -2))
        }
        bodyScroll = OverlayBodyScrollView(context).apply {
            addView(bodyColumn, LayoutParams(-1, -2))
        }
        cardContainer.addView(bodyScroll, LinearLayout.LayoutParams(-1, -2))

        // 等你确认区
        confirmSection = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val confirmBody = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), 0, 0, 0)
        }
        confirmSummaryText = TextView(context).apply {
            textSize = 13f
            typeface = QiaoyueOverlayTypography.sansRegular()
            setLineSpacing(dp(2f), 1f)
        }
        confirmParamsCard = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(10), dp(2), dp(10), dp(2))
        }
        confirmBody.addView(confirmSummaryText, LinearLayout.LayoutParams(-1, -2).apply { bottomMargin = dp(10) })
        confirmBody.addView(confirmParamsCard, LinearLayout.LayoutParams(-1, -2))
        confirmSection.addView(confirmBody, LinearLayout.LayoutParams(-1, -2))

        confirmScopeView = SegmentedScopeView(context) { forRun ->
            approveForRun = forRun
            updateConfirmAllowLabel()
        }
        confirmSection.addView(confirmScopeView, LinearLayout.LayoutParams(-1, dp(40)).apply { topMargin = dp(12) })

        val confirmActions = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        confirmStopBtn = squareStopOutlineButton { callbacks.onStop() }
        confirmRejectBtn = TextView(context).apply {
            text = "拒绝"
            textSize = 14f
            typeface = QiaoyueOverlayTypography.sansMedium()
            gravity = Gravity.CENTER
            isClickable = true; isFocusable = true
            setOnClickListener { callbacks.onReject() }
        }
        confirmAllowBtn = TextView(context).apply {
            text = "允许一次"
            textSize = 14f
            typeface = QiaoyueOverlayTypography.sansSemibold()
            gravity = Gravity.CENTER
            isClickable = true; isFocusable = true
            setOnClickListener { callbacks.onApprove(approveForRun) }
        }
        confirmActions.addView(confirmStopBtn, LinearLayout.LayoutParams(dp(44), dp(44)).apply { marginEnd = dp(8) })
        confirmActions.addView(confirmRejectBtn, LinearLayout.LayoutParams(0, dp(44), 1f).apply { marginEnd = dp(8) })
        confirmActions.addView(confirmAllowBtn, LinearLayout.LayoutParams(0, dp(44), 1.5f))
        confirmSection.addView(confirmActions, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(10) })
        cardContainer.addView(confirmSection, LinearLayout.LayoutParams(-1, -2))

        // 等你操作区
        handoffSection = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val handoffBody = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            setPadding(dp(24), 0, 0, 0)
        }
        handoffPromptText = TextView(context).apply {
            textSize = 15f
            typeface = QiaoyueOverlayTypography.sansRegular()
            setLineSpacing(dp(3f), 1f)
        }
        val handoffPauseRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        handoffPauseIcon = ImageView(context).apply {
            setImageResource(app.xiangyue.phase.R.drawable.ic_task_pause)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        handoffPauseText = TextView(context).apply {
            text = "相月已暂停，期间不会操作屏幕"
            textSize = 12f
            typeface = QiaoyueOverlayTypography.sansRegular()
        }
        handoffPauseRow.addView(handoffPauseIcon, LinearLayout.LayoutParams(dp(14), dp(14)).apply { marginEnd = dp(6) })
        handoffPauseRow.addView(handoffPauseText, LinearLayout.LayoutParams(-2, -2))
        handoffBody.addView(handoffPromptText, LinearLayout.LayoutParams(-1, -2))
        handoffBody.addView(handoffPauseRow, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(6) })
        handoffSection.addView(handoffBody, LinearLayout.LayoutParams(-1, -2))

        val handoffActions = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
        }
        handoffStopBtn = squareStopOutlineButton { callbacks.onStop() }
        handoffResumeBtn = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER
            isClickable = true; isFocusable = true
            setOnClickListener { callbacks.onResume() }
        }
        handoffResumeIcon = ImageView(context).apply {
            setImageResource(app.xiangyue.phase.R.drawable.ic_task_play)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        handoffResumeText = TextView(context).apply {
            text = "继续，交还相月"
            textSize = 14f
            typeface = QiaoyueOverlayTypography.sansSemibold()
        }
        handoffResumeBtn.addView(handoffResumeIcon, LinearLayout.LayoutParams(dp(14), dp(14)).apply { marginEnd = dp(8) })
        handoffResumeBtn.addView(handoffResumeText, LinearLayout.LayoutParams(-2, -2))
        handoffActions.addView(handoffStopBtn, LinearLayout.LayoutParams(dp(44), dp(44)).apply { marginEnd = dp(8) })
        handoffActions.addView(handoffResumeBtn, LinearLayout.LayoutParams(0, dp(44), 1f))
        handoffSection.addView(handoffActions, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(12) })
        cardContainer.addView(handoffSection, LinearLayout.LayoutParams(-1, -2))

        // 已中断错误区
        failedSection = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        failedBanner = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            setPadding(dp(12), dp(10), dp(12), dp(10))
        }
        failedIcon = ImageView(context).apply {
            setImageResource(app.xiangyue.phase.R.drawable.ic_task_alert)
            importantForAccessibility = IMPORTANT_FOR_ACCESSIBILITY_NO
        }
        val failedTextCol = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        failedTitleText = TextView(context).apply {
            textSize = 13f
            typeface = QiaoyueOverlayTypography.sansSemibold()
            setLineSpacing(dp(2f), 1f)
        }
        failedDetailText = TextView(context).apply {
            textSize = 13f
            typeface = QiaoyueOverlayTypography.sansRegular()
            setLineSpacing(dp(2f), 1f)
        }
        failedTextCol.addView(failedTitleText, LinearLayout.LayoutParams(-1, -2))
        failedTextCol.addView(failedDetailText, LinearLayout.LayoutParams(-1, -2))
        failedBanner.addView(failedIcon, LinearLayout.LayoutParams(dp(16), dp(16)).apply { topMargin = dp(2); marginEnd = dp(8) })
        failedBanner.addView(failedTextCol, LinearLayout.LayoutParams(0, -2, 1f))
        failedSection.addView(failedBanner, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(8) })

        failedReturnBtn = TextView(context).apply {
            text = "返回相月"
            textSize = 14f
            typeface = QiaoyueOverlayTypography.sansSemibold()
            gravity = Gravity.CENTER
            isClickable = true; isFocusable = true
            setOnClickListener { callbacks.onOpenApp() }
        }
        failedSection.addView(failedReturnBtn, LinearLayout.LayoutParams(-1, dp(44)).apply { topMargin = dp(10) })
        cardContainer.addView(failedSection, LinearLayout.LayoutParams(-1, -2))

        // 底部输入区
        composerSection = LinearLayout(context).apply { orientation = LinearLayout.VERTICAL }
        val composerRow = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.BOTTOM
        }
        composerInputBox = FrameLayout(context).apply {
            minimumHeight = dp(44)
            setPadding(dp(12), dp(4), dp(12), dp(4))
        }
        composerInput = OverlayEditText(context) { callbacks.onEditFinish() }.apply {
            textSize = 14f
            typeface = QiaoyueOverlayTypography.sansRegular()
            background = null
            inputType = InputType.TYPE_CLASS_TEXT or InputType.TYPE_TEXT_FLAG_MULTI_LINE or InputType.TYPE_TEXT_FLAG_CAP_SENTENCES
            imeOptions = EditorInfo.IME_ACTION_NONE or EditorInfo.IME_FLAG_NO_EXTRACT_UI
            minLines = 1
            maxLines = 2
            gravity = Gravity.CENTER_VERTICAL
            setPadding(0, dp(4), 0, dp(4))
            filters = arrayOf(InputFilter.LengthFilter(16000))
            contentDescription = "给相月的新指令"
            setOnTouchListener { _, event ->
                if (event.actionMasked == MotionEvent.ACTION_DOWN) callbacks.onEditStart()
                false
            }
            onFocusChangeListener = OnFocusChangeListener { _, hasFocus ->
                if (hasFocus) callbacks.onEditStart() else callbacks.onEditFinish()
            }
            addTextChangedListener(object : TextWatcher {
                override fun beforeTextChanged(s: CharSequence?, start: Int, count: Int, after: Int) {}
                override fun onTextChanged(s: CharSequence?, start: Int, before: Int, count: Int) {
                    if (!suppressTextWatcher) callbacks.onDraftChanged(s?.toString().orEmpty())
                }
                override fun afterTextChanged(s: Editable?) {}
            })
        }
        composerInputBox.addView(composerInput, LayoutParams(-1, -2, Gravity.CENTER_VERTICAL))

        composerActionBtn = ImageButton(context).apply {
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(13), dp(13), dp(13), dp(13))
            isFocusable = true
        }
        composerRow.addView(composerInputBox, LinearLayout.LayoutParams(0, -2, 1f).apply { marginEnd = dp(8) })
        composerRow.addView(composerActionBtn, LinearLayout.LayoutParams(dp(44), dp(44)))
        composerSection.addView(composerRow, LinearLayout.LayoutParams(-1, -2).apply { topMargin = dp(10) })

        composerErrorText = TextView(context).apply {
            textSize = 12f
            typeface = QiaoyueOverlayTypography.sansRegular()
            setPadding(dp(4), dp(6), dp(4), 0)
            accessibilityLiveRegion = ACCESSIBILITY_LIVE_REGION_POLITE
            visibility = GONE
        }
        composerSection.addView(composerErrorText, LinearLayout.LayoutParams(-1, -2))
        cardContainer.addView(composerSection, LinearLayout.LayoutParams(-1, -2))

        addView(cardContainer, LayoutParams(-1, -2))

        // ===== 2. 收起结扣（高 44dp，圆角 14dp，最宽 240dp）=====
        pillContainer = LinearLayout(context).apply {
            orientation = LinearLayout.HORIZONTAL
            gravity = Gravity.CENTER_VERTICAL
            setPadding(dp(6), 0, dp(14), 0)
            clipToOutline = true
            elevation = dp(6).toFloat()
            contentDescription = "展开悬浮线卡"
            isFocusable = true
            visibility = GONE
        }
        pillRail = ThreadRailView(context)
        pillLabelText = ShimmerTextView(context).apply {
            textSize = 13f
            typeface = QiaoyueOverlayTypography.sansMedium()
            maxLines = 1
            ellipsize = TextUtils.TruncateAt.END
            maxWidth = dp(150)
        }
        pillMetaText = TextView(context).apply {
            textSize = 12f
            typeface = QiaoyueOverlayTypography.monoRegular()
            fontFeatureSettings = "tnum"
            maxLines = 1
        }
        pillContainer.addView(pillRail, LinearLayout.LayoutParams(dp(24), dp(36)).apply { marginEnd = dp(6) })
        pillContainer.addView(pillLabelText, LinearLayout.LayoutParams(-2, -2).apply { marginEnd = dp(6) })
        pillContainer.addView(pillMetaText, LinearLayout.LayoutParams(-2, -2))
        addView(pillContainer, LayoutParams(-2, dp(44)))

        // ===== 3. 贴边半隐小签（28 × 64dp，不对称圆角 14/0/0/14）=====
        edgeTabContainer = LinearLayout(context).apply {
            orientation = LinearLayout.VERTICAL
            gravity = Gravity.CENTER
            clipToOutline = true
            elevation = dp(4).toFloat()
            contentDescription = "展开悬浮线卡"
            isFocusable = true
            visibility = GONE
        }
        edgeTabRail = ThreadRailView(context)
        edgeTabCountdownText = TextView(context).apply {
            textSize = 11f
            typeface = QiaoyueOverlayTypography.monoSemibold()
            fontFeatureSettings = "tnum"
            gravity = Gravity.CENTER
            includeFontPadding = false
            visibility = GONE
        }
        edgeTabContainer.addView(edgeTabRail, LinearLayout.LayoutParams(dp(24), dp(36)))
        edgeTabContainer.addView(edgeTabCountdownText, LinearLayout.LayoutParams(-2, -2))
        addView(edgeTabContainer, LayoutParams(dp(28), dp(64)))
    }

    fun resetSessionVisuals() {
        approveForRun = false
        lastAnnouncement = null
    }

    /** 展开历史过程时暂停贴底跟随（保持针脚行在视野内），收起后恢复跟随最新内容。 */
    fun setBodyFollowing(following: Boolean) {
        bodyScroll.setFollowing(following)
    }

    /**
     * 按小窗规则测量线卡高度：正文区封顶为可用高度的 42%（阅读回答或展开过程时放宽到 60%），
     * 并保证顶栏与底部操作完整可见；可用高度不足（如软键盘弹出）时优先压缩正文区。
     */
    fun measureCard(widthPx: Int, availableHeightPx: Int): Int {
        val inner = (widthPx - cardContainer.paddingLeft - cardContainer.paddingRight).coerceAtLeast(1)
        taskBubble.maxWidth = (inner * 0.86f).toInt()
        val fraction = if (readingMode) 0.60f else 0.42f
        val cap = (availableHeightPx * fraction).toInt().coerceIn(dp(180), dp(if (readingMode) 520 else 360))
        val widthSpec = MeasureSpec.makeMeasureSpec(widthPx, MeasureSpec.EXACTLY)
        val heightSpec = MeasureSpec.makeMeasureSpec(0, MeasureSpec.UNSPECIFIED)
        bodyScroll.maxHeightPx = cap
        cardContainer.measure(widthSpec, heightSpec)
        val overflow = cardContainer.measuredHeight - availableHeightPx
        if (overflow > 0) {
            bodyScroll.maxHeightPx = (cap - overflow).coerceAtLeast(dp(72))
            cardContainer.measure(widthSpec, heightSpec)
        }
        return cardContainer.measuredHeight.coerceAtMost(availableHeightPx)
    }

    fun setDraftText(text: String, selStart: Int = text.length, selEnd: Int = text.length) {
        if (composerInput.text?.toString() == text) return
        suppressTextWatcher = true
        composerInput.setText(text)
        val len = composerInput.text?.length ?: 0
        composerInput.setSelection(selStart.coerceIn(0, len), selEnd.coerceIn(0, len))
        suppressTextWatcher = false
    }

    fun render(
        model: OverlayCardModel,
        mode: OverlayMode,
        dockRight: Boolean,
        palette: QiaoyueOverlayPalette,
        reducedMotion: Boolean,
        draft: String,
        submitting: Boolean,
        continuing: Boolean,
        inputError: String?,
        editing: Boolean,
        latestThumbnail: Bitmap?,
        confirmChanged: Boolean,
        seenRowIds: MutableSet<String>,
    ) {
        this.palette = palette
        this.reducedMotion = reducedMotion
        if (confirmChanged) {
            approveForRun = false
        }

        // 切换三种形态的可见性
        cardContainer.visibility = if (mode == OverlayMode.CARD) VISIBLE else GONE
        pillContainer.visibility = if (mode == OverlayMode.PILL) VISIBLE else GONE
        edgeTabContainer.visibility = if (mode == OverlayMode.EDGE_TAB) VISIBLE else GONE

        applyChrome(dockRight, editing)
        renderCard(model, draft, submitting, continuing, inputError, latestThumbnail, confirmChanged, seenRowIds)
        renderPill(model)
        renderEdgeTab(model)

        if (model.announcement != lastAnnouncement) {
            lastAnnouncement = model.announcement
            liveAnnouncer.text = model.announcement
        }
    }

    private fun applyChrome(dockRight: Boolean, editing: Boolean) {
        if (lastChromePalette === palette && lastChromeDockRight == dockRight && lastChromeEditing == editing) {
            return
        }
        lastChromePalette = palette
        lastChromeDockRight = dockRight
        lastChromeEditing = editing
        val strokeColor = if (editing) palette.ink else palette.line
        cardContainer.background = QiaoyueOverlayDrawables.rounded(
            fillColor = palette.surface,
            radiusPx = dp(16).toFloat(),
            strokeWidthPx = dp(1),
            strokeColor = strokeColor,
        )
        pillContainer.background = QiaoyueOverlayDrawables.pressableRounded(
            fillColor = palette.surface,
            rippleColor = palette.pressOverlay,
            radiusPx = dp(14).toFloat(),
            strokeWidthPx = dp(1),
            strokeColor = palette.line,
        )
        val r = dp(14).toFloat()
        val tabDrawable = if (dockRight) {
            QiaoyueOverlayDrawables.roundedRadii(palette.surface, r, 0f, 0f, r, dp(1), palette.line)
        } else {
            QiaoyueOverlayDrawables.roundedRadii(palette.surface, 0f, r, r, 0f, dp(1), palette.line)
        }
        edgeTabContainer.background = android.graphics.drawable.InsetDrawable(
            tabDrawable,
            if (dockRight) 0 else -dp(1),
            0,
            if (dockRight) -dp(1) else 0,
            0,
        )
        if (Build.VERSION.SDK_INT >= 28) {
            cardContainer.outlineAmbientShadowColor = palette.shadow
            cardContainer.outlineSpotShadowColor = palette.shadow
            pillContainer.outlineAmbientShadowColor = palette.shadow
            pillContainer.outlineSpotShadowColor = palette.shadow
            edgeTabContainer.outlineAmbientShadowColor = palette.shadow
            edgeTabContainer.outlineSpotShadowColor = palette.shadow
        }

        dragBar.background = QiaoyueOverlayDrawables.rounded(palette.outline, dp(2).toFloat())

        val iconTint = ColorStateList.valueOf(palette.ink2)
        listOf(openAppButton, collapseButton, closeButton).forEach { btn ->
            btn.imageTintList = iconTint
            btn.background = QiaoyueOverlayDrawables.pressableRounded(Color.TRANSPARENT, palette.pressOverlay, dp(12).toFloat())
        }
    }

    private fun renderCard(
        model: OverlayCardModel,
        draft: String,
        submitting: Boolean,
        continuing: Boolean,
        inputError: String?,
        latestThumbnail: Bitmap?,
        confirmChanged: Boolean,
        seenRowIds: MutableSet<String>,
    ) {
        // 顶栏应用字块 + 徽章 + 元信息 + 按钮
        appBadge.text = QiaoyueOverlayPalette.appGlyph(model.targetAppName, model.targetPackageName)
        appBadge.contentDescription = model.targetAppName ?: model.targetPackageName ?: "相月"
        appBadge.background = QiaoyueOverlayDrawables.rounded(
            QiaoyueOverlayPalette.appBadgeColor(model.targetPackageName),
            dp(8).toFloat(),
        )

        val (badgeBg, badgeFg) = badgeColors(model.badgeTone)
        statusBadgeContainer.background = QiaoyueOverlayDrawables.rounded(badgeBg, dp(11).toFloat())
        statusDot.background = QiaoyueOverlayDrawables.rounded(badgeFg, dp(3).toFloat())
        statusBadgeText.text = model.badgeText
        statusBadgeText.setTextColor(badgeFg)

        headerMetaText.text = model.headerMeta
        headerMetaText.setTextColor(palette.ink2)

        collapseButton.visibility = if (model.active) VISIBLE else GONE
        closeButton.visibility = if (model.ended) VISIBLE else GONE

        // 正文区：任务指令气泡（用户消息色块）+ 编排条目
        val title = model.taskTitle
        if (title.isNullOrBlank()) {
            taskBubble.visibility = GONE
        } else {
            taskBubble.visibility = VISIBLE
            if (taskBubble.text?.toString() != title) {
                taskBubble.text = title
                taskBubbleExpanded = false
                taskBubble.maxLines = 3
            }
            if (taskBubblePalette != palette) {
                taskBubblePalette = palette
                taskBubble.setTextColor(palette.ink)
                taskBubble.background = QiaoyueOverlayDrawables.pressableRounded(
                    palette.track, palette.pressOverlay, dp(12).toFloat(),
                )
            }
        }
        readingMode = model.timeline.items.any { it is StitchSummaryItem && it.expanded } ||
            (model.ended && model.timeline.items.any { it is AnswerItem })
        bodyScroll.reducedMotion = reducedMotion
        timelineView.render(model.timeline, palette, reducedMotion, latestThumbnail, seenRowIds)

        // 等你确认区
        val isConfirm = model.scene == OverlayScene.CONFIRM
        confirmSection.visibility = if (isConfirm) VISIBLE else GONE
        if (isConfirm) {
            confirmSummaryText.text = model.confirmSummary.orEmpty()
            confirmSummaryText.setTextColor(palette.ink3)
            renderConfirmParams(model.confirmParams)
            confirmScopeView.visibility = if (model.confirmCanApproveForRun) VISIBLE else GONE
            confirmScopeView.applyTheme(palette, reducedMotion)
            if (confirmChanged) {
                confirmScopeView.setSelectedScope(false, animate = false)
            }
            if (!model.confirmCanApproveForRun) approveForRun = false
            updateConfirmAllowLabel()
            confirmStopBtn.imageTintList = ColorStateList.valueOf(palette.ink)
            confirmStopBtn.background = QiaoyueOverlayDrawables.pressableRounded(
                Color.TRANSPARENT, palette.pressOverlay, dp(12).toFloat(), dp(1), palette.outline,
            )
            confirmRejectBtn.setTextColor(palette.ink)
            confirmRejectBtn.background = QiaoyueOverlayDrawables.pressableRounded(
                Color.TRANSPARENT, palette.pressOverlay, dp(12).toFloat(), dp(1), palette.outline,
            )
            confirmAllowBtn.setTextColor(palette.onAccent)
            confirmAllowBtn.background = QiaoyueOverlayDrawables.pressableRounded(
                palette.accent, palette.accentPressOverlay, dp(12).toFloat(),
            )
        }

        // 等你操作区
        val isHandoff = model.scene == OverlayScene.HANDOFF
        handoffSection.visibility = if (isHandoff) VISIBLE else GONE
        if (isHandoff) {
            handoffPromptText.text = model.handoffPrompt
            handoffPromptText.setTextColor(palette.ink)
            handoffPauseIcon.imageTintList = ColorStateList.valueOf(palette.ink2)
            handoffPauseText.setTextColor(palette.ink2)
            handoffStopBtn.imageTintList = ColorStateList.valueOf(palette.ink)
            handoffStopBtn.background = QiaoyueOverlayDrawables.pressableRounded(
                Color.TRANSPARENT, palette.pressOverlay, dp(12).toFloat(), dp(1), palette.outline,
            )
            val resumeEnabled = !continuing && !submitting
            handoffResumeBtn.isEnabled = resumeEnabled
            handoffResumeBtn.background = QiaoyueOverlayDrawables.pressableRounded(
                if (resumeEnabled) palette.ink else palette.disBg,
                palette.inkPressOverlay,
                dp(12).toFloat(),
            )
            val fg = if (resumeEnabled) palette.onInk else palette.disFg
            handoffResumeIcon.imageTintList = ColorStateList.valueOf(fg)
            handoffResumeText.setTextColor(fg)
            handoffResumeText.text = if (continuing) "正在交还…" else "继续，交还相月"
        }

        // 已中断错误区
        val isFailed = model.scene == OverlayScene.FAILED
        failedSection.visibility = if (isFailed) VISIBLE else GONE
        if (isFailed) {
            failedBanner.background = QiaoyueOverlayDrawables.rounded(
                palette.errBg, dp(10).toFloat(), dp(1), palette.errBorder,
            )
            failedIcon.imageTintList = ColorStateList.valueOf(palette.err)
            failedTitleText.text = model.failureTitle
            failedTitleText.setTextColor(palette.err)
            failedDetailText.text = model.failureDetail
            failedDetailText.setTextColor(palette.ink3)
            failedReturnBtn.setTextColor(palette.onInk)
            failedReturnBtn.background = QiaoyueOverlayDrawables.pressableRounded(
                palette.ink, palette.inkPressOverlay, dp(12).toFloat(),
            )
        }

        // 底部输入区
        composerSection.visibility = if (model.showComposer) VISIBLE else GONE
        if (model.showComposer) {
            composerInputBox.background = QiaoyueOverlayDrawables.rounded(palette.track, dp(12).toFloat())
            composerInput.hint = model.composerPlaceholder
            composerInput.setTextColor(palette.ink)
            composerInput.setHintTextColor(palette.ink2)
            composerInput.isEnabled = !submitting
            composerInput.highlightColor = palette.haloAlpha
            if (Build.VERSION.SDK_INT >= 29) {
                composerInput.textCursorDrawable = GradientDrawable().apply {
                    setColor(palette.accent)
                    setSize(dp(2), composerInput.lineHeight.coerceAtLeast(dp(18)))
                    cornerRadius = dp(1).toFloat()
                }
            }

            // 运行中且草稿为空 -> 墨底停止按钮；草稿非空 -> 墨底发送按钮（发送即打断并开新一轮）；终态空草稿 -> 禁用发送按钮。
            val hasDraft = draft.isNotBlank()
            val showStop = model.composerIsRunning && !hasDraft
            val canSend = hasDraft && !submitting
            if (showStop) {
                composerActionBtn.setImageResource(app.xiangyue.phase.R.drawable.ic_task_stop)
                composerActionBtn.setPadding(dp(15), dp(15), dp(15), dp(15))
                composerActionBtn.imageTintList = ColorStateList.valueOf(palette.onInk)
                composerActionBtn.background = QiaoyueOverlayDrawables.pressableRounded(
                    palette.ink, palette.inkPressOverlay, dp(12).toFloat(),
                )
                composerActionBtn.isEnabled = true
                composerActionBtn.contentDescription = "停止任务"
                composerActionBtn.setOnClickListener { callbacks.onStop() }
            } else {
                composerActionBtn.setImageResource(app.xiangyue.phase.R.drawable.ic_task_send)
                composerActionBtn.setPadding(dp(13), dp(13), dp(13), dp(13))
                composerActionBtn.imageTintList = ColorStateList.valueOf(if (canSend) palette.onInk else palette.disFg)
                composerActionBtn.background = if (canSend) {
                    QiaoyueOverlayDrawables.pressableRounded(palette.ink, palette.inkPressOverlay, dp(12).toFloat())
                } else {
                    QiaoyueOverlayDrawables.rounded(palette.disBg, dp(12).toFloat())
                }
                composerActionBtn.isEnabled = canSend
                composerActionBtn.contentDescription = "发送"
                composerActionBtn.setOnClickListener {
                    if (canSend) callbacks.onSubmitDraft(draft)
                }
            }

            if (inputError.isNullOrBlank()) {
                composerErrorText.visibility = GONE
            } else {
                composerErrorText.visibility = VISIBLE
                composerErrorText.text = inputError
                composerErrorText.setTextColor(palette.err)
            }
        }
    }

    private fun renderConfirmParams(params: List<ConfirmationParamRow>) {
        confirmParamsCard.background = QiaoyueOverlayDrawables.rounded(palette.code, dp(10).toFloat())
        confirmParamsCard.removeAllViews()
        params.forEachIndexed { index, pair ->
            val row = LinearLayout(context).apply {
                orientation = LinearLayout.HORIZONTAL
                setPadding(0, dp(6), 0, dp(6))
            }
            val keyView = TextView(context).apply {
                text = pair.key
                textSize = 12f
                typeface = QiaoyueOverlayTypography.monoRegular()
                setTextColor(palette.ink2)
            }
            val valView = TextView(context).apply {
                text = pair.value
                textSize = 12f
                typeface = QiaoyueOverlayTypography.monoRegular()
                fontFeatureSettings = "tnum"
                setTextColor(palette.ink)
                maxLines = 2
                ellipsize = TextUtils.TruncateAt.END
            }
            row.addView(keyView, LinearLayout.LayoutParams(dp(34), -2).apply { marginEnd = dp(8) })
            row.addView(valView, LinearLayout.LayoutParams(0, -2, 1f))
            confirmParamsCard.addView(row, LinearLayout.LayoutParams(-1, -2))
            if (index < params.lastIndex) {
                val divider = DashedDividerView(context).apply { setColor(palette.dashed) }
                confirmParamsCard.addView(divider, LinearLayout.LayoutParams(-1, dp(1)))
            }
        }
    }

    private fun renderPill(model: OverlayCardModel) {
        pillRail.bind(
            palette = palette,
            knot = model.pillKnot,
            topLine = ThreadSegmentStyle.NONE,
            bottomLine = ThreadSegmentStyle.NONE,
            breathe = model.pillBreathe,
            reducedMotion = reducedMotion,
        )
        pillLabelText.text = model.pillLabel
        val (_, labelColor) = badgeColors(model.pillTone)
        val useBold = model.scene in setOf(
            OverlayScene.CONFIRM,
            OverlayScene.HANDOFF,
            OverlayScene.DONE,
            OverlayScene.STOPPED,
            OverlayScene.FAILED,
        )
        pillLabelText.typeface = if (useBold) {
            QiaoyueOverlayTypography.sansSemibold()
        } else {
            QiaoyueOverlayTypography.sansMedium()
        }
        if (model.pillLabelShimmer) {
            pillLabelText.setShimmer(true, palette.accent, palette.shimmerHighlight, reducedMotion)
        } else {
            pillLabelText.setShimmer(false, labelColor, labelColor, reducedMotion)
        }

        if (model.pillMeta.isBlank()) {
            pillMetaText.visibility = GONE
        } else {
            pillMetaText.visibility = VISIBLE
            pillMetaText.text = model.pillMeta
            val metaAccent = model.scene == OverlayScene.CONFIRM
            pillMetaText.typeface = if (metaAccent) QiaoyueOverlayTypography.monoSemibold() else QiaoyueOverlayTypography.monoRegular()
            pillMetaText.setTextColor(if (metaAccent) palette.accent else palette.ink2)
        }
    }

    private fun renderEdgeTab(model: OverlayCardModel) {
        edgeTabRail.bind(
            palette = palette,
            knot = model.pillKnot,
            topLine = ThreadSegmentStyle.NONE,
            bottomLine = ThreadSegmentStyle.NONE,
            breathe = model.pillBreathe,
            reducedMotion = reducedMotion,
        )
        val cd = model.edgeTabCountdown
        if (cd.isNullOrBlank()) {
            edgeTabCountdownText.visibility = GONE
        } else {
            edgeTabCountdownText.visibility = VISIBLE
            edgeTabCountdownText.text = cd
            edgeTabCountdownText.setTextColor(palette.accent)
        }
    }

    private fun updateConfirmAllowLabel() {
        confirmAllowBtn.text = if (approveForRun) "允许本轮操作" else "允许一次"
    }

    private fun badgeColors(tone: BadgeTone): Pair<Int, Int> = when (tone) {
        BadgeTone.ACCENT -> palette.halo to palette.accent
        BadgeTone.INK -> palette.track to palette.ink
        BadgeTone.MUTED -> palette.track to palette.ink2
        BadgeTone.READY -> palette.readyBg to palette.ready
        BadgeTone.ERR -> palette.errBg to palette.err
    }

    private fun headerIconButton(resId: Int, label: String, onClick: () -> Unit): ImageButton =
        ImageButton(context).apply {
            setImageResource(resId)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(13), dp(13), dp(13), dp(13))
            contentDescription = label
            if (Build.VERSION.SDK_INT >= 26) tooltipText = label
            layoutParams = LinearLayout.LayoutParams(dp(44), dp(44))
            setOnClickListener { onClick() }
        }

    private fun squareStopOutlineButton(onClick: () -> Unit): ImageButton =
        ImageButton(context).apply {
            setImageResource(app.xiangyue.phase.R.drawable.ic_task_stop)
            scaleType = ImageView.ScaleType.CENTER_INSIDE
            setPadding(dp(15), dp(15), dp(15), dp(15))
            contentDescription = "停止任务"
            if (Build.VERSION.SDK_INT >= 26) tooltipText = "停止任务"
            setOnClickListener { onClick() }
        }

    private fun dp(value: Int): Int = (value * density).toInt()
    private fun dp(value: Float): Float = value * density

    class OverlayEditText(context: Context, private val dismiss: () -> Unit) : EditText(context) {
        override fun onKeyPreIme(keyCode: Int, event: KeyEvent?): Boolean {
            if (keyCode == KeyEvent.KEYCODE_BACK && hasFocus()) {
                if (event?.action == KeyEvent.ACTION_UP && !event.isCanceled) dismiss()
                return true
            }
            return super.onKeyPreIme(keyCode, event)
        }
    }
}
