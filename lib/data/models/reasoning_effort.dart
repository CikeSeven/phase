/// 推理等级（思考强度）。
///
/// 各协议把它映射为各自的请求字段（reasoning_effort / thinking.budget /
/// thinkingBudget 等），模型不支持推理时不下发。
enum ReasoningEffort {
  off('关'),
  low('低'),
  medium('中'),
  high('高'),
  xhigh('超高'),
  max('最高');

  const ReasoningEffort(this.label);

  /// 选择器展示文案。
  final String label;

  /// 可下发的等级（不含 off）；off 表示关闭推理（仅当模型支持关闭时可选）。
  static const levels = [
    ReasoningEffort.low,
    ReasoningEffort.medium,
    ReasoningEffort.high,
    ReasoningEffort.xhigh,
    ReasoningEffort.max,
  ];

  static ReasoningEffort fromName(String? name) {
    for (final effort in ReasoningEffort.values) {
      if (effort.name == name) {
        return effort;
      }
    }
    // 默认关：不在请求里夹带网关可能不认识的推理参数（曾有网关因此返回空响应）。
    return ReasoningEffort.off;
  }

  static ReasoningEffort? tryFromName(String? name) {
    if (name == null) return null;
    for (final effort in ReasoningEffort.values) {
      if (effort.name == name) {
        return effort;
      }
    }
    return null;
  }
}

/// 按 [ReasoningEffort.values] 升序去重归一化，返回不可变列表。
List<ReasoningEffort> normalizeReasoningEfforts(
  Iterable<ReasoningEffort> efforts,
) {
  final selected = efforts.toSet();
  if (selected.isEmpty) return const [];
  return List<ReasoningEffort>.unmodifiable([
    for (final effort in ReasoningEffort.values)
      if (selected.contains(effort)) effort,
  ]);
}

/// 解析序列化后的推理等级列表；为空或无合法值时返回 null（表示跟随目录/默认）。
List<ReasoningEffort>? parseReasoningEffortsJson(Object? raw) {
  if (raw is! List) return null;
  final parsed = <ReasoningEffort>[];
  for (final item in raw) {
    if (item is String) {
      final effort = ReasoningEffort.tryFromName(item);
      if (effort != null) parsed.add(effort);
    }
  }
  final normalized = normalizeReasoningEfforts(parsed);
  return normalized.isEmpty ? null : normalized;
}

/// 序列化自定义推理等级列表；为空时返回 null。
List<String>? encodeReasoningEffortsJson(List<ReasoningEffort>? efforts) {
  if (efforts == null || efforts.isEmpty) return null;
  final normalized = normalizeReasoningEfforts(efforts);
  if (normalized.isEmpty) return null;
  return [for (final effort in normalized) effort.name];
}

/// 将有序推理等级列表编码为 6-bit 位掩码（`0..63`），用于模型目录快照的紧凑持久化。
/// `0` 表示目录明确声明该模型不支持推理（空集合）。
int encodeReasoningEffortsMask(Iterable<ReasoningEffort> efforts) {
  var mask = 0;
  for (final effort in efforts) {
    mask |= 1 << effort.index;
  }
  return mask;
}

/// 将 6-bit 位掩码解码为有序推理等级列表；超出范围返回 null，`0` 返回空列表。
List<ReasoningEffort>? decodeReasoningEffortsMask(Object? raw) {
  if (raw is! int || raw < 0 || raw > 63) return null;
  if (raw == 0) return const [];
  return List<ReasoningEffort>.unmodifiable([
    for (final effort in ReasoningEffort.values)
      if ((raw & (1 << effort.index)) != 0) effort,
  ]);
}

/// 解析模型最终生效的可选推理等级列表；不支持推理时返回空列表。
///
/// 优先级：用户手改覆盖 > models.dev 目录 > 本地统一默认（全部档位）。
List<ReasoningEffort> resolveSupportedReasoningEfforts({
  required bool supportsReasoning,
  List<ReasoningEffort>? configuredEfforts,
  List<ReasoningEffort>? catalogEfforts,
}) {
  if (!supportsReasoning) return const [];
  if (configuredEfforts != null) {
    final normalized = normalizeReasoningEfforts(configuredEfforts);
    if (normalized.isNotEmpty) return normalized;
  }
  if (catalogEfforts != null) {
    final normalized = normalizeReasoningEfforts(catalogEfforts);
    if (normalized.isNotEmpty) return normalized;
  }
  return ReasoningEffort.values;
}

/// 将目标 [desired] 收敛到模型支持的 [supported] 范围内。
///
/// 不支持推理（空列表）时统一归零为 [ReasoningEffort.off]；目标不在支持集合中时，
/// 选取距离最近的支持档位（等距时偏低一档，优先控制开销与延迟）。
ReasoningEffort clampReasoningEffort(
  ReasoningEffort desired,
  List<ReasoningEffort> supported,
) {
  if (supported.isEmpty) return ReasoningEffort.off;
  if (supported.contains(desired)) return desired;
  var best = supported.first;
  var bestDistance = (best.index - desired.index).abs();
  for (final candidate in supported.skip(1)) {
    final distance = (candidate.index - desired.index).abs();
    if (distance < bestDistance ||
        (distance == bestDistance && candidate.index < best.index)) {
      best = candidate;
      bestDistance = distance;
    }
  }
  return best;
}

/// 判断两组有序推理等级是否完全一致。
bool sameReasoningEfforts(List<ReasoningEffort> a, List<ReasoningEffort> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

/// 推理等级范围的紧凑展示文案（如 `低–超高`、`关–最高`、`关/高`、`中`）。
String formatReasoningEffortsSummary(List<ReasoningEffort> efforts) {
  final normalized = normalizeReasoningEfforts(efforts);
  if (normalized.isEmpty) return '';
  if (normalized.length == 1) return normalized.single.label;
  var contiguous = true;
  for (var i = 1; i < normalized.length; i++) {
    if (normalized[i].index != normalized[i - 1].index + 1) {
      contiguous = false;
      break;
    }
  }
  if (contiguous) {
    return '${normalized.first.label}–${normalized.last.label}';
  }
  return normalized.map((effort) => effort.label).join('/');
}
