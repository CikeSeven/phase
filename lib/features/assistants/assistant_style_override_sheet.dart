import 'package:flutter/material.dart';

import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_option_sheet.dart';
import '../../core/widgets/app_sheet.dart';
import '../../core/widgets/icons/icons.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/personalization.dart';

/// 本地确定性启发式预览：将旧版自由文本风格覆盖映射为分项结构，保留原文避免丢信息。
AssistantStyleOverride previewLegacyStyleConversion(String legacyFreeText) {
  final trimmed = legacyFreeText.trim();
  if (trimmed.isEmpty) return const AssistantStyleOverride();
  final lower = trimmed.toLowerCase();

  String? language;
  if (trimmed.contains('简体中文')) {
    language = '简体中文';
  } else if (trimmed.contains('繁体中文') || trimmed.contains('繁體中文')) {
    language = '繁體中文';
  } else if (trimmed.contains('英文') ||
      trimmed.contains('英语') ||
      lower.contains('english')) {
    language = 'English';
  } else if (trimmed.contains('日语') ||
      trimmed.contains('日文') ||
      lower.contains('japanese')) {
    language = '日语';
  } else if (trimmed.contains('中文') || lower.contains('chinese')) {
    language = '中文';
  }

  ResponseVerbosity? verbosity;
  if (trimmed.contains('简洁') ||
      trimmed.contains('简短') ||
      trimmed.contains('精炼') ||
      trimmed.contains('简明') ||
      trimmed.contains('言简意赅')) {
    verbosity = ResponseVerbosity.concise;
  } else if (trimmed.contains('详细') ||
      trimmed.contains('详尽') ||
      trimmed.contains('展开')) {
    verbosity = ResponseVerbosity.detailed;
  }

  CommunicationTone? tone;
  if (trimmed.contains('直截了当') ||
      trimmed.contains('直接') ||
      trimmed.contains('少铺垫')) {
    tone = CommunicationTone.direct;
  } else if (trimmed.contains('温和') ||
      trimmed.contains('耐心') ||
      trimmed.contains('友好') ||
      trimmed.contains('亲切')) {
    tone = CommunicationTone.warm;
  } else if (trimmed.contains('专业') ||
      trimmed.contains('严谨') ||
      trimmed.contains('学术') ||
      trimmed.contains('正式')) {
    tone = CommunicationTone.professional;
  }

  final isBareSingleKeyword =
      (verbosity != null && trimmed == verbosity.label) ||
      (tone != null && trimmed == tone.label) ||
      (language != null && trimmed == language);

  return AssistantStyleOverride(
    preferredLanguage: language,
    verbosity: verbosity,
    tone: tone,
    styleNotes: isBareSingleKeyword ? null : trimmed,
  );
}

/// 打开助手级分项「交流风格覆盖」编辑底板。
///
/// - 新建或已结构化助手：直接编辑语言 / 详略 / 语气 / 补充要求；
/// - 旧版自由文本助手：原样保留展示，并提供「预览转换为分项」引导（不强制改写）。
Future<AssistantStyleOverride?> showAssistantStyleOverrideSheet(
  BuildContext context, {
  required AssistantStyleOverride initial,
  required UserPreferences globalPreferences,
}) {
  return showAppOptionSheet<AssistantStyleOverride>(
    context: context,
    backgroundColor: Colors.transparent,
    builder: (_) => _AssistantStyleOverrideSheet(
      initial: initial,
      globalPreferences: globalPreferences,
    ),
  );
}

enum _StyleSheetMode { structured, legacy, conversionPreview }

class _AssistantStyleOverrideSheet extends StatefulWidget {
  const _AssistantStyleOverrideSheet({
    required this.initial,
    required this.globalPreferences,
  });

  final AssistantStyleOverride initial;
  final UserPreferences globalPreferences;

  @override
  State<_AssistantStyleOverrideSheet> createState() =>
      _AssistantStyleOverrideSheetState();
}

class _AssistantStyleOverrideSheetState
    extends State<_AssistantStyleOverrideSheet> {
  static const _inheritValue = '__inherit__';

  late _StyleSheetMode _mode;
  late final TextEditingController _languageController;
  late final TextEditingController _notesController;
  late final TextEditingController _legacyController;
  ResponseVerbosity? _verbosity;
  CommunicationTone? _tone;
  AssistantStyleOverride? _conversionCandidate;

  @override
  void initState() {
    super.initState();
    final initial = widget.initial;
    _mode = initial.isLegacyFreeTextOnly
        ? _StyleSheetMode.legacy
        : _StyleSheetMode.structured;
    _languageController = TextEditingController(
      text: initial.preferredLanguage ?? '',
    );
    _notesController = TextEditingController(text: initial.styleNotes ?? '');
    _legacyController = TextEditingController(
      text: initial.legacyFreeText ?? '',
    );
    _verbosity = initial.verbosity;
    _tone = initial.tone;
  }

  @override
  void dispose() {
    _languageController.dispose();
    _notesController.dispose();
    _legacyController.dispose();
    super.dispose();
  }

  AssistantStyleOverride _buildCurrentOverride() {
    if (_mode == _StyleSheetMode.legacy ||
        _mode == _StyleSheetMode.conversionPreview) {
      final raw = _legacyController.text.trim();
      return raw.isEmpty
          ? const AssistantStyleOverride()
          : AssistantStyleOverride(legacyFreeText: raw);
    }
    final lang = _languageController.text.trim();
    final notes = _notesController.text.trim();
    return AssistantStyleOverride(
      preferredLanguage: lang.isEmpty ? null : lang,
      verbosity: _verbosity,
      tone: _tone,
      styleNotes: notes.isEmpty ? null : notes,
    );
  }

  void _resetToInherit() {
    setState(() {
      _mode = _StyleSheetMode.structured;
      _languageController.clear();
      _notesController.clear();
      _legacyController.clear();
      _verbosity = null;
      _tone = null;
      _conversionCandidate = null;
    });
  }

  void _openConversionPreview() {
    final candidate = previewLegacyStyleConversion(_legacyController.text);
    setState(() {
      _conversionCandidate = candidate;
      _mode = _StyleSheetMode.conversionPreview;
    });
  }

  void _applyConversionToStructured() {
    final candidate = _conversionCandidate ?? const AssistantStyleOverride();
    setState(() {
      _languageController.text = candidate.preferredLanguage ?? '';
      _notesController.text = candidate.styleNotes ?? '';
      _verbosity = candidate.verbosity;
      _tone = candidate.tone;
      _legacyController.clear();
      _conversionCandidate = null;
      _mode = _StyleSheetMode.structured;
    });
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final global = widget.globalPreferences;
    final current = _buildCurrentOverride();

    return AppSheet(
      title: '交流风格覆盖',
      fitContent: true,
      scrollableChild: false,
      titleTrailing:
          current.isNotEmpty && _mode != _StyleSheetMode.conversionPreview
          ? TextButton(
              key: const ValueKey('style-override-reset'),
              onPressed: _resetToInherit,
              style: TextButton.styleFrom(
                foregroundColor: qy.accent,
                minimumSize: const Size(44, 36),
                padding: const EdgeInsets.symmetric(horizontal: 8),
              ),
              child: const Text('恢复继承'),
            )
          : null,
      footer: _buildFooter(context),
      child: switch (_mode) {
        _StyleSheetMode.legacy => _buildLegacyBody(qy),
        _StyleSheetMode.conversionPreview => _buildPreviewBody(qy, global),
        _StyleSheetMode.structured => _buildStructuredBody(qy, global, current),
      },
    );
  }

  Widget _buildFooter(BuildContext context) {
    if (_mode == _StyleSheetMode.conversionPreview) {
      return Row(
        children: [
          Expanded(
            child: OutlinedButton(
              style: AppControlStyle.secondaryOutlined(context),
              onPressed: () => setState(() => _mode = _StyleSheetMode.legacy),
              child: const Text('保留原文'),
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: FilledButton(
              key: const ValueKey('style-override-confirm-convert'),
              style: AppControlStyle.inkPrimary(context),
              onPressed: _applyConversionToStructured,
              child: const Text('转为分项编辑'),
            ),
          ),
        ],
      );
    }
    return SizedBox(
      width: double.infinity,
      child: FilledButton(
        key: const ValueKey('style-override-done'),
        style: AppControlStyle.inkPrimary(context),
        onPressed: () => Navigator.of(context).pop(_buildCurrentOverride()),
        child: const Text('完成'),
      ),
    );
  }

  Widget _buildLegacyBody(QiaoyueColors qy) {
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueStatusBanner(
          icon: QiaoyueIcons.note,
          title: '当前为旧版自由文本覆盖，将屏蔽全局交流风格（不影响全局指令）',
          tone: QiaoyuePillTone.neutral,
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('旧版风格原文'),
        TextField(
          key: const ValueKey('style-override-legacy-input'),
          controller: _legacyController,
          minLines: 2,
          maxLines: 5,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(hintText: '留空恢复继承全局交流风格'),
        ),
        const SizedBox(height: 12),
        OutlinedButton.icon(
          key: const ValueKey('style-override-preview-convert'),
          style: AppControlStyle.secondaryOutlined(context, compact: true),
          onPressed: _legacyController.text.trim().isEmpty
              ? null
              : _openConversionPreview,
          icon: const QiaoyueIcon(QiaoyueIcons.preview, size: 16),
          label: const Text('预览转换为分项'),
        ),
      ],
    );
  }

  Widget _buildPreviewBody(QiaoyueColors qy, UserPreferences global) {
    final candidate = _conversionCandidate ?? const AssistantStyleOverride();
    final remaining = candidate.remainingGlobalStyleSummary(global);
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueFieldLabel('原文'),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: qy.code,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.line),
          ),
          child: Text(
            _legacyController.text.trim(),
            style: TextStyle(fontSize: 13.5, height: 20 / 13.5, color: qy.ink3),
          ),
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('分项转换预览'),
        QiaoyueGroupedCard(
          children: [
            _PreviewFieldRow(
              label: '首选语言',
              value: candidate.preferredLanguage ?? '继承全局',
              overridden: candidate.preferredLanguage != null,
            ),
            _PreviewFieldRow(
              label: '回复详略',
              value: candidate.verbosity?.label ?? '继承全局',
              overridden: candidate.verbosity != null,
            ),
            _PreviewFieldRow(
              label: '交流语气',
              value: candidate.tone?.label ?? '继承全局',
              overridden: candidate.tone != null,
            ),
            _PreviewFieldRow(
              label: '补充要求',
              value: candidate.styleNotes ?? '继承全局',
              overridden: candidate.styleNotes != null,
            ),
          ],
        ),
        if (remaining.isNotEmpty) ...[
          const SizedBox(height: 8),
          Text(
            '未指定维度继续继承全局：$remaining',
            style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
          ),
        ],
      ],
    );
  }

  Widget _buildStructuredBody(
    QiaoyueColors qy,
    UserPreferences global,
    AssistantStyleOverride current,
  ) {
    final globalLangHint = global.preferredLanguage.trim().isEmpty
        ? '跟随当前对话语言'
        : global.preferredLanguage.trim();
    final assistantPart = current.assistantSummary();
    final inheritedPart = current.remainingGlobalStyleSummary(global);

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const QiaoyueFieldLabel('首选语言'),
        TextField(
          key: const ValueKey('style-override-language'),
          controller: _languageController,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(hintText: '继承全局（$globalLangHint）'),
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('回复详略'),
        AppDropdown<String>(
          key: const ValueKey('style-override-verbosity'),
          label: '回复详略',
          value: _verbosity?.name ?? _inheritValue,
          options: {
            _inheritValue: '继承全局（${global.verbosity.label}）',
            for (final item in ResponseVerbosity.values)
              item.name: '${item.label} · ${item.description}',
          },
          onChanged: (raw) => setState(() {
            _verbosity = raw == _inheritValue
                ? null
                : ResponseVerbosity.tryParse(raw);
          }),
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('交流语气'),
        AppDropdown<String>(
          key: const ValueKey('style-override-tone'),
          label: '交流语气',
          value: _tone?.name ?? _inheritValue,
          options: {
            _inheritValue: '继承全局（${global.tone.label}）',
            for (final item in CommunicationTone.values)
              item.name: '${item.label} · ${item.description}',
          },
          onChanged: (raw) => setState(() {
            _tone = raw == _inheritValue
                ? null
                : CommunicationTone.tryParse(raw);
          }),
        ),
        const SizedBox(height: 12),
        const QiaoyueFieldLabel('补充要求'),
        TextField(
          key: const ValueKey('style-override-notes'),
          controller: _notesController,
          minLines: 1,
          maxLines: 3,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: global.styleNotes.trim().isEmpty
                ? '如先给结论、少用客套'
                : '继承全局（${global.styleNotes.trim()}）',
          ),
        ),
        const SizedBox(height: 12),
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: qy.code,
            borderRadius: AppRadius.innerAll,
            border: Border.all(color: qy.line),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                assistantPart.isEmpty
                    ? '当前生效：全部继承全局交流风格'
                    : '助手覆盖：$assistantPart',
                style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink3),
              ),
              if (assistantPart.isNotEmpty && inheritedPart.isNotEmpty) ...[
                const SizedBox(height: 2),
                Text(
                  '未覆盖继承：$inheritedPart',
                  style: TextStyle(
                    fontSize: 12,
                    height: 18 / 12,
                    color: qy.ink2,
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

class _PreviewFieldRow extends StatelessWidget {
  const _PreviewFieldRow({
    required this.label,
    required this.value,
    required this.overridden,
  });

  final String label;
  final String value;
  final bool overridden;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 72,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 13,
                height: 18 / 13,
                fontWeight: FontWeight.w500,
                color: qy.ink2,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              style: TextStyle(
                fontSize: 13,
                height: 18 / 13,
                fontWeight: overridden ? FontWeight.w600 : FontWeight.w400,
                color: overridden ? qy.ink : qy.ink2,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
