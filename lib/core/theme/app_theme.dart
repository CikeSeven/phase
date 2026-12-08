import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'app_control_style.dart';
import 'app_motion.dart';
import 'app_page_transitions.dart';
import 'app_radius.dart';
import 'app_spacing.dart';
import 'brand_colors.dart';
import 'qiaoyue_colors.dart';

/// 巧月风格（素绢浅色 / 墨纸深色）应用主题。
abstract final class AppTheme {
  static const seedColor = Color(0xFFB83A4B);

  static final ThemeData _light = _build(
    QiaoyueColors.light,
    BrandColors.light,
    Brightness.light,
  );

  static final ThemeData _dark = _build(
    QiaoyueColors.dark,
    BrandColors.dark,
    Brightness.dark,
  );

  static ThemeData light() => _light;

  static ThemeData dark() => _dark;

  /// 按画布明暗返回系统栏样式：浅色画布配深色状态栏字标，深色画布配浅色字标。
  static SystemUiOverlayStyle systemOverlayStyleFor(Brightness brightness) {
    final dark = brightness == Brightness.dark;
    final qy = dark ? QiaoyueColors.dark : QiaoyueColors.light;
    final iconBrightness = dark ? Brightness.light : Brightness.dark;
    return SystemUiOverlayStyle(
      statusBarColor: Colors.transparent,
      statusBarBrightness: brightness,
      statusBarIconBrightness: iconBrightness,
      systemNavigationBarColor: qy.bg,
      systemNavigationBarDividerColor: Colors.transparent,
      systemNavigationBarIconBrightness: iconBrightness,
    );
  }

  static ThemeData _build(
    QiaoyueColors qy,
    BrandColors brandColors,
    Brightness brightness,
  ) {
    final colors = ColorScheme(
      brightness: brightness,
      primary: qy.accent,
      onPrimary: qy.onAccent,
      primaryContainer: qy.halo,
      // 浅色茜晕底上使用略深的茜色，保证小字号标签与容器文字满足 WCAG AA ≥ 4.5:1 对比度。
      onPrimaryContainer: brightness == Brightness.light
          ? brandColors.onLavenderContainer
          : qy.accent,
      secondary: qy.ink,
      onSecondary: qy.onInkBtn,
      secondaryContainer: qy.track,
      onSecondaryContainer: qy.ink,
      tertiary: qy.ready,
      onTertiary: qy.onInkBtn,
      tertiaryContainer: qy.readyBg,
      onTertiaryContainer: qy.ready,
      error: qy.err,
      onError: qy.onInkBtn,
      errorContainer: qy.errBg,
      onErrorContainer: qy.err,
      surface: qy.bg,
      onSurface: qy.ink,
      surfaceDim: qy.track,
      surfaceBright: qy.surface,
      surfaceContainerLowest: qy.surface,
      surfaceContainerLow: qy.surface,
      surfaceContainer: qy.code,
      surfaceContainerHigh: qy.track,
      surfaceContainerHighest: qy.track,
      onSurfaceVariant: qy.ink2,
      outline: qy.outline,
      outlineVariant: qy.line,
      shadow: qy.shadow,
      scrim: qy.scrim,
      inverseSurface: qy.inkBtn,
      onInverseSurface: qy.onInkBtn,
      inversePrimary: qy.thread,
      surfaceTint: Colors.transparent,
    );

    final base = ThemeData(
      useMaterial3: true,
      colorScheme: colors,
      materialTapTargetSize: MaterialTapTargetSize.padded,
      visualDensity: VisualDensity.standard,
    );

    final text = base.textTheme
        .copyWith(
          displaySmall: QiaoyueTypography.serif(
            fontSize: 30,
            height: 40,
            fontWeight: FontWeight.w700,
            color: qy.ink,
          ),
          headlineMedium: QiaoyueTypography.serif(
            fontSize: 28,
            height: 38,
            fontWeight: FontWeight.w600,
            color: qy.ink,
          ),
          headlineSmall: QiaoyueTypography.serif(
            fontSize: 22,
            height: 30,
            fontWeight: FontWeight.w600,
            color: qy.ink,
          ),
          titleLarge: QiaoyueTypography.serif(
            fontSize: 18,
            height: 26,
            fontWeight: FontWeight.w600,
            color: qy.ink,
          ),
          titleMedium: TextStyle(
            fontSize: 15,
            height: 22 / 15,
            fontWeight: FontWeight.w500,
            color: qy.ink,
          ),
          titleSmall: TextStyle(
            fontSize: 13,
            height: 18 / 13,
            fontWeight: FontWeight.w600,
            color: qy.ink2,
          ),
          bodyLarge: TextStyle(
            fontSize: 15,
            height: 24 / 15,
            fontWeight: FontWeight.w400,
            color: qy.ink,
          ),
          bodyMedium: TextStyle(
            fontSize: 14,
            height: 21 / 14,
            fontWeight: FontWeight.w400,
            color: qy.ink,
          ),
          bodySmall: TextStyle(
            fontSize: 12,
            height: 18 / 12,
            fontWeight: FontWeight.w400,
            color: qy.ink2,
          ),
          labelLarge: TextStyle(
            fontSize: 14,
            height: 20 / 14,
            fontWeight: FontWeight.w600,
            color: qy.ink,
          ),
          labelMedium: TextStyle(
            fontSize: 12,
            height: 18 / 12,
            fontWeight: FontWeight.w600,
            color: qy.ink2,
          ),
          labelSmall: TextStyle(
            fontSize: 11,
            height: 16 / 11,
            fontWeight: FontWeight.w600,
            color: qy.ink2,
          ),
        )
        .apply(bodyColor: qy.ink, displayColor: qy.ink);

    final menuShape = RoundedRectangleBorder(
      borderRadius: AppRadius.cardAll,
      side: BorderSide(color: qy.line),
    );

    OutlineInputBorder inputBorder(Color color, [double width = 1]) =>
        OutlineInputBorder(
          borderRadius: AppRadius.mediumAll,
          borderSide: BorderSide(color: color, width: width),
        );

    return base.copyWith(
      extensions: [qy, brandColors],
      textTheme: text,
      scaffoldBackgroundColor: qy.bg,
      canvasColor: qy.bg,
      dividerColor: qy.line,
      dividerTheme: DividerThemeData(color: qy.line, thickness: 1, space: 1),
      splashFactory: InkRipple.splashFactory,
      highlightColor: qy.code.withValues(alpha: 0.65),
      splashColor: qy.track.withValues(alpha: 0.55),
      hoverColor: qy.code.withValues(alpha: 0.50),
      pageTransitionsTheme: PageTransitionsTheme(
        builders: {
          for (final platform in TargetPlatform.values)
            platform: const AppPageTransitionsBuilder(),
        },
      ),
      appBarTheme: AppBarTheme(
        centerTitle: false,
        toolbarHeight: 64,
        titleSpacing: AppSpacing.l,
        elevation: 0,
        scrolledUnderElevation: 0,
        backgroundColor: qy.bg,
        surfaceTintColor: Colors.transparent,
        foregroundColor: qy.ink,
        titleTextStyle: text.titleLarge,
        iconTheme: IconThemeData(color: qy.ink, size: 22),
        systemOverlayStyle: systemOverlayStyleFor(brightness),
      ),
      inputDecorationTheme: InputDecorationTheme(
        filled: true,
        fillColor: qy.surface,
        border: inputBorder(qy.line),
        enabledBorder: inputBorder(qy.line),
        disabledBorder: inputBorder(qy.line),
        focusedBorder: inputBorder(qy.ink, 2),
        errorBorder: inputBorder(qy.err, 1.5),
        focusedErrorBorder: inputBorder(qy.err, 2),
        labelStyle: text.bodyMedium?.copyWith(color: qy.ink2),
        floatingLabelStyle: text.titleSmall?.copyWith(color: qy.ink),
        hintStyle: text.bodyLarge?.copyWith(color: qy.ink2),
        helperStyle: text.bodySmall?.copyWith(color: qy.ink2),
        errorStyle: text.bodySmall?.copyWith(color: qy.err),
        errorMaxLines: 3,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
      ),
      textSelectionTheme: TextSelectionThemeData(
        cursorColor: qy.accent,
        selectionColor: qy.halo,
        selectionHandleColor: qy.accent,
      ),
      dialogTheme: DialogThemeData(
        constraints: const BoxConstraints(maxWidth: 440),
        insetPadding: const EdgeInsets.all(AppSpacing.xl),
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.sheetAll,
          side: BorderSide(color: qy.line),
        ),
        backgroundColor: qy.surface,
        surfaceTintColor: Colors.transparent,
        barrierColor: qy.scrim,
        elevation: 0,
        titleTextStyle: QiaoyueTypography.serif(
          fontSize: 19,
          height: 28,
          fontWeight: FontWeight.w600,
          color: qy.ink,
        ),
        contentTextStyle: text.bodyLarge?.copyWith(color: qy.ink2),
      ),
      bottomSheetTheme: BottomSheetThemeData(
        constraints: const BoxConstraints(maxWidth: 720),
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.vertical(
            top: Radius.circular(AppRadius.sheet),
          ),
        ),
        backgroundColor: qy.surface,
        modalBackgroundColor: qy.surface,
        modalBarrierColor: qy.scrim,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        modalElevation: 0,
        showDragHandle: false,
        dragHandleColor: qy.outline,
        dragHandleSize: const Size(32, 4),
        clipBehavior: Clip.antiAlias,
      ),
      cardTheme: CardThemeData(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.cardAll,
          side: BorderSide(color: qy.line),
        ),
        color: qy.surface,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
      ),
      listTileTheme: ListTileThemeData(
        titleTextStyle: text.titleMedium,
        subtitleTextStyle: text.bodySmall?.copyWith(
          fontSize: 13,
          height: 18 / 13,
          color: qy.ink2,
        ),
        leadingAndTrailingTextStyle: text.bodySmall?.copyWith(color: qy.ink2),
        iconColor: qy.ink2,
        textColor: qy.ink,
        contentPadding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.l,
          vertical: AppSpacing.s,
        ),
        horizontalTitleGap: AppSpacing.m,
        minVerticalPadding: AppSpacing.s,
        minTileHeight: 56,
      ),
      filledButtonTheme: FilledButtonThemeData(
        style: AppControlStyle.medium.copyWith(
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return qy.disBg;
            if (states.contains(WidgetState.pressed)) {
              return qy.inkBtn.withValues(alpha: 0.88);
            }
            return qy.inkBtn;
          }),
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? qy.disFg : qy.onInkBtn,
          ),
          textStyle: WidgetStatePropertyAll(
            text.labelLarge?.copyWith(
              fontSize: 14,
              fontWeight: FontWeight.w600,
            ),
          ),
        ),
      ),
      elevatedButtonTheme: ElevatedButtonThemeData(
        style: AppControlStyle.medium.copyWith(
          backgroundColor: WidgetStatePropertyAll(qy.surface),
          foregroundColor: WidgetStatePropertyAll(qy.ink),
          side: WidgetStatePropertyAll(BorderSide(color: qy.line)),
          elevation: const WidgetStatePropertyAll(0),
          textStyle: WidgetStatePropertyAll(text.labelLarge),
        ),
      ),
      outlinedButtonTheme: OutlinedButtonThemeData(
        style: AppControlStyle.compact.copyWith(
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? qy.disFg : qy.ink,
          ),
          side: WidgetStateProperty.resolveWith(
            (states) => BorderSide(
              color: states.contains(WidgetState.disabled)
                  ? qy.line
                  : qy.outline,
            ),
          ),
          textStyle: WidgetStatePropertyAll(text.labelLarge),
        ),
      ),
      textButtonTheme: TextButtonThemeData(
        style: AppControlStyle.compact.copyWith(
          foregroundColor: WidgetStateProperty.resolveWith(
            (states) =>
                states.contains(WidgetState.disabled) ? qy.disFg : qy.ink,
          ),
          textStyle: WidgetStatePropertyAll(text.labelLarge),
        ),
      ),
      iconButtonTheme: const IconButtonThemeData(
        style: ButtonStyle(
          minimumSize: WidgetStatePropertyAll(Size(44, 44)),
          padding: WidgetStatePropertyAll(EdgeInsets.all(10)),
          // 不在主题级强写 foregroundColor，以免覆盖 IconButton.filled 的 onPrimary 导致浅/深色对比度不足。
          shape: WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadius.controlAll),
          ),
          animationDuration: AppMotion.effects,
        ),
      ),
      segmentedButtonTheme: SegmentedButtonThemeData(
        style: AppControlStyle.compact.copyWith(
          textStyle: WidgetStatePropertyAll(text.labelLarge),
          side: WidgetStatePropertyAll(BorderSide(color: qy.line)),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadius.controlAll),
          ),
          backgroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return qy.disBg;
            return states.contains(WidgetState.selected)
                ? qy.surface
                : qy.track;
          }),
          foregroundColor: WidgetStateProperty.resolveWith((states) {
            if (states.contains(WidgetState.disabled)) return qy.disFg;
            return states.contains(WidgetState.selected) ? qy.ink : qy.ink2;
          }),
        ),
      ),
      sliderTheme: SliderThemeData(
        trackHeight: 4,
        activeTrackColor: qy.accent,
        inactiveTrackColor: qy.track,
        thumbColor: qy.accent,
        overlayColor: qy.haloAlpha,
        activeTickMarkColor: qy.onAccent,
        inactiveTickMarkColor: qy.outline,
        valueIndicatorColor: qy.inkBtn,
        valueIndicatorTextStyle: text.labelMedium?.copyWith(color: qy.onInkBtn),
      ),
      chipTheme: ChipThemeData(
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
        side: BorderSide(color: qy.outline),
        backgroundColor: Colors.transparent,
        selectedColor: qy.track,
        secondarySelectedColor: qy.track,
        checkmarkColor: qy.ink,
        labelStyle: text.labelMedium?.copyWith(color: qy.ink3),
        secondaryLabelStyle: text.labelMedium?.copyWith(color: qy.ink),
        labelPadding: const EdgeInsets.symmetric(horizontal: AppSpacing.s),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      ),
      menuTheme: MenuThemeData(
        style: MenuStyle(
          backgroundColor: WidgetStatePropertyAll(qy.surface),
          surfaceTintColor: const WidgetStatePropertyAll(Colors.transparent),
          shadowColor: WidgetStatePropertyAll(qy.shadow),
          shape: WidgetStatePropertyAll(menuShape),
          elevation: const WidgetStatePropertyAll(6),
          padding: const WidgetStatePropertyAll(EdgeInsets.all(6)),
        ),
      ),
      menuButtonTheme: MenuButtonThemeData(
        style: ButtonStyle(
          minimumSize: const WidgetStatePropertyAll(Size(48, 44)),
          textStyle: WidgetStatePropertyAll(text.bodyMedium),
          foregroundColor: WidgetStatePropertyAll(qy.ink),
          shape: const WidgetStatePropertyAll(
            RoundedRectangleBorder(borderRadius: AppRadius.innerAll),
          ),
          animationDuration: AppMotion.effects,
        ),
      ),
      popupMenuTheme: PopupMenuThemeData(
        color: qy.surface,
        surfaceTintColor: Colors.transparent,
        shadowColor: qy.shadow,
        shape: menuShape,
        elevation: 6,
        labelTextStyle: WidgetStatePropertyAll(text.bodyMedium),
      ),
      floatingActionButtonTheme: FloatingActionButtonThemeData(
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.controlAll),
        backgroundColor: qy.inkBtn,
        foregroundColor: qy.onInkBtn,
        elevation: 0,
        highlightElevation: 0,
      ),
      snackBarTheme: SnackBarThemeData(
        behavior: SnackBarBehavior.floating,
        shape: const RoundedRectangleBorder(borderRadius: AppRadius.controlAll),
        backgroundColor: qy.snackBg,
        contentTextStyle: text.bodyMedium?.copyWith(
          color: qy.snackFg,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        actionTextColor: qy.snackFg,
        showCloseIcon: true,
        closeIconColor: qy.snackFg,
        elevation: 0,
        insetPadding: const EdgeInsets.all(AppSpacing.l),
      ),
      drawerTheme: DrawerThemeData(
        backgroundColor: qy.surface,
        scrimColor: qy.scrim,
        surfaceTintColor: Colors.transparent,
        elevation: 0,
        width: 316,
        shape: const RoundedRectangleBorder(
          borderRadius: BorderRadius.horizontal(
            right: Radius.circular(AppRadius.sheet),
          ),
        ),
      ),
      tooltipTheme: TooltipThemeData(
        decoration: BoxDecoration(
          color: qy.inkBtn,
          borderRadius: AppRadius.tagAll,
        ),
        textStyle: text.bodySmall?.copyWith(color: qy.onInkBtn),
        padding: const EdgeInsets.symmetric(
          horizontal: AppSpacing.m,
          vertical: AppSpacing.s,
        ),
      ),
    );
  }
}
