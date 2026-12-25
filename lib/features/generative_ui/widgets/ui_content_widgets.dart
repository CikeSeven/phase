import 'dart:io';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/external_web_link.dart';
import '../../../core/widgets/app_media_preview_route.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/highlighted_code_text.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/attachment.dart';
import '../../chat/chat_code_highlighter.dart';
import '../../chat/chat_markdown.dart';
import '../engine/ui_parser.dart';
import '../models/ui_node.dart';
import '../state/ui_block_controller.dart';
import 'ui_color_resolver.dart';
import 'ui_node_renderer.dart';

/// 内容与展示类组件渲染器：`Text`、`Stat`、`Markdown`、`Math`、`Code`、`Badge`、
/// `Icon`、`ColorPreview`、`Progress`、`Sparkline`、`KeyValue`、`Link`、`Image`、`Gallery`。
class UiContentNodeWidget extends StatelessWidget {
  const UiContentNodeWidget({
    required this.node,
    required this.controller,
    this.attachments = const {},
    this.extraScope = const {},
    super.key,
  });

  final UiNode node;
  final UiBlockController controller;
  final Map<String, Attachment> attachments;
  final Map<String, Object?> extraScope;

  @override
  Widget build(BuildContext context) {
    return uiGuardBuild(
      context,
      () => _buildContent(context),
      controller: controller,
      node: node,
    );
  }

  String _evalAttrOrTextContent(UiAttrValue? attr, {String fallback = ''}) {
    if (attr != null) {
      return controller.evalString(attr, fallback: fallback, extra: extraScope);
    }
    final rawText = node.textContent;
    if (rawText == null || rawText.isEmpty) return fallback;
    if (rawText.contains('{')) {
      return controller.evalString(
        UiParser.parseTemplateAttr(rawText),
        fallback: rawText,
        extra: extraScope,
      );
    }
    return rawText;
  }

  Widget _buildContent(BuildContext context) {
    final qy = context.qy;
    switch (node.type) {
      case 'Text':
        return _buildText(context, qy);
      case 'Stat':
        return _buildStat(context, qy);
      case 'Markdown':
        return _buildMarkdown(context, qy);
      case 'Math':
        return _buildMath(context, qy);
      case 'Code':
        return _buildCode(context, qy);
      case 'Badge':
        return _buildBadge(context, qy);
      case 'Icon':
        return _buildIcon(qy);
      case 'ColorPreview':
        return _buildColorPreview(context, qy);
      case 'Progress':
        return _buildProgress(qy);
      case 'Sparkline':
        return _buildSparkline(qy);
      case 'KeyValue':
        return _buildKeyValue(qy);
      case 'Link':
        return _buildLink(context, qy);
      case 'Image':
        return _buildImage(context, qy);
      case 'Gallery':
        return _buildGallery(context, qy);
      default:
        return const SizedBox.shrink();
    }
  }

  Widget _buildText(BuildContext context, QiaoyueColors qy) {
    final raw = _evalAttrOrTextContent(node.attr('value') ?? node.attr('text'));
    final unit = controller
        .evalString(node.attr('unit'), extra: extraScope)
        .trim();
    final displayText = unit.isEmpty
        ? raw
        : '$raw${unit == '%' || unit == '°' ? '' : ' '}$unit';
    final variant = (node.literalString('variant') ?? 'body')
        .trim()
        .toLowerCase();
    final customColor =
        UiColorResolver.resolveTone(
          controller.evalString(node.attr('tone'), extra: extraScope),
          qy,
        ) ??
        UiColorResolver.resolve(
          controller.evalString(node.attr('color'), extra: extraScope),
          qy,
        );
    final align = switch (node.literalString('align')?.toLowerCase()) {
      'center' => TextAlign.center,
      'right' || 'end' => TextAlign.end,
      _ => TextAlign.start,
    };
    final mono = controller.evalBool(node.attr('mono'), extra: extraScope);
    final bold = controller.evalBool(node.attr('bold'), extra: extraScope);
    final maxLines = node.literalNum('maxLines')?.round();

    var style = switch (variant) {
      'title' => QiaoyueTypography.serif(
        fontSize: 16,
        height: 24,
        color: customColor ?? qy.ink,
      ),
      'heading' || 'subtitle' => TextStyle(
        fontSize: 15,
        height: 22 / 15,
        fontWeight: FontWeight.w600,
        color: customColor ?? qy.ink,
      ),
      'stat' => QiaoyueTypography.mono(
        fontSize: 20,
        height: 26,
        fontWeight: FontWeight.w600,
        color: customColor ?? qy.ink,
      ),
      'label' => TextStyle(
        fontSize: 13,
        height: 18 / 13,
        fontWeight: FontWeight.w500,
        color: customColor ?? qy.ink2,
      ),
      'caption' || 'muted' => TextStyle(
        fontSize: 12,
        height: 18 / 12,
        color: customColor ?? qy.ink2,
      ),
      'mono' => QiaoyueTypography.mono(
        fontSize: 12,
        height: 18,
        color: customColor ?? qy.ink,
      ),
      _ => TextStyle(
        fontSize: 14,
        height: 21 / 14,
        color: customColor ?? qy.ink,
      ),
    };
    if (mono && variant != 'mono' && variant != 'stat') {
      final fs = style.fontSize ?? 14;
      style = QiaoyueTypography.mono(
        fontSize: fs,
        height: fs * (style.height ?? 1.5),
        fontWeight: bold
            ? FontWeight.w600
            : (style.fontWeight ?? FontWeight.w400),
        color: style.color ?? qy.ink,
      );
    } else if (bold) {
      style = style.copyWith(fontWeight: FontWeight.w600);
    }

    return Text(
      displayText,
      style: style,
      textAlign: align,
      maxLines: maxLines != null && maxLines > 0 ? maxLines : null,
      overflow: maxLines != null && maxLines > 0 ? TextOverflow.ellipsis : null,
    );
  }

  Widget _buildStat(BuildContext context, QiaoyueColors qy) {
    final label = controller.evalString(node.attr('label'), extra: extraScope);
    final value = controller.evalString(
      node.attr('value'),
      fallback: '—',
      extra: extraScope,
    );
    final unit = controller.evalString(node.attr('unit'), extra: extraScope);
    final delta = controller.evalString(node.attr('delta'), extra: extraScope);
    final toneStr = controller.evalString(node.attr('tone'), extra: extraScope);
    final toneColor =
        UiColorResolver.resolveTone(toneStr, qy) ??
        UiColorResolver.resolve(
          controller.evalString(node.attr('color'), extra: extraScope),
          qy,
        );
    final deltaTone = (controller.evalString(
      node.attr('deltaTone'),
      extra: extraScope,
    )).trim().toLowerCase();
    final compact = controller.evalBool(
      node.attr('compact'),
      extra: extraScope,
    );
    final filled = controller.evalBool(node.attr('filled'), extra: extraScope);
    final emphasis =
        node.literalBool('emphasis') ||
        node.literalString('size')?.toLowerCase() == 'lg';

    final deltaColor = switch (deltaTone) {
      'up' || 'positive' || 'ready' || 'success' => qy.ready,
      'down' || 'negative' || 'err' || 'error' || 'warning' => qy.err,
      _ =>
        delta.startsWith('+')
            ? qy.ready
            : (delta.startsWith('-') ? qy.err : (toneColor ?? qy.ink2)),
    };

    final body = Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty)
          Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              fontSize: compact ? 11 : 12,
              height: (compact ? 15 : 17) / (compact ? 11 : 12),
              color: qy.ink2,
            ),
          ),
        SizedBox(height: compact ? 1 : 2),
        Row(
          crossAxisAlignment: CrossAxisAlignment.baseline,
          textBaseline: TextBaseline.alphabetic,
          mainAxisSize: MainAxisSize.min,
          children: [
            Flexible(
              child: Text(
                value,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: QiaoyueTypography.mono(
                  fontSize: emphasis ? 24 : (compact ? 16 : 18),
                  height: emphasis ? 30 : (compact ? 21 : 24),
                  fontWeight: FontWeight.w600,
                  color: toneColor ?? qy.ink,
                ),
              ),
            ),
            if (unit.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(
                unit,
                style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
              ),
            ],
          ],
        ),
        if (delta.isNotEmpty) ...[
          const SizedBox(height: 2),
          Text(
            delta,
            style: QiaoyueTypography.mono(
              fontSize: 11,
              height: 16,
              color: deltaColor,
            ),
          ),
        ],
      ],
    );

    if (!filled) return body;
    return Container(
      padding: EdgeInsets.symmetric(
        horizontal: compact ? 10 : 12,
        vertical: compact ? 8 : 10,
      ),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      child: body,
    );
  }

  Widget _buildMarkdown(BuildContext context, QiaoyueColors qy) {
    final text = _evalAttrOrTextContent(
      node.attr('content') ?? node.attr('value'),
    );
    if (text.trim().isEmpty) return const SizedBox.shrink();
    return ChatMarkdown(text: text, textColor: qy.ink);
  }

  Widget _buildMath(BuildContext context, QiaoyueColors qy) {
    final expr = controller
        .evalString(
          node.attr('tex') ?? node.attr('value') ?? node.attr('expr'),
          fallback: node.textContent ?? '',
          extra: extraScope,
        )
        .trim();
    if (expr.isEmpty) return const SizedBox.shrink();
    final display = controller.evalBool(
      node.attr('display') ?? node.attr('block'),
      fallback: true,
      extra: extraScope,
    );
    final caption = controller
        .evalString(node.attr('caption'), extra: extraScope)
        .trim();
    final wrapped = expr.startsWith(r'$')
        ? expr
        : (display ? '\$\$\n$expr\n\$\$' : '\$$expr\$');
    final formula = ChatMarkdown(text: wrapped, textColor: qy.ink);
    if (caption.isEmpty) return formula;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        formula,
        const SizedBox(height: 4),
        Text(
          caption,
          style: TextStyle(fontSize: 11, height: 16 / 11, color: qy.ink2),
        ),
      ],
    );
  }

  Widget _buildCode(BuildContext context, QiaoyueColors qy) {
    final code = controller.evalString(
      node.attr('code') ?? node.attr('value'),
      fallback: node.textContent ?? '',
      extra: extraScope,
    );
    final lang =
        node.literalString('language') ?? node.literalString('lang') ?? '';
    final copyable = controller.evalBool(
      node.attr('copyable'),
      fallback: true,
      extra: extraScope,
    );
    final style = QiaoyueTypography.mono(
      fontSize: 12,
      height: 19,
      color: qy.ink,
    );
    final parsed = ChatCodeHighlighter.parse(code, lang);
    final span = ChatCodeHighlighter.render(context, parsed, code, style);

    return Container(
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
            child: Row(
              children: [
                Text(
                  lang.isEmpty ? '代码' : lang,
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 16,
                    color: qy.ink2,
                  ),
                ),
                const Spacer(),
                if (copyable)
                  InkWell(
                    borderRadius: BorderRadius.circular(6),
                    onTap: () {
                      Clipboard.setData(ClipboardData(text: code));
                      ScaffoldMessenger.of(context).showSnackBar(
                        buildAppSnackBar(content: const Text('已复制代码')),
                      );
                    },
                    child: Padding(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 6,
                        vertical: 2,
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          QiaoyueIcon(
                            QiaoyueIcons.copy,
                            size: 12,
                            color: qy.ink2,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            '复制',
                            style: TextStyle(
                              fontSize: 11,
                              height: 16 / 11,
                              color: qy.ink2,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.all(10),
            child: HighlightedCodeText(
              code,
              highlightSpan: span,
              style: style,
              softWrap: false,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBadge(BuildContext context, QiaoyueColors qy) {
    final label = _evalAttrOrTextContent(
      node.attr('label') ?? node.attr('text') ?? node.attr('value'),
    );
    final tone = (controller.evalString(
      node.attr('tone'),
      extra: extraScope,
    )).trim().toLowerCase();
    final dot = controller.evalBool(node.attr('dot'), extra: extraScope);
    final (bg, fg, border) = switch (tone) {
      'ready' ||
      'success' ||
      'positive' ||
      'ok' => (qy.readyBg, qy.ready, Colors.transparent),
      'warning' ||
      'error' ||
      'err' ||
      'danger' ||
      'negative' => (qy.errBg, qy.err, qy.errBorder),
      'accent' || 'live' => (qy.halo, qy.accent, Colors.transparent),
      'ink' => (qy.ink, qy.onInkBtn, Colors.transparent),
      _ => (qy.tag, qy.ink3, Colors.transparent),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: bg,
        borderRadius: BorderRadius.circular(6),
        border: border == Colors.transparent ? null : Border.all(color: border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (dot) ...[
            Container(
              width: 6,
              height: 6,
              decoration: BoxDecoration(color: fg, shape: BoxShape.circle),
            ),
            const SizedBox(width: 5),
          ],
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 11,
                height: 15 / 11,
                fontWeight: FontWeight.w600,
                color: fg,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildIcon(QiaoyueColors qy) {
    final name = controller.evalString(node.attr('name'), extra: extraScope);
    final size =
        (controller.evalNum(node.attr('size'), extra: extraScope) ?? 16).clamp(
          12.0,
          32.0,
        );
    final color =
        UiColorResolver.resolveTone(
          controller.evalString(node.attr('tone'), extra: extraScope),
          qy,
        ) ??
        UiColorResolver.resolve(
          controller.evalString(node.attr('color'), extra: extraScope),
          qy,
        ) ??
        qy.ink;
    return QiaoyueIcon(UiIconResolver.resolve(name), size: size, color: color);
  }

  Widget _buildColorPreview(BuildContext context, QiaoyueColors qy) {
    final raw = controller.evalString(
      node.attr('color') ?? node.attr('value'),
      fallback: '#3C61A7',
      extra: extraScope,
    );
    final label = controller.evalString(node.attr('label'), extra: extraScope);
    final subtitle = controller.evalString(
      node.attr('subtitle'),
      extra: extraScope,
    );
    final swatchSize =
        (controller.evalNum(node.attr('size'), extra: extraScope) ?? 24).clamp(
          16.0,
          48.0,
        );
    final showHex = controller.evalBool(
      node.attr('showHex'),
      fallback: true,
      extra: extraScope,
    );
    final resolved = UiColorResolver.resolve(raw, qy) ?? qy.chart1;

    return InkWell(
      borderRadius: AppRadius.innerAll,
      onTap: () {
        Clipboard.setData(ClipboardData(text: raw));
        ScaffoldMessenger.of(context)
            .showSnackBar(buildAppSnackBar(content: Text('已复制 $raw')));
      },
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: qy.code,
          borderRadius: AppRadius.innerAll,
          border: Border.all(color: qy.line),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: swatchSize,
              height: swatchSize,
              decoration: BoxDecoration(
                color: resolved,
                borderRadius: BorderRadius.circular(6),
                border: Border.all(color: qy.line),
              ),
            ),
            const SizedBox(width: 8),
            Flexible(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  if (label.isNotEmpty)
                    Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 16 / 12,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                  if (subtitle.isNotEmpty)
                    Text(
                      subtitle,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 11,
                        height: 15 / 11,
                        color: qy.ink2,
                      ),
                    ),
                  if (showHex)
                    Text(
                      raw,
                      style: QiaoyueTypography.mono(
                        fontSize: 11,
                        height: 16,
                        color: qy.ink2,
                      ),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProgress(QiaoyueColors qy) {
    final value =
        controller.evalNum(node.attr('value'), extra: extraScope) ?? 0;
    final max = (controller.evalNum(node.attr('max'), extra: extraScope) ?? 100)
        .clamp(0.0001, double.infinity);
    final frac = (value / max).clamp(0.0, 1.0);
    final threshold = controller.evalNum(
      node.attr('threshold'),
      extra: extraScope,
    );
    final label = controller.evalString(node.attr('label'), extra: extraScope);
    final showValue = controller.evalBool(
      node.attr('showValue'),
      fallback: true,
      extra: extraScope,
    );
    final statusLabel = controller
        .evalString(node.attr('statusLabel'), extra: extraScope)
        .trim();
    final valueLabel = controller.evalString(
      node.attr('valueLabel'),
      fallback: '${(frac * 100).round()}%',
      extra: extraScope,
    );
    final barHeight =
        (controller.evalNum(node.attr('height'), extra: extraScope) ?? 8.0)
            .clamp(4.0, 16.0);
    final customBar =
        UiColorResolver.resolveTone(
          controller.evalString(node.attr('tone'), extra: extraScope),
          qy,
        ) ??
        UiColorResolver.resolve(
          controller.evalString(node.attr('color'), extra: extraScope),
          qy,
        );
    // 规范 02：默认使用 ink 填充，超阈值可选 err 提醒，不抢茜色
    final barColor =
        customBar ??
        ((threshold != null && value > threshold) ? qy.err : qy.ink);
    final trailingText = [
      if (statusLabel.isNotEmpty) statusLabel,
      if (showValue && valueLabel.isNotEmpty) valueLabel,
    ].join(' · ');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        if (label.isNotEmpty || trailingText.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Row(
              children: [
                if (label.isNotEmpty)
                  Expanded(
                    child: Text(
                      label,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12,
                        height: 17 / 12,
                        color: qy.ink2,
                      ),
                    ),
                  )
                else
                  const Spacer(),
                if (trailingText.isNotEmpty)
                  Text(
                    trailingText,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 17,
                      fontWeight: FontWeight.w600,
                      color: customBar ?? qy.ink,
                    ),
                  ),
              ],
            ),
          ),
        LayoutBuilder(
          builder: (context, constraints) {
            final w = constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : 200.0;
            final radius = BorderRadius.circular(barHeight / 2);
            return SizedBox(
              height: barHeight,
              child: Stack(
                clipBehavior: Clip.none,
                children: [
                  Positioned.fill(
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: qy.track,
                        borderRadius: radius,
                      ),
                    ),
                  ),
                  FractionallySizedBox(
                    widthFactor: frac,
                    heightFactor: 1,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: barColor,
                        borderRadius: radius,
                      ),
                    ),
                  ),
                  if (threshold != null)
                    Positioned(
                      left: (w * (threshold / max).clamp(0.0, 1.0) - 1).clamp(
                        0.0,
                        w - 2,
                      ),
                      top: -2,
                      bottom: -2,
                      child: Container(width: 2, color: qy.ink2),
                    ),
                ],
              ),
            );
          },
        ),
      ],
    );
  }

  Widget _buildSparkline(QiaoyueColors qy) {
    final raw = controller.evalAttr(
      node.attr('data') ?? node.attr('values'),
      extra: extraScope,
    );
    final vals = <double>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is num && item.isFinite) {
          vals.add(item.toDouble());
        } else if (item is String) {
          final parsed = double.tryParse(item.trim());
          if (parsed != null && parsed.isFinite) vals.add(parsed);
        }
      }
    } else if (raw is String && raw.trim().isNotEmpty) {
      for (final seg in raw.split(',')) {
        final parsed = double.tryParse(seg.trim());
        if (parsed != null && parsed.isFinite) vals.add(parsed);
      }
    }
    final width = (node.literalNum('width') ?? 84).clamp(40.0, 280.0);
    final height = (node.literalNum('height') ?? 24).clamp(16.0, 64.0);
    final showEnd = controller.evalBool(
      node.attr('showEnd'),
      fallback: true,
      extra: extraScope,
    );
    final color =
        UiColorResolver.resolve(
          controller.evalString(node.attr('color'), extra: extraScope),
          qy,
        ) ??
        qy.chart1;

    return SizedBox(
      width: width,
      height: height,
      child: CustomPaint(
        painter: _SparklinePainter(
          values: vals,
          color: color,
          showEnd: showEnd,
        ),
      ),
    );
  }

  Widget _buildKeyValue(QiaoyueColors qy) {
    final raw = controller.evalAttr(
      node.attr('items') ?? node.attr('data'),
      extra: extraScope,
    );
    final unit = controller
        .evalString(node.attr('unit'), extra: extraScope)
        .trim();
    final mono = controller.evalBool(
      node.attr('mono'),
      fallback: true,
      extra: extraScope,
    );
    final toneColor = UiColorResolver.resolveTone(
      controller.evalString(node.attr('tone'), extra: extraScope),
      qy,
    );

    String appendUnit(String v) {
      if (unit.isEmpty || v.isEmpty) return v;
      final sep = unit == '%' || unit == '°' ? '' : ' ';
      return '$v$sep$unit';
    }

    final entries = <({String k, String v, String from})>[];
    if (raw is List) {
      for (final item in raw) {
        if (item is Map) {
          final k = (item['label'] ?? item['key'] ?? item['name'] ?? '')
              .toString();
          final v = UiBlockController.formatValue(item['value']);
          final from = UiBlockController.formatValue(item['from']);
          if (k.isNotEmpty) {
            entries.add((k: k, v: appendUnit(v), from: appendUnit(from)));
          }
        }
      }
    } else if (raw is Map) {
      for (final e in raw.entries) {
        entries.add((
          k: e.key.toString(),
          v: appendUnit(UiBlockController.formatValue(e.value)),
          from: '',
        ));
      }
    } else {
      final k = controller.evalString(
        node.attr('label') ?? node.attr('key'),
        extra: extraScope,
      );
      final v = controller.evalString(node.attr('value'), extra: extraScope);
      final from = controller.evalString(node.attr('from'), extra: extraScope);
      if (k.isNotEmpty || v.isNotEmpty) {
        entries.add((k: k, v: appendUnit(v), from: appendUnit(from)));
      }
    }

    final valStyle = mono
        ? QiaoyueTypography.mono(
            fontSize: 13,
            height: 18,
            fontWeight: toneColor != null ? FontWeight.w600 : FontWeight.w400,
            color: toneColor ?? qy.ink,
          )
        : TextStyle(
            fontSize: 13,
            height: 18 / 13,
            fontWeight: toneColor != null ? FontWeight.w600 : FontWeight.w400,
            color: toneColor ?? qy.ink,
          );
    final fromStyle = mono
        ? QiaoyueTypography.mono(fontSize: 12, height: 18, color: qy.ink2)
        : TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2);

    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (var i = 0; i < entries.length; i++) ...[
          if (i > 0) const QiaoyueDashedDivider(),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 2,
                  child: Text(
                    entries[i].k,
                    style: TextStyle(
                      fontSize: 13,
                      height: 18 / 13,
                      color: qy.ink2,
                    ),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  flex: 3,
                  child: entries[i].from.isEmpty
                      ? Text(
                          entries[i].v,
                          textAlign: TextAlign.end,
                          style: valStyle,
                        )
                      : Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(text: entries[i].from, style: fromStyle),
                              TextSpan(text: ' → ', style: fromStyle),
                              TextSpan(text: entries[i].v, style: valStyle),
                            ],
                          ),
                          textAlign: TextAlign.end,
                        ),
                ),
              ],
            ),
          ),
        ],
      ],
    );
  }

  Widget _buildLink(BuildContext context, QiaoyueColors qy) {
    final href = controller
        .evalString(node.attr('href') ?? node.attr('url'), extra: extraScope)
        .trim();
    final label = _evalAttrOrTextContent(
      node.attr('label') ?? node.attr('text'),
      fallback: href,
    );
    final description = controller
        .evalString(node.attr('description'), extra: extraScope)
        .trim();
    final uri = Uri.tryParse(href);
    final allowed =
        uri != null &&
        (uri.scheme == 'http' || uri.scheme == 'https') &&
        uri.host.isNotEmpty;

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: allowed ? () => openExternalWebLink(context, href) : null,
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 4, horizontal: 2),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Flexible(
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      fontSize: 13,
                      height: 19 / 13,
                      fontWeight: FontWeight.w500,
                      color: allowed ? qy.ink : qy.disFg,
                      decoration: TextDecoration.underline,
                      decorationColor: qy.outline,
                    ),
                  ),
                ),
                if (allowed) ...[
                  const SizedBox(width: 4),
                  Text(
                    uri.host,
                    style: QiaoyueTypography.mono(
                      fontSize: 11,
                      height: 16,
                      color: qy.ink2,
                    ),
                  ),
                  const SizedBox(width: 3),
                  QiaoyueIcon(
                    QiaoyueIcons.externalOpen,
                    size: 12,
                    color: qy.ink2,
                  ),
                ],
              ],
            ),
            if (description.isNotEmpty) ...[
              const SizedBox(height: 2),
              Text(
                description,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildImage(BuildContext context, QiaoyueColors qy) {
    final src = controller
        .evalString(
          node.attr('src') ?? node.attr('artifactId'),
          extra: extraScope,
        )
        .trim();
    final caption = controller.evalString(
      node.attr('caption') ?? node.attr('alt'),
      extra: extraScope,
    );
    final ratio = _parseAspectRatio(
      controller.evalString(node.attr('aspectRatio'), extra: extraScope),
    );
    final att = _resolveAuthorizedAttachment(src);
    if (att == null || !File(att.localPath).existsSync()) {
      return _missingImageBox(qy, caption.isEmpty ? '图片不可用' : caption);
    }

    final file = File(att.localPath);
    Widget preview = ClipRRect(
      borderRadius: AppRadius.innerAll,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxHeight: 240),
        child: Image.file(file, fit: BoxFit.cover),
      ),
    );
    if (ratio != null) {
      preview = ClipRRect(
        borderRadius: AppRadius.innerAll,
        child: AspectRatio(
          aspectRatio: ratio,
          child: Image.file(file, fit: BoxFit.cover),
        ),
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: [
        GestureDetector(
          onTap: () => showAppMediaPreview(
            context: context,
            builder: (_) => Scaffold(
              backgroundColor: Colors.black,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                foregroundColor: Colors.white,
                title: Text(caption.isEmpty ? att.name : caption),
              ),
              body: Center(child: InteractiveViewer(child: Image.file(file))),
            ),
          ),
          child: preview,
        ),
        if (caption.isNotEmpty) ...[
          const SizedBox(height: 6),
          Text(
            caption,
            style: TextStyle(fontSize: 11, height: 16 / 11, color: qy.ink2),
          ),
        ],
      ],
    );
  }

  static double? _parseAspectRatio(String raw) {
    final t = raw.trim();
    if (t.isEmpty) return null;
    if (t.contains(':')) {
      final parts = t.split(':');
      if (parts.length == 2) {
        final a = double.tryParse(parts[0].trim());
        final b = double.tryParse(parts[1].trim());
        if (a != null && b != null && a > 0 && b > 0) {
          return (a / b).clamp(0.4, 3.0);
        }
      }
      return null;
    }
    final v = double.tryParse(t);
    return v != null && v > 0 ? v.clamp(0.4, 3.0) : null;
  }

  Widget _buildGallery(BuildContext context, QiaoyueColors qy) {
    final raw = controller.evalAttr(node.attr('items'), extra: extraScope);
    final ids = <String>[
      if (raw is List)
        for (final x in raw)
          if (x is String)
            x
          else if (x is Map && (x['src'] ?? x['artifactId']) != null)
            (x['src'] ?? x['artifactId']).toString(),
    ];
    final files = <File>[
      for (final id in ids)
        if (_resolveAuthorizedAttachment(id) case final att?
            when File(att.localPath).existsSync())
          File(att.localPath),
    ];
    if (files.isEmpty) {
      return _missingImageBox(qy, '暂无可用图片产物');
    }
    return SizedBox(
      height: 116,
      child: ListView.separated(
        scrollDirection: Axis.horizontal,
        itemCount: files.length,
        separatorBuilder: (_, _) => const SizedBox(width: 8),
        itemBuilder: (context, index) => GestureDetector(
          onTap: () => showAppMediaPreview(
            context: context,
            builder: (_) => Scaffold(
              backgroundColor: Colors.black,
              appBar: AppBar(
                backgroundColor: Colors.transparent,
                foregroundColor: Colors.white,
              ),
              body: Center(
                child: InteractiveViewer(child: Image.file(files[index])),
              ),
            ),
          ),
          child: ClipRRect(
            borderRadius: AppRadius.innerAll,
            child: Image.file(
              files[index],
              width: 116,
              height: 116,
              fit: BoxFit.cover,
            ),
          ),
        ),
      ),
    );
  }

  /// 仅允许访问当前会话已授权的本地附件或工具产物，绝不自动加载外链 URL。
  Attachment? _resolveAuthorizedAttachment(String src) {
    if (src.isEmpty) return null;
    final cleanId = src.startsWith('artifact:') ? src.substring(9) : src;
    if (attachments.containsKey(cleanId)) return attachments[cleanId];
    for (final att in attachments.values) {
      if (att.name == cleanId) return att;
    }
    return null;
  }

  Widget _missingImageBox(QiaoyueColors qy, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 14, horizontal: 12),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      child: Row(
        children: [
          QiaoyueIcon(QiaoyueIcons.imageOff, size: 16, color: qy.ink2),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              label,
              style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
            ),
          ),
        ],
      ),
    );
  }
}

class _SparklinePainter extends CustomPainter {
  const _SparklinePainter({
    required this.values,
    required this.color,
    this.showEnd = true,
  });

  final List<double> values;
  final Color color;
  final bool showEnd;

  @override
  void paint(Canvas canvas, Size size) {
    if (values.length < 2) return;
    var minV = values.first;
    var maxV = values.first;
    for (final v in values) {
      if (v < minV) minV = v;
      if (v > maxV) maxV = v;
    }
    final range = (maxV - minV).abs() < 1e-9 ? 1.0 : (maxV - minV);
    final padY = 4.0;
    final plotH = math.max(1.0, size.height - padY * 2);
    final path = Path();
    Offset? last;
    for (var i = 0; i < values.length; i++) {
      final x = (size.width - 6) * (i / (values.length - 1)) + 3;
      final y = padY + plotH * (1 - (values[i] - minV) / range);
      final pt = Offset(x, y);
      if (i == 0) {
        path.moveTo(x, y);
      } else {
        path.lineTo(x, y);
      }
      last = pt;
    }
    canvas.drawPath(
      path,
      Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.6
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
    if (showEnd && last != null) {
      canvas.drawCircle(last, 2.5, Paint()..color = color);
    }
  }

  @override
  bool shouldRepaint(_SparklinePainter old) =>
      old.values != values || old.color != color || old.showEnd != showEnd;
}
