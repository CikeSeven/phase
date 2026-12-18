import 'package:flutter/material.dart';

import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../data/models/assistant.dart';

/// 助手列表、选择器与编辑页共用的展示规则：
/// - 1–2 字标识解析（自定义优先，空则取名称首字，默认「相月」取「月」）；
/// - 本地确定性简介归纳（从「身份与人格」首句/要点提取，仅用于展示，不入提示词）。
String assistantAvatarText(String name, String? avatar) {
  final custom = avatar?.trim() ?? '';
  if (custom.isNotEmpty) {
    return String.fromCharCodes(custom.runes.take(2));
  }
  final trimmed = name.trim();
  if (trimmed.isEmpty) return '助';
  if (trimmed == defaultAssistantName) return '月';
  return String.fromCharCode(trimmed.runes.first).toUpperCase();
}

/// 按本地确定性规则从「身份与人格」首句/首条要点归纳一句简短简介（最多 36 字）。
String deriveAssistantBioFromPersona(String persona) {
  final rawLines = persona.split(RegExp(r'\r?\n'));
  String? candidate;
  for (final rawLine in rawLines) {
    final cleaned = rawLine
        .trim()
        .replaceFirst(RegExp(r'^(?:#+\s*|[-*•>]\s*|\d+[.、)]\s*)'), '')
        .trim();
    if (cleaned.isNotEmpty) {
      candidate = cleaned;
      break;
    }
  }
  if (candidate == null || candidate.isEmpty) return '';

  // 截取首句（中英文句末标点或分号）。
  final sentenceEnd = RegExp(r'[。！？；;]|(?:[.!?](?:\s|$))')
      .firstMatch(candidate);
  if (sentenceEnd != null && sentenceEnd.start > 0) {
    candidate = candidate.substring(0, sentenceEnd.start).trim();
  }

  // 去掉常见第二人称/标签前缀，使列表简介更紧凑自然。
  final stripped = candidate
      .replaceFirst(
        RegExp(
          r'^(?:你是一位|你是一个|你是|作为|角色定位[:：]|身份定位[:：]|角色[:：]|身份[:：]|定位[:：])\s*',
        ),
        '',
      )
      .trim();
  if (stripped.isNotEmpty) {
    candidate = stripped;
  }

  candidate = candidate
      .replaceAll(RegExp(r'\s+'), ' ')
      .replaceFirst(RegExp(r'[。，、,.;；:：]+$'), '')
      .trim();
  if (candidate.isEmpty) return '';

  final runes = candidate.runes.toList(growable: false);
  if (runes.length <= 36) return candidate;
  return '${String.fromCharCodes(runes.take(35))}…';
}

/// 巧月助手单字/双字标识徽章（浅色素绢与深色墨纸均保持高对比度）。
class AssistantAvatarBadge extends StatelessWidget {
  const AssistantAvatarBadge({
    required this.name,
    this.avatar,
    this.highlighted = false,
    this.size = 36,
    this.borderRadius = AppRadius.innerAll,
    super.key,
  });

  final String name;
  final String? avatar;
  final bool highlighted;
  final double size;
  final BorderRadius borderRadius;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final label = assistantAvatarText(name, avatar);
    final isTwoChars = label.runes.length >= 2;
    return Container(
      width: size,
      height: size,
      decoration: BoxDecoration(
        color: highlighted ? qy.accent : qy.ink3,
        borderRadius: borderRadius,
      ),
      alignment: Alignment.center,
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.clip,
        style: TextStyle(
          fontSize: isTwoChars ? size * 0.35 : size * 0.42,
          height: 1.1,
          fontWeight: FontWeight.w700,
          color: highlighted ? qy.onAccent : qy.surface,
        ),
      ),
    );
  }
}
