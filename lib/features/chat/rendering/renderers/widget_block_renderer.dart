import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../../../core/theme/app_radius.dart';
import '../../../../core/theme/app_spacing.dart';
import '../../../../core/theme/qiaoyue_colors.dart';
import '../../../../core/widgets/qiaoyue_primitives.dart';
import '../../chat_markdown_scroll_view.dart';
import '../block_ir.dart';
import '../block_renderer.dart';
import '../../../../core/widgets/icons/icons.dart';

/// Pure Flutter native Qiaoyue structured widget card renderer supporting:
/// `metrics`, `steps`, `compare`, and `card` containers with graceful unknown/invalid fallback.
class WidgetBlockRenderer implements BlockRenderer {
  const WidgetBlockRenderer();

  @override
  Widget build(RenderBlock block, BlockRenderContext ctx) {
    final payload = block.payload as WidgetBlockPayload;
    final qy = ctx.colors;

    if (!payload.closed || !payload.valid) {
      return _FallbackWidgetCard(payload: payload, qy: qy);
    }

    final decoded = _tryDecodeObject(payload.propsJson);
    if (decoded == null) {
      return _FallbackWidgetCard(payload: payload, qy: qy);
    }

    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: switch (payload.widgetType) {
        'metrics' => _MetricsWidgetCard(data: decoded, qy: qy),
        'steps' => _StepsWidgetCard(data: decoded, qy: qy),
        'compare' => _CompareWidgetCard(data: decoded, qy: qy),
        'card' => _InfoWidgetCard(data: decoded, qy: qy),
        _ => _FallbackWidgetCard(payload: payload, qy: qy),
      },
    );
  }

  static Map<String, dynamic>? _tryDecodeObject(String raw) {
    if (raw.isEmpty) return null;
    try {
      final v = jsonDecode(raw);
      return v is Map<String, dynamic> ? v : null;
    } catch (_) {
      return null;
    }
  }
}

class _MetricsWidgetCard extends StatelessWidget {
  const _MetricsWidgetCard({required this.data, required this.qy});

  final Map<String, dynamic> data;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    final title = data['title']?.toString();
    final rawItems = data['items'];
    final items = rawItems is List
        ? rawItems.whereType<Map<String, dynamic>>().toList()
        : const <Map<String, dynamic>>[];

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null && title.isNotEmpty) ...[
            Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.gauge, size: 15, color: qy.ink2),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    style: QiaoyueTypography.serif(
                      fontSize: 15,
                      height: 22,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          LayoutBuilder(
            builder: (context, constraints) {
              if (items.isEmpty) return const SizedBox.shrink();
              final availW = constraints.maxWidth.isFinite
                  ? constraints.maxWidth
                  : 320.0;
              const spacing = 8.0;
              final cols = items.length <= 1
                  ? 1
                  : availW >= 540
                  ? math.min(4, items.length)
                  : availW >= 420
                  ? math.min(3, items.length)
                  : 2;
              final rows = <List<Map<String, dynamic>>>[];
              for (var i = 0; i < items.length; i += cols) {
                rows.add(items.sublist(i, math.min(i + cols, items.length)));
              }
              return Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var r = 0; r < rows.length; r++) ...[
                    if (r > 0) const SizedBox(height: spacing),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          for (var c = 0; c < rows[r].length; c++) ...[
                            if (c > 0) const SizedBox(width: spacing),
                            Expanded(child: _buildMetricTile(rows[r][c])),
                          ],
                        ],
                      ),
                    ),
                  ],
                ],
              );
            },
          ),
        ],
      ),
    );
  }

  Widget _buildMetricTile(Map<String, dynamic> item) {
    final deltaRaw = item['delta']?.toString();
    final trend = item['trend']?.toString().trim().toLowerCase();
    final Color deltaColor;
    if (trend == 'flat' ||
        deltaRaw == '0' ||
        deltaRaw == '0%' ||
        deltaRaw == '0.0%') {
      deltaColor = qy.ink2;
    } else if (trend == 'down' ||
        (trend == null && (deltaRaw?.startsWith('-') ?? false))) {
      deltaColor = qy.err;
    } else {
      deltaColor = qy.ready;
    }

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        color: qy.code,
        borderRadius: AppRadius.tagAll,
        border: Border.all(color: qy.line),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            item['label']?.toString() ?? '',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(fontSize: 11.5, height: 16 / 11.5, color: qy.ink2),
          ),
          const SizedBox(height: 4),
          Text(
            item['value']?.toString() ?? '—',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: QiaoyueTypography.mono(
              fontSize: 16,
              height: 22,
              fontWeight: FontWeight.w600,
              color: qy.ink,
            ),
          ),
          if (deltaRaw != null && deltaRaw.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(
              deltaRaw,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: QiaoyueTypography.mono(
                fontSize: 11,
                height: 15,
                color: deltaColor,
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _StepsWidgetCard extends StatelessWidget {
  const _StepsWidgetCard({required this.data, required this.qy});

  final Map<String, dynamic> data;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    final title = data['title']?.toString();
    final rawSteps = data['steps'] ?? data['items'];
    final steps = rawSteps is List ? rawSteps : const <dynamic>[];

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null && title.isNotEmpty) ...[
            Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.list, size: 15, color: qy.ink2),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    style: QiaoyueTypography.serif(
                      fontSize: 15,
                      height: 22,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          for (var i = 0; i < steps.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            _buildStepRow(i, steps[i]),
          ],
        ],
      ),
    );
  }

  Widget _buildStepRow(int index, dynamic raw) {
    final String stepTitle;
    final String? desc;
    final String? status;
    if (raw is Map<String, dynamic>) {
      stepTitle = raw['title']?.toString() ?? '步骤 ${index + 1}';
      desc = raw['detail']?.toString() ?? raw['description']?.toString();
      status = raw['status']?.toString();
    } else {
      stepTitle = raw.toString();
      desc = null;
      status = null;
    }
    final isDone = status == 'done' || status == 'completed';
    final isActive = status == 'active' || status == 'running';
    final badgeBg = isDone ? qy.readyBg : (isActive ? qy.halo : qy.tag);
    final badgeFg = isDone ? qy.ready : (isActive ? qy.accent : qy.ink2);

    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 22,
          height: 22,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: badgeBg,
            borderRadius: BorderRadius.circular(11),
            border: Border.all(color: isActive ? qy.accent : qy.line),
          ),
          child: Text(
            '${index + 1}',
            style: QiaoyueTypography.mono(
              fontSize: 11,
              height: 14,
              fontWeight: FontWeight.w600,
              color: badgeFg,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                stepTitle,
                style: TextStyle(
                  fontSize: 14,
                  height: 20 / 14,
                  fontWeight: FontWeight.w600,
                  color: qy.ink,
                ),
              ),
              if (desc != null && desc.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  desc,
                  style: TextStyle(
                    fontSize: 13,
                    height: 19 / 13,
                    color: qy.ink3,
                  ),
                ),
              ],
            ],
          ),
        ),
      ],
    );
  }
}

class _CompareWidgetCard extends StatelessWidget {
  const _CompareWidgetCard({required this.data, required this.qy});

  final Map<String, dynamic> data;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    final title = data['title']?.toString();
    final rawOptions = data['options'] ?? data['items'];
    final options = rawOptions is List
        ? rawOptions.whereType<Map<String, dynamic>>().toList()
        : const <Map<String, dynamic>>[];

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null && title.isNotEmpty) ...[
            Row(
              children: [
                QiaoyueIcon(QiaoyueIcons.columns, size: 15, color: qy.ink2),
                const SizedBox(width: 6),
                Expanded(
                  child: Text(
                    title,
                    style: QiaoyueTypography.serif(
                      fontSize: 15,
                      height: 22,
                      color: qy.ink,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
          ],
          for (var i = 0; i < options.length; i++) ...[
            if (i > 0) const SizedBox(height: 8),
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: qy.code,
                borderRadius: AppRadius.tagAll,
                border: Border.all(color: qy.line),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    options[i]['name']?.toString() ??
                        options[i]['title']?.toString() ??
                        '方案 ${i + 1}',
                    style: TextStyle(
                      fontSize: 13.5,
                      height: 19 / 13.5,
                      fontWeight: FontWeight.w600,
                      color: qy.ink,
                    ),
                  ),
                  if (options[i]['summary'] != null) ...[
                    const SizedBox(height: 4),
                    Text(
                      options[i]['summary'].toString(),
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 18 / 12.5,
                        color: qy.ink3,
                      ),
                    ),
                  ],
                  if (options[i]['pros'] is List)
                    for (final pro in (options[i]['pros'] as List))
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          '+ $pro',
                          style: TextStyle(fontSize: 12.5, color: qy.ready),
                        ),
                      ),
                  if (options[i]['cons'] is List)
                    for (final con in (options[i]['cons'] as List))
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          '− $con',
                          style: TextStyle(fontSize: 12.5, color: qy.err),
                        ),
                      ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }
}

class _InfoWidgetCard extends StatelessWidget {
  const _InfoWidgetCard({required this.data, required this.qy});

  final Map<String, dynamic> data;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    final title = data['title']?.toString();
    final subtitle = data['subtitle']?.toString();
    final body = data['body']?.toString() ?? data['description']?.toString();
    final fields = data['fields'] is Map<String, dynamic>
        ? (data['fields'] as Map<String, dynamic>)
        : const <String, dynamic>{};

    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.innerAll,
        border: Border.all(color: qy.line),
      ),
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (title != null && title.isNotEmpty)
            Text(
              title,
              style: QiaoyueTypography.serif(
                fontSize: 15.5,
                height: 22,
                color: qy.ink,
              ),
            ),
          if (subtitle != null && subtitle.isNotEmpty) ...[
            const SizedBox(height: 2),
            Text(subtitle, style: TextStyle(fontSize: 12.5, color: qy.ink2)),
          ],
          if (body != null && body.isNotEmpty) ...[
            const SizedBox(height: 6),
            Text(
              body,
              style: TextStyle(
                fontSize: 13.5,
                height: 21 / 13.5,
                color: qy.ink3,
              ),
            ),
          ],
          if (fields.isNotEmpty) ...[
            const SizedBox(height: 8),
            const QiaoyueDashedDivider(),
            const SizedBox(height: 6),
            for (final entry in fields.entries)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 2),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      '${entry.key}：',
                      style: TextStyle(
                        fontSize: 12.5,
                        fontWeight: FontWeight.w600,
                        color: qy.ink2,
                      ),
                    ),
                    Expanded(
                      child: Text(
                        entry.value.toString(),
                        style: TextStyle(fontSize: 12.5, color: qy.ink),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ],
      ),
    );
  }
}

class _FallbackWidgetCard extends StatelessWidget {
  const _FallbackWidgetCard({required this.payload, required this.qy});

  final WidgetBlockPayload payload;
  final QiaoyueColors qy;

  @override
  Widget build(BuildContext context) {
    final lineCount = payload.fallbackText.isEmpty
        ? 0
        : payload.fallbackText.split('\n').length;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: AppSpacing.s),
      child: Material(
        color: qy.code,
        shape: RoundedRectangleBorder(
          borderRadius: AppRadius.innerAll,
          side: BorderSide(color: qy.line),
        ),
        clipBehavior: Clip.antiAlias,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            SelectionContainer.disabled(
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Row(
                  children: [
                    QiaoyueIcon(QiaoyueIcons.widget, size: 14, color: qy.ink2),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        payload.closed
                            ? '容器 · ${payload.widgetType}'
                            : '容器构建中 · ${payload.widgetType} ($lineCount 行)',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                          color: payload.closed ? qy.ink2 : qy.accent,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            if (payload.closed && payload.errorHint != null)
              Container(
                color: qy.errBg,
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 6,
                ),
                child: Text(
                  payload.errorHint!,
                  style: TextStyle(fontSize: 12, color: qy.err),
                ),
              ),
            const QiaoyueDashedDivider(),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: SingleChildScrollView(
                child: ChatMarkdownScrollView(
                  padding: const EdgeInsets.all(10),
                  child: Text(
                    payload.fallbackText,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink3,
                      tabular: false,
                    ),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
