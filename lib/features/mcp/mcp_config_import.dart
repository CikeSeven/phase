import 'dart:convert';

import '../../../core/error/failure.dart';
import '../../../core/utils/id.dart';
import '../../../data/models/mcp_server_profile.dart';

/// 从标准 `mcpServers` JSON 解析出的单个待导入服务定义。
class ImportedMcpServer {
  const ImportedMcpServer({
    required this.profile,
    this.inlineBearer,
    this.inlineHeaders = const {},
    this.inlineEnvSecrets = const {},
    this.missingBearer = false,
    this.missingHeaderKeys = const [],
    this.missingEnvSecretKeys = const [],
  });

  final McpServerProfile profile;
  final String? inlineBearer;
  final Map<String, String> inlineHeaders;
  final Map<String, String> inlineEnvSecrets;
  final bool missingBearer;
  final List<String> missingHeaderKeys;
  final List<String> missingEnvSecretKeys;

  bool get needsSecrets =>
      missingBearer ||
      missingHeaderKeys.isNotEmpty ||
      missingEnvSecretKeys.isNotEmpty;
}

final _secretKeyPattern = RegExp(
  r'(?:^|_|-)(key|token|secret|password|passwd|pwd|auth|credential|pat|apikey|bearer|cookie)(?:$|_|-)|api[_-]?key|access[_-]?token|private[_-]?key',
  caseSensitive: false,
);

final _placeholderValuePattern = RegExp(
  r'^(\s*|<[^>]+>|\{\{[^}]+\}\}|\$\{[^}]+\}|your[_-].*|replace[_-].*|changeme|xxx+|todo|\*+)$',
  caseSensitive: false,
);

bool isLikelySecretKey(String key) => _secretKeyPattern.hasMatch(key.trim());

bool isPlaceholderSecretValue(String value) =>
    _placeholderValuePattern.hasMatch(value.trim());

/// 解析社区标准 `{ "mcpServers": { ... } }` 或裸服务映射 JSON。
///
/// [acceptInlineSecrets] 为 `true`（用户直接粘贴 JSON）时，非占位符的敏感字段直接提取
/// 待写入安全存储；为 `false`（AI 工具导入）时，只提取 key 名称并标记需用户通过安全卡填写。
List<ImportedMcpServer> parseMcpConfigImport(
  String text, {
  bool acceptInlineSecrets = true,
}) {
  final Object? decoded;
  try {
    decoded = jsonDecode(text.trim());
  } on FormatException {
    throw const OperationFailure('MCP JSON 格式无效，请检查括号与引号');
  }
  if (decoded is! Map<String, dynamic>) {
    throw const OperationFailure('MCP 配置顶层必须是 JSON 对象');
  }
  final Object? rawServers =
      decoded['mcpServers'] ?? decoded['servers'] ?? decoded;
  if (rawServers is! Map || rawServers.isEmpty) {
    throw const OperationFailure('未在 JSON 中找到任何 MCP 服务配置');
  }
  final now = DateTime.now();
  final results = <ImportedMcpServer>[];
  for (final entry in rawServers.entries) {
    final name = entry.key.toString().trim();
    final config = entry.value;
    if (name.isEmpty || config is! Map) {
      throw OperationFailure('服务「$name」的配置必须是 JSON 对象');
    }
    final type = (config['type'] ?? config['transport'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final commandRaw = config['command'];
    final urlRaw = config['url'] ?? config['baseUrl'] ?? config['endpoint'];
    final isStdio =
        type == 'stdio' ||
        (type.isEmpty && commandRaw is String && commandRaw.trim().isNotEmpty);
    final isSse = const {'sse', 'http-sse', 'http_sse'}.contains(type);
    if (!isStdio &&
        !isSse &&
        ![
          '',
          'http',
          'streamablehttp',
          'streamable-http',
          'streamable_http',
        ].contains(type)) {
      throw OperationFailure(
        '服务「$name」使用了当前不支持的传输协议「$type」（支持 stdio、streamableHttp 与 sse）',
      );
    }

    final enabled =
        config['disabled'] != true &&
        config['enabled'] != false &&
        config['isActive'] != false;

    if (isStdio) {
      if (commandRaw is! String || commandRaw.trim().isEmpty) {
        throw OperationFailure('服务「$name」缺少 command');
      }
      final rawArgs = config['args'];
      final args = <String>[];
      if (rawArgs != null) {
        if (rawArgs is! List || rawArgs.any((a) => a is! String)) {
          throw OperationFailure('服务「$name」的 args 必须是字符串数组');
        }
        args.addAll(rawArgs.cast<String>());
      }
      final rawCwd = config['cwd'] ?? config['workingDirectory'];
      if (rawCwd != null && rawCwd is! String) {
        throw OperationFailure('服务「$name」的 cwd 必须是字符串');
      }
      final envMap = _stringMap(config['env'], '服务「$name」的 env');
      final plainEnv = <String, String>{};
      final inlineSecrets = <String, String>{};
      final missingSecrets = <String>[];
      for (final envEntry in envMap.entries) {
        final key = envEntry.key.trim();
        final value = envEntry.value;
        if (isLikelySecretKey(key) || isPlaceholderSecretValue(value)) {
          if (acceptInlineSecrets && !isPlaceholderSecretValue(value)) {
            inlineSecrets[key] = value;
          } else {
            missingSecrets.add(key);
          }
        } else {
          plainEnv[key] = value;
        }
      }
      final profile = McpServerProfile(
        id: generateId(),
        name: name,
        endpoint: '',
        transport: McpTransport.stdio,
        command: McpStdioCommand(
          executable: commandRaw.trim(),
          args: args,
          cwd: (rawCwd as String?)?.trim().isEmpty ?? true
              ? null
              : rawCwd!.trim(),
          environment: plainEnv,
        ),
        definitionRevision: generateId(),
        createdAt: now,
        updatedAt: now,
        enabled: enabled,
      );
      profile.validate();
      results.add(
        ImportedMcpServer(
          profile: profile,
          inlineEnvSecrets: inlineSecrets,
          missingEnvSecretKeys: missingSecrets,
        ),
      );
    } else {
      if (urlRaw is! String || urlRaw.trim().isEmpty) {
        throw OperationFailure('服务「$name」缺少 url');
      }
      final headersMap = _stringMap(config['headers'], '服务「$name」的 headers');
      String? inlineBearer;
      var requiresBearer = false;
      var missingBearer = false;
      final inlineHeaders = <String, String>{};
      final missingHeaders = <String>[];
      for (final headerEntry in headersMap.entries) {
        final key = headerEntry.key.trim();
        final value = headerEntry.value.trim();
        if (key.toLowerCase() == 'authorization') {
          requiresBearer = true;
          final stripped = value.toLowerCase().startsWith('bearer ')
              ? value.substring(7).trim()
              : value;
          if (acceptInlineSecrets && !isPlaceholderSecretValue(stripped)) {
            inlineBearer = stripped;
          } else {
            missingBearer = true;
          }
          continue;
        }
        if (acceptInlineSecrets && !isPlaceholderSecretValue(value)) {
          inlineHeaders[key] = value;
        } else {
          missingHeaders.add(key);
        }
      }
      final profile = McpServerProfile(
        id: generateId(),
        name: name,
        endpoint: urlRaw.trim(),
        transport: isSse ? McpTransport.sse : McpTransport.streamableHttp,
        definitionRevision: generateId(),
        createdAt: now,
        updatedAt: now,
        enabled: enabled,
        requiresBearer: requiresBearer,
      );
      profile.validate();
      results.add(
        ImportedMcpServer(
          profile: profile,
          inlineBearer: inlineBearer,
          inlineHeaders: inlineHeaders,
          missingBearer: missingBearer,
          missingHeaderKeys: missingHeaders,
        ),
      );
    }
  }
  return results;
}

Map<String, String> _stringMap(Object? raw, String label) {
  if (raw == null) return const {};
  if (raw is! Map) {
    throw OperationFailure('$label必须是对象');
  }
  final map = <String, String>{};
  for (final entry in raw.entries) {
    final key = entry.key.toString();
    final value = entry.value;
    if (value is! String) {
      throw OperationFailure('$label中「$key」的值必须是字符串');
    }
    map[key] = value;
  }
  return map;
}
