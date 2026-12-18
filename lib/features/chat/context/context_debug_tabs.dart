import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/icons/icons.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/model_request_record.dart';
import 'context_budget_governance.dart';
import 'request_debug_snapshot.dart';
import 'request_debug_store.dart';

/// 合并内存与持久化 `model_requests` 中的已发送元数据历史（倒序，最新在前）。
List<DispatchedRequestMetadataView> mergeDispatchedHistory({
  required String conversationId,
  required List<DispatchedRequestMetadataView> inMemory,
  required List<ModelRequestRecord> persistedRecords,
}) {
  final seen = <String>{for (final m in inMemory) m.requestId};
  final merged = List<DispatchedRequestMetadataView>.of(inMemory);
  for (final record in persistedRecords) {
    if (seen.contains(record.id)) continue;
    final raw = record.contextSnapshot['dispatchedDebug'];
    if (raw is! Map) continue;
    final parsed = DispatchedRequestMetadataView.fromPersistedJson(
      Map<String, dynamic>.from(raw),
      conversationId: conversationId,
      usage: record.usage,
    );
    if (parsed != null) {
      seen.add(record.id);
      merged.add(parsed);
    }
  }
  merged.sort((a, b) => b.dispatchedAt.compareTo(a.dispatchedAt));
  return merged;
}

/// 10 类上下文预算分项卡片（本地估算，与服务端真实 Usage 严格分栏）。
class BreakdownCard extends StatelessWidget {
  const BreakdownCard({required this.breakdown, super.key});

  final ContextTokenBreakdown breakdown;

  @override
  Widget build(BuildContext context) {
    return QiaoyueGroupedCard(
      children: [
        for (final item in breakdown.labeledEntries)
          DebugKeyValueRow(label: item.label, value: '≈ ${item.tokens} token'),
        DebugKeyValueRow(
          label: '本地输入小计（1–9 类）',
          value: '≈ ${breakdown.totalInputTokens} token',
        ),
      ],
    );
  }
}

/// 标签页 2：本轮实际发送历史切换与模块顺序/SHA-256 指纹。
class DispatchedRequestsTab extends StatefulWidget {
  const DispatchedRequestsTab({required this.history, super.key});

  final List<DispatchedRequestMetadataView> history;

  @override
  State<DispatchedRequestsTab> createState() => _DispatchedRequestsTabState();
}

class _DispatchedRequestsTabState extends State<DispatchedRequestsTab> {
  int _selectedIndex = 0;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    if (widget.history.isEmpty) {
      return const DebugMutedCard(
        text: '尚无已发送请求记录。发送消息后可按时间切换历史请求快照，配置变更后仍保留当时的发包元数据。',
      );
    }
    final index = _selectedIndex.clamp(0, widget.history.length - 1);
    final current = widget.history[index];

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (widget.history.length > 1) ...[
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: Row(
              children: [
                for (var i = 0; i < widget.history.length; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: ChoiceChip(
                      label: Text(
                        i == 0
                            ? '最新 #${widget.history.length}'
                            : '#${widget.history.length - i}',
                      ),
                      selected: i == index,
                      onSelected: (_) => setState(() => _selectedIndex = i),
                    ),
                  ),
              ],
            ),
          ),
          const SizedBox(height: 12),
        ],
        const QiaoyueSectionHeader(title: '发包概览'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            DebugKeyValueRow(label: '协议', value: current.protocol.name),
            DebugKeyValueRow(label: '模型', value: current.modelId),
            DebugKeyValueRow(
              label: '会话属性',
              value: current.isTemporarySession ? '临时会话（未落盘）' : '常规会话',
            ),
            if (current.rawPayloadSha256 != null)
              DebugKeyValueRow(
                label: '原始载荷摘要',
                value: current.rawPayloadSha256!.substring(0, 12),
              ),
          ],
        ),
        const SizedBox(height: 16),
        QiaoyueSectionHeader(title: '模块顺序与前缀哈希（${current.modules.length}）'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            for (var i = 0; i < current.modules.length; i++)
              _ModuleHashRow(
                index: i,
                module: current.modules[i],
                isFirstChanged: current.prefixDiff?.firstChangedIndex == i,
              ),
          ],
        ),
        if (current.prefixDiff != null) ...[
          const SizedBox(height: 10),
          Text(
            '相较上次请求：${current.prefixDiff!.summary}',
            style: TextStyle(fontSize: 12, height: 17 / 12, color: qy.ink2),
          ),
        ],
      ],
    );
  }
}

class _ModuleHashRow extends StatelessWidget {
  const _ModuleHashRow({
    required this.index,
    required this.module,
    required this.isFirstChanged,
  });

  final int index;
  final RequestModuleHash module;
  final bool isFirstChanged;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      color: isFirstChanged ? qy.halo.withValues(alpha: 0.45) : null,
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  '${index + 1}. ${module.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: isFirstChanged
                        ? FontWeight.w600
                        : FontWeight.w500,
                    color: qy.ink,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'sha256:${module.sha256.length > 10 ? module.sha256.substring(0, 10) : module.sha256}'
                  '${isFirstChanged ? ' · 首个变化模块' : ''}',
                  style: QiaoyueTypography.mono(
                    fontSize: 11,
                    height: 15,
                    color: isFirstChanged ? qy.accent : qy.ink2,
                  ),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            '≈ ${module.estimatedTokens} t',
            style: QiaoyueTypography.mono(
              fontSize: 11.5,
              height: 16,
              color: qy.ink2,
            ),
          ),
        ],
      ),
    );
  }
}

/// 标签页 3：10 类本地预算估算 vs 服务端真实 Usage 与前缀缓存对比。
class BudgetAndCacheTab extends StatelessWidget {
  const BudgetAndCacheTab({required this.latest, super.key});

  final DispatchedRequestMetadataView? latest;

  @override
  Widget build(BuildContext context) {
    if (latest == null) {
      return const DebugMutedCard(
        text: '尚无已发送请求的预算与缓存对比数据。发送消息后将并列展示本地 10 类估算与服务端真实 usage。',
      );
    }
    final usage = latest!.usage;
    final hitRate = latest!.cacheHitRate;
    final hitText = hitRate == null
        ? '未知'
        : '${(hitRate * 100).toStringAsFixed(1)}%';

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueSectionHeader(title: '服务端真实 Usage（与本地估算分离）'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            DebugKeyValueRow(
              label: '输入 Token（服务端）',
              value: usage?.promptTokens?.toString() ?? '未知',
            ),
            DebugKeyValueRow(
              label: '输出 Token（服务端）',
              value: usage?.outputTokens?.toString() ?? '未知',
            ),
            DebugKeyValueRow(
              label: '缓存读取 Token',
              value: usage?.cacheReadTokens?.toString() ?? '未知',
            ),
            DebugKeyValueRow(
              label: '缓存命中率',
              value: hitText,
              pill: hitRate == null
                  ? const QiaoyueStatusPill(
                      label: '未知',
                      tone: QiaoyuePillTone.neutral,
                      showDot: false,
                    )
                  : QiaoyueStatusPill(
                      label: hitRate >= 0.5 ? '高命中' : '部分命中',
                      tone: hitRate >= 0.5
                          ? QiaoyuePillTone.ready
                          : QiaoyuePillTone.warning,
                      showDot: false,
                    ),
            ),
            if (latest!.prefixDiff != null)
              DebugKeyValueRow(
                label: '前缀变化定位',
                value: latest!.prefixDiff!.summary,
                danger: !latest!.prefixDiff!.isPrefixStable,
              ),
          ],
        ),
        const SizedBox(height: 16),
        const QiaoyueSectionHeader(title: '本地 10 类上下文分项估算'),
        const SizedBox(height: 8),
        BreakdownCard(breakdown: latest!.breakdown),
      ],
    );
  }
}

/// 标签页 4：显式开启的单次正文调试（默认关闭、纯内存、5 条 / 2 MiB 硬上限、5 类钩子自动清空）。
class BodyInspectionTab extends ConsumerWidget {
  const BodyInspectionTab({required this.conversationId, super.key});

  final String conversationId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final qy = context.qy;
    final store = ref.watch(requestDebugStoreProvider);
    final payloads = store.payloadsFor(conversationId);
    final usedKb = (store.globalPayloadBytes / 1024).toStringAsFixed(1);

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueGroupedCard(
          children: [
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '开启单次正文调试',
                          style: TextStyle(
                            fontSize: 14,
                            height: 20 / 14,
                            fontWeight: FontWeight.w600,
                            color: qy.ink,
                          ),
                        ),
                        const SizedBox(height: 2),
                        Text(
                          '默认关闭且不落盘；仅保留开启后的脱敏请求正文（单会话最多 5 条、全局 ≤ 2 MiB），关闭/切会话/退后台自动清空。',
                          style: TextStyle(
                            fontSize: 12,
                            height: 17 / 12,
                            color: qy.ink2,
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  AppElasticSwitch(
                    value: store.bodyCaptureEnabled,
                    onChanged: (enabled) => ref
                        .read(requestDebugStoreProvider.notifier)
                        .setBodyCaptureEnabled(enabled),
                  ),
                ],
              ),
            ),
            if (store.bodyCaptureEnabled)
              DebugKeyValueRow(
                label: '当前内存占用',
                value:
                    '${payloads.length} / ${RequestDebugStore.maxPayloadsPerConversation} 条 · $usedKb KiB / 2048 KiB',
              ),
          ],
        ),
        const SizedBox(height: 14),
        if (!store.bodyCaptureEnabled)
          const DebugMutedCard(text: '正文调试已关闭，当前内存中未留存任何请求正文（应用重启后亦保持默认关闭不落盘）。')
        else if (payloads.isEmpty)
          const DebugMutedCard(text: '正文调试已开启。请发送一条新消息，本页将展示脱敏后的请求头与请求正文。')
        else ...[
          Align(
            alignment: Alignment.centerRight,
            child: TextButton(
              onPressed: () => ref
                  .read(requestDebugStoreProvider.notifier)
                  .clearAllPayloads(),
              child: const Text('立即清空正文缓存'),
            ),
          ),
          for (final rec in payloads)
            Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: _RedactedPayloadCard(record: rec),
            ),
        ],
      ],
    );
  }
}

class _RedactedPayloadCard extends StatelessWidget {
  const _RedactedPayloadCard({required this.record});

  final RedactedRequestPayloadRecord record;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final pretty = record.prettyJson();
    return Container(
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: AppRadius.panelAll,
        border: Border.all(color: qy.line),
      ),
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${record.protocol.name} · ${record.modelId} (${(record.estimatedBytes / 1024).toStringAsFixed(1)} KiB)',
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: QiaoyueTypography.mono(
                      fontSize: 11.5,
                      height: 16,
                      color: qy.ink,
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '复制脱敏正文',
                  visualDensity: VisualDensity.compact,
                  icon: QiaoyueIcon(
                    QiaoyueIcons.copy,
                    size: 14,
                    color: qy.ink2,
                  ),
                  onPressed: () {
                    Clipboard.setData(ClipboardData(text: pretty));
                    ScaffoldMessenger.of(context).showSnackBar(
                      buildAppSnackBar(content: const Text('已复制脱敏请求正文')),
                    );
                  },
                ),
              ],
            ),
          ),
          const QiaoyueDashedDivider(),
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 240),
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(10),
              child: SelectableText(
                pretty,
                style: QiaoyueTypography.mono(
                  fontSize: 11,
                  height: 16,
                  color: qy.ink2,
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// 调试页共用键值行（320dp 2x 字号不溢出）。
class DebugKeyValueRow extends StatelessWidget {
  const DebugKeyValueRow({
    required this.label,
    required this.value,
    this.pill,
    this.danger = false,
    super.key,
  });

  final String label;
  final String value;
  final Widget? pill;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Expanded(
            flex: 2,
            child: Text(
              label,
              style: TextStyle(fontSize: 13, height: 18 / 13, color: qy.ink2),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            flex: 3,
            child: Wrap(
              alignment: WrapAlignment.end,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 6,
              runSpacing: 4,
              children: [
                Text(
                  value,
                  textAlign: TextAlign.end,
                  style: TextStyle(
                    fontSize: 13,
                    height: 18 / 13,
                    fontWeight: FontWeight.w500,
                    color: danger ? qy.err : qy.ink,
                    fontFeatures: QiaoyueTypography.tabularFeatures,
                  ),
                ),
                ?pill,
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// 调试页共用浅灰说明卡。
class DebugMutedCard extends StatelessWidget {
  const DebugMutedCard({required this.text, super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: qy.surface,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: qy.line),
      ),
      child: Text(
        text,
        style: TextStyle(fontSize: 13, height: 19 / 13, color: qy.ink2),
      ),
    );
  }
}
