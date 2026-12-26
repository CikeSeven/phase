import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../core/media/media_input_spec.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_policy.dart';
import '../../../data/models/tool_source.dart';
import '../tools/tool.dart';
import 'mcp_client.dart';

/// 目录定义和实际运行共享同一 Tool；页面目录实例不具备执行连接。
class McpTool extends Tool {
  McpTool({
    required this.definition,
    required this.serverName,
    this.transport = McpTransport.streamableHttp,
    this.invoke,
    this.supportsImages = false,
    this.supportsAudio = false,
    this.supportsVideo = false,
  });

  final ToolSnapshot definition;
  final String serverName;
  final McpTransport transport;
  final bool supportsImages;
  final bool supportsAudio;
  final bool supportsVideo;
  final Future<Map<String, dynamic>> Function(
    Map<String, dynamic>,
    RunCancellation,
    ToolContext,
  )?
  invoke;

  @override
  String get name => definition.name;
  @override
  String get description => definition.description;
  @override
  Map<String, dynamic> get inputSchema => definition.inputSchema;
  @override
  ToolSource get source => definition.source;
  @override
  ToolSnapshot get snapshot => definition;
  @override
  Set<String> get requiredCapabilities => transport == McpTransport.stdio
      ? const {'linux_process'}
      : const {'network'};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;
  @override
  String describeAction(Map<String, dynamic> arguments) =>
      '$serverName · ${source.originalName}';

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    try {
      if (invoke == null) {
        throw const McpFailure('connectionMissing', 'MCP 工具尚未建立运行连接');
      }
      final result = await invoke!(arguments, cancellation, context);
      cancellation.throwIfCancelled();
      return await _result(result, context, cancellation);
    } on ToolCancelled {
      return const ToolOutcome.cancelled('已停止等待 MCP 结果');
    } on McpFailure catch (failure) {
      return ToolOutcome.failure(failure.userMessage, errorCode: failure.code);
    }
  }

  Future<ToolOutcome> _result(
    Map<String, dynamic> result,
    ToolContext context,
    RunCancellation cancellation,
  ) async {
    final content = result['content'];
    if (content is! List ||
        content.length > 1000 ||
        (result['isError'] != null && result['isError'] is! bool)) {
      throw const McpFailure('invalidResult', 'MCP 工具结果格式无效');
    }
    final text = <String>[];
    final artifacts = <String>[];
    for (final block in content) {
      cancellation.throwIfCancelled();
      if (block is! Map<String, dynamic>) {
        throw const McpFailure('invalidContent', 'MCP 返回了无效的内容块');
      }
      switch (block['type']) {
        case 'text':
          if (block['text'] is! String) {
            throw const McpFailure('invalidContent', 'MCP 文本内容格式无效');
          }
          text.add(block['text'] as String);
        case 'image':
          if (!supportsImages) {
            text.add('工具返回了图片；当前模型已关闭图片能力，未读取或保存图片字节。');
            continue;
          }
          final mime = block['mimeType'];
          final extension = switch (mime) {
            'image/png' => 'png',
            'image/jpeg' => 'jpg',
            'image/webp' => 'webp',
            _ => null,
          };
          if (extension == null || block['data'] is! String) {
            text.add('MCP 返回了不支持的图片格式。');
            continue;
          }
          final List<int> bytes;
          try {
            bytes = base64Decode(block['data'] as String);
          } on FormatException {
            throw const McpFailure('invalidImage', 'MCP 图片编码无效');
          }
          final artifact = await context.storage.registerBytes(
            conversationId: context.conversationId,
            name: 'mcp-${context.toolCallId}-${artifacts.length}.$extension',
            mimeType: mime as String,
            bytes: bytes,
          );
          artifacts.add(artifact.id);
          text.add('图片：${artifact.name}（attachment:${artifact.id}）');
        case 'audio':
          if (!supportsAudio) {
            text.add('工具返回了音频；当前模型未开启音频能力，未读取或保存音频字节。');
            continue;
          }
          final rawData = block['data'];
          if (rawData is! String) {
            text.add('MCP 返回了无效的音频内容。');
            continue;
          }
          final parsed = parseInlineMediaData(
            rawData,
            fallbackMimeType:
                (block['mimeType'] ?? block['mime_type']) as String?,
          );
          final canonicalMime = canonicalAudioMime(parsed?.mimeType);
          if (parsed == null || canonicalMime == null) {
            text.add('MCP 返回了不支持的音频格式（支持 wav、mp3、m4a、webm、ogg、flac、aac）。');
            continue;
          }
          final List<int> bytes;
          try {
            bytes = base64Decode(parsed.base64Data);
          } on FormatException {
            throw const McpFailure('invalidAudio', 'MCP 音频编码无效');
          }
          if (bytes.isEmpty) {
            text.add('MCP 返回了空音频内容，已忽略。');
            continue;
          }
          if (bytes.length > maxPromptAudioInputBytes) {
            text.add(
              'MCP 返回的音频超过 ${formatMediaBytes(maxPromptAudioInputBytes)} 上限，已省略。',
            );
            continue;
          }
          final ext = extensionForMediaMime(canonicalMime);
          final artifact = await context.storage.registerBytes(
            conversationId: context.conversationId,
            name: 'mcp-${context.toolCallId}-${artifacts.length}$ext',
            mimeType: canonicalMime,
            bytes: bytes,
          );
          artifacts.add(artifact.id);
          text.add('音频：${artifact.name}（attachment:${artifact.id}）');
        case 'video':
          if (!supportsVideo) {
            text.add('工具返回了视频；当前模型未开启视频能力，未读取或保存视频字节。');
            continue;
          }
          final rawData = block['data'];
          if (rawData is! String) {
            text.add('MCP 返回了无效的视频内容。');
            continue;
          }
          final parsed = parseInlineMediaData(
            rawData,
            fallbackMimeType:
                (block['mimeType'] ?? block['mime_type']) as String?,
          );
          final canonicalMime = canonicalVideoMime(parsed?.mimeType);
          if (parsed == null || canonicalMime == null) {
            text.add('MCP 返回了不支持的视频格式。');
            continue;
          }
          final List<int> bytes;
          try {
            bytes = base64Decode(parsed.base64Data);
          } on FormatException {
            throw const McpFailure('invalidVideo', 'MCP 视频编码无效');
          }
          if (bytes.isEmpty) {
            text.add('MCP 返回了空视频内容，已忽略。');
            continue;
          }
          if (bytes.length > maxPromptVideoInputBytes) {
            text.add(
              'MCP 返回的视频超过 ${formatMediaBytes(maxPromptVideoInputBytes)} 上限，已省略。',
            );
            continue;
          }
          final ext = extensionForMediaMime(canonicalMime);
          final artifact = await context.storage.registerBytes(
            conversationId: context.conversationId,
            name: 'mcp-${context.toolCallId}-${artifacts.length}$ext',
            mimeType: canonicalMime,
            bytes: bytes,
          );
          artifacts.add(artifact.id);
          text.add('视频：${artifact.name}（attachment:${artifact.id}）');
        case 'resource':
          final resource = block['resource'];
          if (resource is! Map<String, dynamic>) {
            throw const McpFailure('invalidContent', 'MCP 嵌入式资源格式无效');
          }
          final uri = resource['uri'] as String? ?? '';
          final mime = resource['mimeType'] as String?;
          if (resource['text'] case final String resText) {
            final header = uri.isEmpty ? '' : '[资源 $uri]\n';
            text.add('$header$resText');
          } else if (resource['blob'] case final String blob) {
            final List<int> bytes;
            try {
              bytes = base64Decode(blob);
            } on FormatException {
              throw const McpFailure('invalidContent', 'MCP 嵌入式资源编码无效');
            }
            final artifact = await context.storage.registerBytes(
              conversationId: context.conversationId,
              name: 'mcp-res-${context.toolCallId}-${artifacts.length}.bin',
              mimeType: mime ?? 'application/octet-stream',
              bytes: bytes,
            );
            artifacts.add(artifact.id);
            text.add('嵌入式资源：$uri（${bytes.length} B，attachment:${artifact.id}）');
          } else {
            text.add('嵌入式资源：$uri');
          }
        case 'resource_link':
          text.add('资源链接（未下载）：${jsonEncode(block)}');
        default:
          text.add('未支持的 MCP 内容类型：${block['type']}');
      }
    }
    if (result['structuredContent'] case final Map structured) {
      text.add(jsonEncode(structured));
    } else if (result.containsKey('structuredContent')) {
      throw const McpFailure('invalidStructuredContent', 'MCP 结构化结果格式无效');
    }
    var output = text.join('\n\n');
    final outputBytes = utf8.encode(output);
    if (outputBytes.length > McpLimits.previewBytes) {
      final artifact = await context.storage.registerBytes(
        conversationId: context.conversationId,
        name: 'mcp-${context.toolCallId}.txt',
        mimeType: 'text/plain',
        bytes: outputBytes,
      );
      artifacts.add(artifact.id);
      var end = McpLimits.previewBytes;
      while (end > 0 && outputBytes[end] & 0xc0 == 0x80) {
        end--;
      }
      output =
          '[内容已截断，完整结果：${artifact.name}，attachment:${artifact.id}]\n\n${utf8.decode(outputBytes.sublist(0, end))}';
    }
    return ToolOutcome(
      ok: result['isError'] != true,
      content: output,
      artifacts: artifacts,
      errorCode: result['isError'] == true ? 'mcpToolError' : null,
    );
  }
}
