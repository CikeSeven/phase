import 'package:flutter/material.dart';

/// 以高亮 [InlineSpan] 绘制、同时保留 [Text.data] 原文的文本组件。
///
/// 保留原文供无障碍朗读、组件查找与复制语义使用；绘制时接入外层
/// [SelectionArea] 的选区注册，使着色后的代码仍可被选择。
/// 与 [Text] 一致地把 [DefaultTextStyle] 合并到高亮 span 之下：Material 3 排版
/// 默认采用均分行距（`leadingDistribution: even`），若此处缺失，代码列会与
/// 旁边用普通 [Text] 绘制的行号列产生约 2dp 的纵向错位。
class HighlightedCodeText extends Text {
  const HighlightedCodeText(
    super.data, {
    required this.highlightSpan,
    super.key,
    super.style,
    super.softWrap,
    super.strutStyle,
  });

  final InlineSpan highlightSpan;

  @override
  Widget build(BuildContext context) {
    final defaults = DefaultTextStyle.of(context);
    return RichText(
      text: TextSpan(
        style: defaults.style.merge(style),
        children: [highlightSpan],
      ),
      textAlign: textAlign ?? defaults.textAlign ?? TextAlign.start,
      softWrap: softWrap ?? defaults.softWrap,
      strutStyle: strutStyle,
      textHeightBehavior:
          textHeightBehavior ??
          defaults.textHeightBehavior ??
          DefaultTextHeightBehavior.maybeOf(context),
      textScaler: MediaQuery.textScalerOf(context),
      selectionRegistrar: SelectionContainer.maybeOf(context),
      selectionColor: DefaultSelectionStyle.of(context).selectionColor,
    );
  }
}
