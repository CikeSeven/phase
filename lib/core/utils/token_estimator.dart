import 'dart:math' as math;

import '../native/phase_core.dart';
import '../native/phase_tools_client.dart';

/// 跨层共用的本地 Token 估算原语（与服务端真实 `TokenUsage` 严格分离）。
///
/// 职责边界：
/// - 输入：纯文本或已构造的 JSON 树结构（协议负载、工具 Schema、消息内容）；
/// - 输出：与 `o200k_base` / 主流多语言分词器口径一致的保守 Token 估算值；
/// - 副作用：无持久化或网络副作用；Rust 核心就绪时复用宿主机 `tiktoken-rs` LRU 缓存。
abstract final class TokenEstimator {
  /// 短 JSON 键名 / 枚举值的快速通道阈值：避免为 `"role"`、`"text"` 等高频短串跨越 FFI。
  static const int _ffiMinStringLength = 48;

  /// 单段超长文本（如压缩二分探测中的数百 KB 证据串）走纯 Dart 线性校准估算，避免 FFI BPE 阻塞主线程。
  static const int _ffiMaxStringLength = 16384;

  /// 估算纯文本的 Token 数：常规长度且 Rust 核心就绪时走 LRU `tiktoken-rs`，其余走语言感知线性校准估算。
  static int estimateText(String text) {
    if (text.isEmpty) return 0;
    if (PhaseCore.isInitialized &&
        text.length >= _ffiMinStringLength &&
        text.length <= _ffiMaxStringLength) {
      try {
        return math.max(1, PhaseToolsClient.countTokensSync(text));
      } on Object {
        // 降级到纯 Dart 校准估算
      }
    }
    return _estimateTextDart(text);
  }

  /// 估算 JSON 结构的 Token 数：零整树 `jsonEncode` 分配，叶子长字符串走 Rust `tiktoken-rs` LRU，
  /// 结构符号与短键名按字节比例折算，兼顾精度与千条消息场景下的延迟门禁。
  static int estimateJson(Object? value) {
    if (value == null) return 0;
    if (value is String) return estimateText(value);
    final acc = _JsonTokenAccumulator();
    _walkJson(value, acc);
    final structuralTokens = acc.structuralBytes == 0
        ? 0
        : (acc.structuralBytes + 3) ~/ 4;
    return math.max(1, acc.textTokens + structuralTokens);
  }

  static void _walkJson(Object? value, _JsonTokenAccumulator acc) {
    if (value == null) {
      acc.structuralBytes += 4;
      return;
    }
    if (value is bool) {
      acc.structuralBytes += value ? 4 : 5;
      return;
    }
    if (value is num) {
      acc.structuralBytes += value.toString().length;
      return;
    }
    if (value is String) {
      acc.structuralBytes += 2; // quotes
      if (value.isNotEmpty) {
        if (value.length >= _ffiMinStringLength) {
          acc.textTokens += estimateText(value);
        } else {
          // 短字段值（如 "user"、"assistant"、"type"、"string"）与结构字节合并折算，
          // 避免每个短键/值单独向上取整导致整体高估。
          acc.structuralBytes += _approxTokenWeightedBytes(value);
        }
      }
      return;
    }
    if (value is List) {
      acc.structuralBytes += 2; // []
      for (var i = 0; i < value.length; i++) {
        if (i > 0) acc.structuralBytes += 1;
        _walkJson(value[i], acc);
      }
      return;
    }
    if (value is Map) {
      acc.structuralBytes += 2; // {}
      var first = true;
      for (final entry in value.entries) {
        if (!first) acc.structuralBytes += 1;
        first = false;
        final key = entry.key.toString();
        acc.structuralBytes += 3 + _approxTokenWeightedBytes(key); // "key":
        _walkJson(entry.value, acc);
      }
      return;
    }
    acc.textTokens += estimateText(value.toString());
  }

  /// 将短字符串折算为等价 ASCII 字节量（1 个 CJK 字符约占 3.5 等价 ASCII 字节 ≈ 0.9 token），
  /// 与结构符号一并除以 4，避免大量短字段各自 `ceil` 叠加虚高。
  static int _approxTokenWeightedBytes(String s) {
    var weighted = 0;
    for (var i = 0; i < s.length; i++) {
      final cu = s.codeUnitAt(i);
      if (cu < 0x80) {
        weighted += 1;
      } else if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < s.length) {
        final next = s.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          weighted += 4;
          i++;
        } else {
          weighted += 3;
        }
      } else {
        weighted += 3;
      }
    }
    return weighted;
  }

  static int _estimateTextDart(String text) {
    var cjkCount = 0;
    var asciiAlphaSpace = 0;
    var asciiDigitSymbol = 0;
    var otherMultiBytes = 0;
    final len = text.length;
    for (var i = 0; i < len; i++) {
      final cu = text.codeUnitAt(i);
      if (cu < 0x80) {
        final isAlphaOrSpace =
            (cu >= 0x41 && cu <= 0x5A) ||
            (cu >= 0x61 && cu <= 0x7A) ||
            cu == 0x20 ||
            cu == 0x0A ||
            cu == 0x09;
        if (isAlphaOrSpace) {
          asciiAlphaSpace++;
        } else {
          asciiDigitSymbol++;
        }
      } else if ((cu >= 0x4E00 && cu <= 0x9FFF) ||
          (cu >= 0x3400 && cu <= 0x4DBF) ||
          (cu >= 0x3000 && cu <= 0x30FF) ||
          (cu >= 0xFF00 && cu <= 0xFFEF)) {
        cjkCount++;
      } else if (cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len) {
        final next = text.codeUnitAt(i + 1);
        if (next >= 0xDC00 && next <= 0xDFFF) {
          otherMultiBytes++;
          i++;
        } else {
          otherMultiBytes++;
        }
      } else {
        otherMultiBytes++;
      }
    }
    // 区分英文词/空白（~4.2 chars/tok）与密集数字/标点日志（~2.0 chars/tok），
    // CJK 按 o200k_base / 主流多语言分词口径（~0.70 tok/char）折算。
    final asciiTokens = (asciiAlphaSpace / 4.2 + asciiDigitSymbol / 2.0).ceil();
    final cjkTokens = (cjkCount * 0.70).ceil();
    final otherTokens = (otherMultiBytes * 0.85).ceil();
    return math.max(1, asciiTokens + cjkTokens + otherTokens);
  }
}

class _JsonTokenAccumulator {
  int textTokens = 0;
  int structuralBytes = 0;
}
