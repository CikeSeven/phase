import '../../data/models/message_part.dart';

/// 内存中正在流式接收参数的工具调用展示快照。
///
/// 仅用于流式期间界面与任务面板投影，不直接落库；预分配的 [id] 会沿用给
/// 收口后的正式 `ToolCallRecord`，使工具卡片在阶段切换时原位衔接不闪烁。
class StreamingToolCall {
  const StreamingToolCall({
    required this.id,
    required this.partId,
    required this.toolName,
    required this.startedAt,
    this.displayLabel,
    this.isMcp = false,
    this.description,
    this.target,
    this.lineCount = 0,
    this.charCount = 0,
    this.rawBytes = 0,
    this.previewText = '',
    this.isActive = true,
  });

  final String id;
  final String partId;
  final String toolName;
  final DateTime startedAt;
  final String? displayLabel;
  final bool isMcp;
  final String? description;
  final String? target;
  final int lineCount;
  final int charCount;
  final int rawBytes;
  final String previewText;

  /// 是否仍是当前正在流式接收参数的最新调用；后续块开始或收到 PartEnd 后转为 false。
  final bool isActive;

  /// 命令类工具：流式期仅展示终端图标与可选描述，不显示行数、不提前抬升终端面板。
  static bool isCommandTool(String toolName) =>
      toolName == 'shell' ||
      toolName == 'android_shell' ||
      toolName == 'root_device';

  /// 文件写入/编辑类工具：流式期显示实时行数，超过阈值后抬升展示尾部代码流。
  static bool isFileWriteTool(String toolName) =>
      toolName == 'write_file' || toolName == 'edit_file';

  /// 自然语言长文本类工具：流式期显示实时字数，较长时抬升展示尾部预览。
  static bool isLongTextTool(String toolName) =>
      toolName == 'write_memory' ||
      toolName == 'update_memory' ||
      toolName == 'generate_image' ||
      toolName == 'generate_video' ||
      toolName == 'wait_for_user';

  /// 其它参数较长的工具达到此字节阈值后在右侧展示已接收体积。
  static const int byteMetricThreshold = 128;

  /// 形态 A 延迟抬升防抖时长：短参数调用避免闪抬又收起。
  static const Duration elevationDelay = Duration(milliseconds: 300);

  /// 格式化流式接收阶段右侧指标：仅用「量」表达进度，避免与执行期耗时「秒」冲突。
  static String? formatProgressMetric({
    required String toolName,
    required int lineCount,
    required int charCount,
    required int rawBytes,
  }) {
    if (isCommandTool(toolName)) return null;
    if (isFileWriteTool(toolName)) {
      return lineCount > 0 ? '$lineCount 行' : null;
    }
    if (isLongTextTool(toolName)) {
      return charCount > 0 ? '$charCount 字' : null;
    }
    if (rawBytes >= byteMetricThreshold) {
      return formatByteSize(rawBytes);
    }
    return null;
  }

  static String formatByteSize(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) {
      return '${(bytes / 1024).toStringAsFixed(1)} KB';
    }
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }

  String? get progressMetric => formatProgressMetric(
    toolName: toolName,
    lineCount: lineCount,
    charCount: charCount,
    rawBytes: rawBytes,
  );

  /// 是否允许在达到时间/规模阈值后抬升展示尾部预览窗。
  bool get canElevate =>
      isActive &&
      previewText.isNotEmpty &&
      (isFileWriteTool(toolName) ||
          (isLongTextTool(toolName) && charCount >= 40));

  /// 多行写入或长正文立即抬升，无需等待 300ms 延迟。
  bool get shouldElevateImmediately =>
      canElevate &&
      ((isFileWriteTool(toolName) && lineCount >= 3) ||
          (isLongTextTool(toolName) && charCount >= 80));

  IncompleteToolCallPart toIncompletePart(IncompleteToolCallReason reason) =>
      IncompleteToolCallPart(
        partId: partId,
        toolName: toolName,
        reason: reason,
        displayLabel: displayLabel,
        description: description,
        target: target,
        lineCount: lineCount,
        charCount: charCount,
        rawBytes: rawBytes,
      );
}
