import 'package:flutter/material.dart';

/// 语义扩展色：与巧月风格（苔 / 赭 / 茜）对齐，保持既有扩展接口兼容。
@immutable
class BrandColors extends ThemeExtension<BrandColors> {
  const BrandColors({
    required this.gold,
    required this.onGold,
    required this.goldContainer,
    required this.onGoldContainer,
    this.teal = const Color(0xFF2F5A2E),
    this.onTeal = const Color(0xFFFFFCF6),
    this.tealContainer = const Color(0xFFE4EEDC),
    this.onTealContainer = const Color(0xFF2F5A2E),
    this.lavender = const Color(0xFFB83A4B),
    this.onLavender = const Color(0xFFFFFFFF),
    this.lavenderContainer = const Color(0xFFF3DCDF),
    this.onLavenderContainer = const Color(0xFFB83A4B),
  });

  final Color gold;
  final Color onGold;
  final Color goldContainer;
  final Color onGoldContainer;
  final Color teal;
  final Color onTeal;
  final Color tealContainer;
  final Color onTealContainer;
  final Color lavender;
  final Color onLavender;
  final Color lavenderContainer;
  final Color onLavenderContainer;

  static const light = BrandColors(
    gold: Color(0xFF9C4F1E),
    onGold: Color(0xFFFFFCF6),
    goldContainer: Color(0xFFF6E3D3),
    onGoldContainer: Color(0xFF9C4F1E),
    teal: Color(0xFF2F5A2E),
    onTeal: Color(0xFFFFFCF6),
    tealContainer: Color(0xFFE4EEDC),
    onTealContainer: Color(0xFF2F5A2E),
    lavender: Color(0xFFB83A4B),
    onLavender: Color(0xFFFFFFFF),
    lavenderContainer: Color(0xFFF3DCDF),
    onLavenderContainer: Color(0xFFB83A4B),
  );

  static const dark = BrandColors(
    gold: Color(0xFFF0A877),
    onGold: Color(0xFF17140F),
    goldContainer: Color(0xFF2E2117),
    onGoldContainer: Color(0xFFF0A877),
    teal: Color(0xFFA9CF9B),
    onTeal: Color(0xFF17140F),
    tealContainer: Color(0xFF1F2A1D),
    onTealContainer: Color(0xFFA9CF9B),
    lavender: Color(0xFFE0707E),
    onLavender: Color(0xFF2A0F14),
    lavenderContainer: Color(0xFF3A2226),
    onLavenderContainer: Color(0xFFE0707E),
  );

  @override
  BrandColors copyWith({
    Color? gold,
    Color? onGold,
    Color? goldContainer,
    Color? onGoldContainer,
    Color? teal,
    Color? onTeal,
    Color? tealContainer,
    Color? onTealContainer,
    Color? lavender,
    Color? onLavender,
    Color? lavenderContainer,
    Color? onLavenderContainer,
  }) {
    return BrandColors(
      gold: gold ?? this.gold,
      onGold: onGold ?? this.onGold,
      goldContainer: goldContainer ?? this.goldContainer,
      onGoldContainer: onGoldContainer ?? this.onGoldContainer,
      teal: teal ?? this.teal,
      onTeal: onTeal ?? this.onTeal,
      tealContainer: tealContainer ?? this.tealContainer,
      onTealContainer: onTealContainer ?? this.onTealContainer,
      lavender: lavender ?? this.lavender,
      onLavender: onLavender ?? this.onLavender,
      lavenderContainer: lavenderContainer ?? this.lavenderContainer,
      onLavenderContainer: onLavenderContainer ?? this.onLavenderContainer,
    );
  }

  @override
  BrandColors lerp(ThemeExtension<BrandColors>? other, double t) {
    if (other is! BrandColors) return this;
    return BrandColors(
      gold: Color.lerp(gold, other.gold, t)!,
      onGold: Color.lerp(onGold, other.onGold, t)!,
      goldContainer: Color.lerp(goldContainer, other.goldContainer, t)!,
      onGoldContainer: Color.lerp(onGoldContainer, other.onGoldContainer, t)!,
      teal: Color.lerp(teal, other.teal, t)!,
      onTeal: Color.lerp(onTeal, other.onTeal, t)!,
      tealContainer: Color.lerp(tealContainer, other.tealContainer, t)!,
      onTealContainer: Color.lerp(onTealContainer, other.onTealContainer, t)!,
      lavender: Color.lerp(lavender, other.lavender, t)!,
      onLavender: Color.lerp(onLavender, other.onLavender, t)!,
      lavenderContainer: Color.lerp(
        lavenderContainer,
        other.lavenderContainer,
        t,
      )!,
      onLavenderContainer: Color.lerp(
        onLavenderContainer,
        other.onLavenderContainer,
        t,
      )!,
    );
  }
}

/// 普通 MaterialApp 未注册扩展时，按当前明暗模式使用完整的后备色组。
extension BrandColorsContext on BuildContext {
  BrandColors get brandColors {
    final theme = Theme.of(this);
    return theme.extension<BrandColors>() ??
        (theme.brightness == Brightness.dark
            ? BrandColors.dark
            : BrandColors.light);
  }
}
