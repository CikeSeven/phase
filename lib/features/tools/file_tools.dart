import '../../../data/models/workspace.dart';
import '../chat/document_extractor.dart';
import '../workspace/workspace_file_access.dart';

import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../../core/error/failure.dart';
import '../../../core/media/media_input_spec.dart';
import '../../../data/models/api_protocol.dart';
import '../../../data/models/attachment.dart';
import '../../../data/models/tool_policy.dart';
import 'file_image.dart';
import 'file_media.dart';
import 'file_text.dart';
import 'tool.dart';

const fileToolPathDescription = '文件路径（相对路径或绝对路径，优先使用相对路径），支持 ~。';
const _maxDocumentExtractBytes = 20 * 1024 * 1024;

class ReadFileTool extends Tool {
  const ReadFileTool({
    this.supportsAudio = false,
    this.supportsVideo = false,
    this.protocol,
  });

  final bool supportsAudio;
  final bool supportsVideo;
  final ApiProtocol? protocol;

  bool get _effectiveSupportsAudio =>
      supportsAudio && (protocol?.supportsNativeAudio ?? true);

  bool get _effectiveSupportsVideo =>
      supportsVideo && (protocol?.supportsNativeVideo ?? true);

  @override
  String get name => 'read_file';
  @override
  String get description {
    final media = <String>[
      '图片（JPEG、PNG、GIF、WebP、BMP）',
      if (_effectiveSupportsAudio) '音频（WAV、MP3、M4A、WebM、OGG、FLAC、AAC）',
      if (_effectiveSupportsVideo)
        '视频（MP4、WebM、MOV、MPEG、AVI、MKV 等，单文件上限 20 MiB）',
    ];
    final returned = <String>[
      '图片',
      if (_effectiveSupportsAudio) '音频',
      if (_effectiveSupportsVideo) '视频',
    ];
    return '读取文件内容，支持 UTF-8 文本、PDF/DOCX 文档文本抽取及${media.join('、')}。'
        '${returned.join('与')}作为原生媒体内容返回；文本与文档最多返回 2000 行或 50 KiB，大文件使用 offset/limit 分页续读。';
  }

  @override
  String get promptSnippet => '读取文件内容';
  @override
  List<String> get promptGuidelines {
    final extras = [
      if (_effectiveSupportsAudio) '音频',
      if (_effectiveSupportsVideo) '视频',
    ];
    final suffix = extras.isEmpty ? '或图片' : '、图片、${extras.join('或')}';
    return ['查看文本、PDF/DOCX 文档$suffix使用 read_file；优先使用相对路径；大文件按 offset 续读。'];
  }

  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'path': {
        'type': 'string',
        'description': '$fileToolPathDescription 附件可用 attachment:<ID> 或唯一文件名。',
      },
      'offset': {
        'type': 'integer',
        'minimum': 1,
        'description': '起始行（仅文本），默认 1',
      },
      'limit': {
        'type': 'integer',
        'minimum': 1,
        'description': '最多读取行数（仅文本），默认 2000',
      },
    },
    'required': ['path'],
    'additionalProperties': false,
  };
  @override
  Set<String> get requiredCapabilities => const {'file_read'};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;
  @override
  String? validateArguments(Map<String, dynamic> arguments) =>
      validateFileRead(arguments);
  @override
  String describeAction(Map<String, dynamic> arguments) =>
      '读取文件：${arguments['path']}';
  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) => _fileOperation(() async {
    final path = ToolArguments(arguments, name).string('path');
    cancellation.throwIfCancelled();
    final relative = path.startsWith('attachment:') ? null : _relative(path);
    final access = _access(context);
    final stat = relative == null
        ? null
        : await access.stat(relative, cancellation);
    if (relative != null && stat!.type == 'file') {
      final prefix = await access.readPrefix(
        relative,
        mediaHeaderProbeBytes,
        cancellation,
      );
      if (readImageMimeType(prefix) != null) {
        final temporary = await access.temporary();
        try {
          final imageFile = File(p.join(temporary.path, 'image'));
          await access.exportPath(relative, imageFile.path, cancellation);
          final image = await readImageFileOnDisk(
            imageFile,
            p.basename(relative),
            context,
            cancellation,
          );
          if (image != null) return image;
        } finally {
          await temporary.delete(recursive: true);
        }
      }
      final audioMime = detectAudioMimeType(prefix, path: relative);
      final videoMime = audioMime == null
          ? detectVideoMimeType(prefix, path: relative)
          : null;
      if (audioMime != null || videoMime != null) {
        if (audioMime != null && !supportsAudio) {
          throw const FileToolException(
            'audioNotSupported',
            '当前模型未开启音频输入能力，无法直接读取音频文件（可在模型设置中开启「音频」能力，或通过命令行工具处理）',
          );
        }
        if (audioMime != null &&
            protocol != null &&
            !protocol!.supportsNativeAudio) {
          throw FileToolException(
            'audioProtocolNotSupported',
            '当前 ${protocol!.displayLabel} 协议不支持通过 read_file 直接内联返回音频内容，请改用命令行工具处理或切换到支持原生音频的协议',
          );
        }
        if (videoMime != null && !supportsVideo) {
          throw const FileToolException(
            'videoNotSupported',
            '当前模型未开启视频输入能力，无法直接读取视频文件（可在模型设置中开启「视频」能力，或通过命令行工具处理）',
          );
        }
        if (videoMime != null &&
            protocol != null &&
            !protocol!.supportsNativeVideo) {
          throw FileToolException(
            'videoProtocolNotSupported',
            '当前 ${protocol!.displayLabel} 协议不支持通过 read_file 直接内联返回视频内容，请改用命令行工具（如 ffmpeg 抽帧）或切换到支持原生视频的协议处理',
          );
        }
        final limit = audioMime != null
            ? maxPromptAudioInputBytes
            : maxPromptVideoInputBytes;
        if (stat.size > limit) {
          throw FileToolException(
            audioMime != null ? 'audioTooLarge' : 'videoTooLarge',
            '${audioMime != null ? '音频' : '视频'}文件超过 ${formatMediaBytes(limit)} 上限，无法直接读取',
          );
        }
        final temporary = await access.temporary();
        try {
          final ext = extensionForMediaMime(audioMime ?? videoMime!);
          final mediaFile = File(p.join(temporary.path, 'media$ext'));
          await access.exportPath(relative, mediaFile.path, cancellation);
          final media = await readMediaFileOnDisk(
            mediaFile,
            p.basename(relative),
            context,
            cancellation,
            supportsAudio: supportsAudio,
            supportsVideo: supportsVideo,
            protocol: protocol,
            mimeTypeHint: audioMime ?? videoMime,
          );
          if (media != null) return media;
        } finally {
          await temporary.delete(recursive: true);
        }
      }
      final documentExt = _documentExtension(relative);
      if (documentExt != null) {
        final temporary = await access.temporary();
        try {
          final docFile = File(p.join(temporary.path, 'document.$documentExt'));
          await access.exportPath(relative, docFile.path, cancellation);
          return await _readDocumentFile(
            docFile,
            documentExt,
            arguments,
            cancellation,
          );
        } finally {
          await temporary.delete(recursive: true);
        }
      }
      final page = await access.readPage(relative, arguments, cancellation);
      return ToolOutcome.success(page.render());
    }

    final attachment = _attachment(path, context);
    final file = File(attachment.extractedTextPath ?? attachment.localPath);
    final image = await readImageFileOnDisk(
      file,
      attachment.name,
      context,
      cancellation,
    );
    if (image != null) return image;
    if (attachment.extractedTextPath == null) {
      final media = await readMediaFileOnDisk(
        file,
        attachment.name,
        context,
        cancellation,
        supportsAudio: supportsAudio,
        supportsVideo: supportsVideo,
        protocol: protocol,
        mimeTypeHint: attachment.mimeType,
      );
      if (media != null) return media;
    }
    if (attachment.extractedTextPath == null) {
      final documentExt =
          _documentExtension(attachment.name) ?? _documentExtension(file.path);
      if (documentExt != null) {
        return await _readDocumentFile(
          file,
          documentExt,
          arguments,
          cancellation,
        );
      }
    }
    final page = await readFilePage(file, arguments, cancellation);
    return ToolOutcome.success(page.render());
  });
}

class WriteFileTool extends Tool {
  const WriteFileTool();
  static const maxBytes = maxFileWriteBytes;
  @override
  String get name => 'write_file';
  @override
  String get description =>
      '写入 UTF-8 文件，不存在则创建，存在则完整覆盖；自动创建父目录。'
      '当前环境单次写入上限 2 MiB。局部修改用 edit_file。';
  @override
  String get promptSnippet => '创建或完整覆盖文件';
  @override
  List<String> get promptGuidelines => const [
    'write_file 仅用于创建新文件或完整重写；精确局部修改使用 edit_file。',
  ];
  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'path': {'type': 'string', 'description': fileToolPathDescription},
      'content': {
        'type': 'string',
        'minLength': 0,
        'description': '完整内容；空字符串创建空文件或清空文件',
      },
    },
    'required': ['path', 'content'],
    'additionalProperties': false,
  };
  @override
  Set<String> get requiredCapabilities => const {'file_write'};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;
  @override
  String describeAction(Map<String, dynamic> arguments) =>
      '写入文件「${arguments['path']}」（存在则完整覆盖）';
  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) => _fileOperation(() async {
    final path = ToolArguments(arguments, name).string('path');
    final content = arguments['content'];
    if (content is! String) throw ToolArgumentException(name, 'content 必须是字符串');
    return _write(path, content, context, cancellation);
  });
}

class EditFileTool extends Tool {
  const EditFileTool();
  @override
  String get name => 'edit_file';
  @override
  String get description =>
      '用精确文本替换编辑文件，支持多处修改一次提交；全部匹配成功才写入。'
      '同一区块或相邻修改合并成一处，不用大段未变化原文连接远处修改。'
      '先读取文件，保留原文空格；单次编辑文件上限 2 MiB。';
  @override
  String get promptSnippet => '精确替换文件文本，支持一次提交多处互不重叠的修改';
  @override
  List<String> get promptGuidelines => const [
    '同文件多处独立修改使用一次 edit_file 调用的 edits[]，每处 oldText 精确匹配原文件且唯一。',
    '所有 edits[] 匹配修改前的原文件，不允许重叠或嵌套；同区块和相邻修改合并。',
    'oldText 在保持唯一匹配的前提下尽量短，不填入大段未变化原文。',
  ];
  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'path': {'type': 'string', 'description': fileToolPathDescription},
      'edits': {
        'type': 'array',
        'minItems': 1,
        'description': '每处替换均匹配原文件，各区域不得重叠',
        'items': {
          'type': 'object',
          'properties': {
            'oldText': {
              'type': 'string',
              'minLength': 1,
              'description': '原文件中唯一的原文',
            },
            'newText': {'type': 'string', 'description': '替换文本，空字符串表示删除'},
          },
          'required': ['oldText', 'newText'],
          'additionalProperties': false,
        },
      },
    },
    'required': ['path', 'edits'],
    'additionalProperties': false,
  };
  @override
  Set<String> get requiredCapabilities => const {'file_read', 'file_write'};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;
  @override
  String? validateArguments(Map<String, dynamic> arguments) =>
      validateFileEdits(arguments);
  @override
  String describeAction(Map<String, dynamic> arguments) =>
      '编辑文件：${arguments['path']}';
  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) => _fileOperation(() async {
    final path = ToolArguments(arguments, name).string('path');
    cancellation.throwIfCancelled();
    final access = _access(context);
    final relative = _relative(path);
    final original = await access.readText(relative, cancellation);
    if (original.contains('\u0000')) {
      throw const FileToolException('notText', '不能编辑二进制文件');
    }
    final content = applyFileEdits(original, arguments);
    cancellation.throwIfCancelled();
    if (content == original) {
      return const ToolOutcome.success('替换内容与原文相同，文件未改变');
    }
    final outcome = await _write(
      path,
      content,
      context,
      cancellation,
      original: original,
    );
    return ToolOutcome.success(
      '已替换 ${(arguments['edits'] as List).length} 处文本。${outcome.content}',
      artifacts: outcome.artifacts,
    );
  });
}

class ListFilesTool extends Tool {
  const ListFilesTool();
  @override
  String get name => 'list_files';
  @override
  String get description =>
      '列出目录的直接子项，按名称排序并包含隐藏文件，返回可直接用于文件工具的路径。'
      '默认返回 500 项或 50 KiB，以先达到的上限为准；支持 limit 与 offset 分页。';
  @override
  String get promptSnippet => '列出目录内容';
  @override
  Map<String, dynamic> get inputSchema => const {
    'type': 'object',
    'properties': {
      'description': toolDescriptionSchemaProperty,
      'path': {
        'type': 'string',
        'description': '$fileToolPathDescription 默认 .（本会话目录）',
      },
      'offset': {'type': 'integer', 'minimum': 0, 'description': '跳过的条目数，默认 0'},
      'limit': {
        'type': 'integer',
        'minimum': 1,
        'description': '返回条目数，默认 500；截断时增大 limit 或按 nextOffset 续读',
      },
    },
    'additionalProperties': false,
  };
  @override
  Set<String> get requiredCapabilities => const {'file_read'};
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.allow;
  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    final offset = arguments['offset'];
    final limit = arguments['limit'];
    if (offset != null && (offset is! int || offset < 0)) {
      return 'offset 必须是非负整数';
    }
    if (limit != null && (limit is! int || limit < 1)) {
      return 'limit 必须是正整数';
    }
    return null;
  }

  @override
  String describeAction(Map<String, dynamic> arguments) =>
      '列出目录：${arguments['path'] ?? '.'}';
  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) => _fileOperation(() async {
    final path = arguments['path'] as String? ?? '.';
    cancellation.throwIfCancelled();
    final relative = _relative(path, directory: true);
    final entries = <Map<String, Object?>>[
      for (final entry in await _access(context).list(relative, cancellation))
        {'path': entry.path, 'type': entry.type},
    ];
    if (relative == '.') {
      for (final attachment in context.attachments) {
        if (p.isWithin(
          p.absolute(context.workspaceDirectory),
          p.absolute(attachment.localPath),
        )) {
          continue;
        }
        entries.add({
          'path': 'attachment:${attachment.id}',
          'name': attachment.name,
          'type': 'attachment',
        });
      }
    }
    entries.sort(
      (a, b) => (a['path'] as String).compareTo(b['path'] as String),
    );
    final offset = arguments['offset'] as int? ?? 0;
    final limit = arguments['limit'] as int? ?? 500;
    final selected = <Map<String, Object?>>[];
    var bytes = 0;
    for (final entry in entries.skip(offset).take(limit)) {
      final size = utf8.encode(jsonEncode(entry)).length;
      if (bytes + size > maxFileReadBytes && selected.isNotEmpty) break;
      selected.add(entry);
      bytes += size;
    }
    final end = offset + selected.length;
    return ToolOutcome.success(
      jsonEncode({
        'path': relative,
        'files': selected,
        'total': entries.length,
        if (end < entries.length) 'nextOffset': end,
      }),
    );
  });
}

WorkspaceFileAccess _access(ToolContext context) {
  if (context.fileAccess != null) return context.fileAccess!.forTools();
  if (context.workspaceDirectory.isEmpty) {
    throw const FileToolException('workspaceUnavailable', '本次运行的会话工作区不可用');
  }
  return LocalWorkspaceFileAccess(
    WorkspaceSnapshot(
      id: context.conversationId,
      name: '会话工作区',
      rootPath: context.workspaceDirectory,
      environmentRoot: null,
      environmentRevision: null,
    ),
    Directory(p.join(context.artifactsDirectory, '.workspace-staging')),
  );
}

String _relative(String path, {bool directory = false}) {
  final relative = path;
  if (relative.startsWith('attachment:')) {
    throw const FileToolException('readOnlyAttachment', '附件只读；请写到新的文件路径');
  }
  if (relative.isEmpty ||
      relative.contains('\u0000') ||
      relative.contains('\\') ||
      (!directory &&
          (p.posix.normalize(relative) == '.' || relative.endsWith('/')))) {
    throw const FileToolException('invalidPath', '路径不合法：请使用当前环境中的文件路径');
  }
  return p.posix.normalize(relative);
}

String? _documentExtension(String path) {
  final ext = p.extension(path).replaceFirst('.', '').toLowerCase();
  return DocumentExtractor.supports(ext) ? ext : null;
}

Future<ToolOutcome> _readDocumentFile(
  File file,
  String extension,
  Map<String, dynamic> arguments,
  RunCancellation cancellation,
) async {
  cancellation.throwIfCancelled();
  if (await file.length() > _maxDocumentExtractBytes) {
    return const ToolOutcome.failure(
      '文档超过 20 MiB，请通过工作区命令行工具分页处理',
      errorCode: 'fileTooLarge',
    );
  }
  final path = file.path;
  final DocumentText extracted;
  try {
    // Rust phase-tools runs extraction off the Dart UI isolate via Tokio spawn_blocking.
    extracted = await const DocumentExtractor().extract(
      path: path,
      extension: extension,
    );
  } on DocumentExtractionException catch (error) {
    return ToolOutcome.failure(
      error.reason,
      errorCode: 'documentExtractionFailed',
    );
  }
  cancellation.throwIfCancelled();
  final body = extracted.truncated
      ? '${extracted.text}\n[文档正文超过 ${DocumentExtractor.maxCharacters} 字符上限，后续内容已截断]'
      : extracted.text;
  final page = await readTextPage(body, arguments, cancellation);
  return ToolOutcome.success(page.render());
}

Attachment _attachment(String path, ToolContext context) {
  final matches = path.startsWith('attachment:')
      ? context.attachments.where((a) => a.id == path.substring(11))
      : context.attachments.where((a) => a.name == path || a.id == path);
  if (matches.length > 1) {
    throw const FileToolException(
      'ambiguousPath',
      '附件名不唯一，请使用 attachment:<ID>',
    );
  }
  final attachment = matches.firstOrNull;
  if (attachment == null) {
    throw FileToolException('fileNotFound', '找不到文件「$path」，请用 list_files 查看路径');
  }
  return attachment;
}

Future<ToolOutcome> _write(
  String path,
  String content,
  ToolContext context,
  RunCancellation cancellation, {
  String? original,
}) async {
  await _access(context)
      .write(_relative(path), content, cancellation, original: original);
  return ToolOutcome.success(
    '已写入「$path」（${utf8.encode(content).length} bytes）',
  );
}

Future<ToolOutcome> _fileOperation(
  Future<ToolOutcome> Function() action,
) async {
  try {
    return await action();
  } on FileToolException catch (error) {
    return ToolOutcome.failure(error.message, errorCode: error.code);
  } on WorkspaceFailure catch (error) {
    return ToolOutcome(
      ok: false,
      cancelled: error.cancelled,
      content: error.userMessage,
      errorCode: error.code,
    );
  } on CommandChannelFailure catch (error) {
    return ToolOutcome.failure(error.userMessage, errorCode: error.code);
  } on FileSystemException catch (error) {
    return ToolOutcome.failure(
      '文件操作失败：${error.message}',
      errorCode: 'fileOperationFailed',
    );
  } on FormatException {
    return const ToolOutcome.failure('文件不是有效的 UTF-8 文本', errorCode: 'notText');
  }
}
