/// O(N) 单遍扫描的 Markdown 顶层安全分块器。
///
/// 在围栏代码块（``` / ~~~）与块级公式（\[...\] / $$...$$）之外的空行处切分，
/// 供超长已完成消息做列表级虚拟化切片，以及流式正文做增量已定稿缓存，
/// 避免巨型单段 RenderParagraph 造成单帧卡顿或流式 O(N²) 重解析。
abstract final class ChatMarkdownBlocks {
  /// 超过此字符数且能拆出多块的已完成消息，将在列表层按块虚拟化。
  static const int virtualizeThresholdChars = 1800;

  /// 目标单片字符量：保持每片体量适中（1~2 个小节或单个代码块/表格），
  /// 兼顾虚拟化粒度与视觉连续性。
  static const int targetChunkChars = 900;

  /// 将 Markdown 拆分为顶层原子块（以安全空行分隔）。
  static List<String> splitAtomicBlocks(String source) =>
      splitAtomicBlocksWithBoundary(source).blocks;

  /// 将 Markdown 拆分为顶层原子块，同时返回最后一个安全空行之后的偏移量与已定稿块数，
  /// 供流式增量追加时仅扫描尾部 O(tail) 子串并保持与全量拆分完全等价。
  static ({List<String> blocks, int settledOffset, int settledBlockCount})
  splitAtomicBlocksWithBoundary(String source) {
    if (source.isEmpty) {
      return (blocks: const [], settledOffset: 0, settledBlockCount: 0);
    }
    final normalized = source.contains('\r')
        ? source.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
        : source;

    final blocks = <String>[];
    var blockStart = 0;
    var lineStart = 0;
    var index = 0;
    final length = normalized.length;
    var settledOffset = 0;
    var settledBlockCount = 0;

    var inFence = false;
    var fenceChar = 0;
    var fenceLen = 0;
    var inBracketLatex = false;
    var inDollarLatex = false;

    void flushBlock(int end) {
      if (end <= blockStart) {
        blockStart = end;
        return;
      }
      final slice = normalized.substring(blockStart, end).trim();
      if (slice.isNotEmpty) blocks.add(slice);
      blockStart = end;
    }

    while (index <= length) {
      final atEnd = index == length;
      if (!atEnd && normalized.codeUnitAt(index) != 0x0A) {
        index++;
        continue;
      }

      final line = normalized.substring(lineStart, index);
      final trimmed = line.trimLeft();

      if (inFence) {
        final closingLen = _fenceRunLength(trimmed, fenceChar);
        if (closingLen >= fenceLen &&
            trimmed.substring(closingLen).trim().isEmpty) {
          inFence = false;
          fenceChar = 0;
          fenceLen = 0;
        }
      } else if (inBracketLatex) {
        if (trimmed.contains(r'\]')) {
          inBracketLatex = false;
        }
      } else if (inDollarLatex) {
        if (trimmed.contains(r'$$')) {
          inDollarLatex = false;
        }
      } else {
        final backtickRun = _fenceRunLength(trimmed, 0x60); // `
        final tildeRun = backtickRun == 0 ? _fenceRunLength(trimmed, 0x7E) : 0;
        if (backtickRun >= 3) {
          inFence = true;
          fenceChar = 0x60;
          fenceLen = backtickRun;
        } else if (tildeRun >= 3) {
          inFence = true;
          fenceChar = 0x7E;
          fenceLen = tildeRun;
        } else if (trimmed.startsWith(r'\[') && !trimmed.contains(r'\]')) {
          inBracketLatex = true;
        } else if (trimmed.startsWith(r'$$') && trimmed.indexOf(r'$$', 2) < 0) {
          inDollarLatex = true;
        } else if (trimmed.isEmpty) {
          flushBlock(lineStart);
          blockStart = atEnd ? length : index + 1;
          // 仅在真正出现空行（而非文档末尾空行占位）后推进安全增量边界。
          if (!atEnd) {
            settledOffset = blockStart;
            settledBlockCount = blocks.length;
          }
        }
      }

      if (atEnd) break;
      index++;
      lineStart = index;
    }

    flushBlock(length);
    return (
      blocks: blocks,
      settledOffset: settledOffset,
      settledBlockCount: settledBlockCount,
    );
  }

  /// 将原子块合并为均衡的虚拟化切片：
  /// - 标题不孤立在切片末尾，尽量与其后续内容同片；
  /// - 代码块、表格或长段落独立成片，单帧只渲染视口附近 1~2 片。
  static List<String> splitChunks(
    String source, {
    int targetChars = targetChunkChars,
  }) {
    final atomic = splitAtomicBlocks(source);
    if (atomic.length <= 1) return atomic;

    final chunks = <String>[];
    final current = StringBuffer();
    var currentIsOnlyHeading = false;

    void flushCurrent() {
      if (current.isEmpty) return;
      chunks.add(current.toString());
      current.clear();
      currentIsOnlyHeading = false;
    }

    for (final block in atomic) {
      final isHeading = _looksLikeHeading(block);
      final isHeavy =
          block.startsWith('```') ||
          block.startsWith('~~~') ||
          block.startsWith('|') ||
          block.length >= targetChars;

      if (current.isEmpty) {
        current.write(block);
        currentIsOnlyHeading = isHeading;
        if (isHeavy && !isHeading) flushCurrent();
        continue;
      }

      // 标题始终尝试和紧随其后的首块合并，避免孤立标题；
      // 其他情况若合并后会超出目标片大小或遇到重型块，则先行切分。
      final combinedLen = current.length + 2 + block.length;
      if (currentIsOnlyHeading && combinedLen <= targetChars * 2) {
        current
          ..write('\n\n')
          ..write(block);
        currentIsOnlyHeading = false;
        if (isHeavy || current.length >= targetChars) flushCurrent();
      } else if (!isHeavy && !isHeading && combinedLen <= targetChars) {
        current
          ..write('\n\n')
          ..write(block);
      } else {
        flushCurrent();
        current.write(block);
        currentIsOnlyHeading = isHeading;
        if (isHeavy && !isHeading) flushCurrent();
      }
    }
    flushCurrent();
    return chunks;
  }

  /// 计算流式文本中已经稳定（后续 token 不会改变其结构）的原子块与未定稿尾部。
  ///
  /// 至少保留最后 2 个原子块为活动尾部，保证列表续项、段落续句与渐隐边缘自然衔接。
  static ({List<String> settledBlocks, String liveTail}) splitStreaming(
    String source,
  ) {
    if (source.length < 240) {
      return (settledBlocks: const [], liveTail: source);
    }
    final normalized = source.contains('\r')
        ? source.replaceAll('\r\n', '\n').replaceAll('\r', '\n')
        : source;

    final boundaryEnds = <int>[];
    var lineStart = 0;
    var index = 0;
    final length = normalized.length;

    var inFence = false;
    var fenceChar = 0;
    var fenceLen = 0;
    var inBracketLatex = false;
    var inDollarLatex = false;

    while (index <= length) {
      final atEnd = index == length;
      if (!atEnd && normalized.codeUnitAt(index) != 0x0A) {
        index++;
        continue;
      }
      final line = normalized.substring(lineStart, index);
      final trimmed = line.trimLeft();

      if (inFence) {
        final closingLen = _fenceRunLength(trimmed, fenceChar);
        if (closingLen >= fenceLen &&
            trimmed.substring(closingLen).trim().isEmpty) {
          inFence = false;
          fenceChar = 0;
          fenceLen = 0;
        }
      } else if (inBracketLatex) {
        if (trimmed.contains(r'\]')) inBracketLatex = false;
      } else if (inDollarLatex) {
        if (trimmed.contains(r'$$')) inDollarLatex = false;
      } else {
        final backtickRun = _fenceRunLength(trimmed, 0x60);
        final tildeRun = backtickRun == 0 ? _fenceRunLength(trimmed, 0x7E) : 0;
        if (backtickRun >= 3) {
          inFence = true;
          fenceChar = 0x60;
          fenceLen = backtickRun;
        } else if (tildeRun >= 3) {
          inFence = true;
          fenceChar = 0x7E;
          fenceLen = tildeRun;
        } else if (trimmed.startsWith(r'\[') && !trimmed.contains(r'\]')) {
          inBracketLatex = true;
        } else if (trimmed.startsWith(r'$$') && trimmed.indexOf(r'$$', 2) < 0) {
          inDollarLatex = true;
        } else if (trimmed.isEmpty && lineStart > 0) {
          boundaryEnds.add(atEnd ? length : index + 1);
        }
      }

      if (atEnd) break;
      index++;
      lineStart = index;
    }

    if (boundaryEnds.length < 3) {
      return (settledBlocks: const [], liveTail: source);
    }

    // 保留最后 2 个空行之后作为流式尾部，之前按不可变原子块返回，避免后续段落
    // 追加时重新合并最后一片，保证流式渲染严格 O(1)。
    final settledEnd = boundaryEnds[boundaryEnds.length - 3];
    final settledPrefix = normalized.substring(0, settledEnd);
    final liveTail = normalized.substring(settledEnd);
    return (
      settledBlocks: splitAtomicBlocks(settledPrefix),
      liveTail: liveTail,
    );
  }

  static int _fenceRunLength(String trimmed, int codeUnit) {
    var count = 0;
    while (count < trimmed.length && trimmed.codeUnitAt(count) == codeUnit) {
      count++;
    }
    return count;
  }

  static bool _looksLikeHeading(String block) {
    if (block.isEmpty || block.codeUnitAt(0) != 0x23) return false; // '#'
    if (block.contains('\n')) return false;
    var hashes = 0;
    while (hashes < block.length &&
        hashes < 6 &&
        block.codeUnitAt(hashes) == 0x23) {
      hashes++;
    }
    return hashes > 0 &&
        hashes < block.length &&
        block.codeUnitAt(hashes) == 0x20;
  }
}
