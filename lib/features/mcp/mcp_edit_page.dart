import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/id.dart';
import '../../../core/widgets/app_bottom_bar.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_elastic_switch.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/mcp_capabilities.dart';
import '../../../data/models/mcp_server_profile.dart';
import '../../../data/models/tool_source.dart';
import '../../../data/models/ubuntu_filesystem_layout.dart';
import '../chat/chat_controller.dart';
import '../tools/tool.dart';
import 'mcp_controller.dart';
import '../../core/widgets/icons/icons.dart';

/// 巧月 MCP 服务详情与编辑页（严格对应 Set-MCP-Detail.dc.html）。
class McpEditPage extends ConsumerStatefulWidget {
  const McpEditPage({super.key, this.serverId});
  final String? serverId;
  @override
  ConsumerState<McpEditPage> createState() => _McpEditPageState();
}

class _McpEditPageState extends ConsumerState<McpEditPage> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _endpoint = TextEditingController();
  final _bearer = TextEditingController();
  final _headers = TextEditingController();
  final _oauthClientId = TextEditingController();
  final _oauthScopes = TextEditingController();
  final _executable = TextEditingController();
  final _arguments = TextEditingController();
  final _guestCwd = TextEditingController();
  final _environment = TextEditingController();
  final _environmentSecrets = TextEditingController();
  final _connectTimeout = TextEditingController(text: '15');
  final _callTimeout = TextEditingController(text: '60');
  late final String _id;
  McpServerEntry? _entry;
  bool _loading = true;
  bool _enabled = true;
  McpAuthMode _authMode = McpAuthMode.none;
  bool _bearerVisible = false;
  McpTransport _transport = McpTransport.streamableHttp;
  bool _saving = false;
  bool _checking = false;
  bool _authorizing = false;
  bool _dirty = false;
  String? _error;
  String? _notice;
  bool get _busy => _saving || _checking || _authorizing;

  @override
  void initState() {
    super.initState();
    _id = widget.serverId ?? generateId();
    _load();
  }

  @override
  void dispose() {
    for (final controller in [
      _name,
      _endpoint,
      _bearer,
      _headers,
      _oauthClientId,
      _oauthScopes,
      _executable,
      _arguments,
      _guestCwd,
      _environment,
      _environmentSecrets,
      _connectTimeout,
      _callTimeout,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Future<void> _load() async {
    if (_error != null) ref.invalidate(mcpControllerProvider(_id));
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final entry = await ref.read(mcpControllerProvider(_id).future);
      if (!mounted) return;
      if (widget.serverId != null && entry == null) {
        throw const OperationFailure('MCP 服务已不存在');
      }
      setState(() {
        _entry = entry;
        if (entry != null) {
          _name.text = entry.profile.name;
          _endpoint.text = entry.profile.endpoint;
          _enabled = entry.profile.enabled;
          _authMode = entry.profile.authMode;
          _oauthClientId.text = entry.profile.oauthClientId ?? '';
          _oauthScopes.text = entry.profile.oauthScopes.join(' ');
          _transport = entry.profile.transport;
          final command = entry.profile.command;
          _executable.text = command?.executable ?? '';
          _arguments.text = command?.args.join('\n') ?? '';
          _guestCwd.text = command?.cwd ?? '';
          _environment.text = command == null || command.environment.isEmpty
              ? ''
              : jsonEncode(command.environment);
          _connectTimeout.text = '${entry.profile.connectTimeoutSeconds}';
          _callTimeout.text = '${entry.profile.callTimeoutSeconds}';
        }
        _loading = false;
      });
    } catch (error) {
      if (mounted) {
        setState(() {
          _error = _message(error);
          _loading = false;
        });
      }
    }
  }

  String _message(Object error) => error is ToolCancelled
      ? '连接检查已取消'
      : error is Failure
      ? error.userMessage
      : '操作失败。';

  void _changed(String _) => setState(() {
    _dirty = true;
    _notice = null;
  });

  Map<String, String>? _jsonField(
    TextEditingController controller,
    String label,
  ) {
    if (controller.text.trim().isEmpty) return null;
    try {
      return Map<String, String>.from(jsonDecode(controller.text) as Map);
    } on Object {
      throw OperationFailure('$label应为名称和值均为文本的 JSON 对象');
    }
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    FocusScope.of(context).unfocus();
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final remoteHttp = _transport.isRemoteHttp;
      final headers = remoteHttp ? _jsonField(_headers, '请求头') : null;
      final environment = remoteHttp ? null : _jsonField(_environment, '环境变量');
      Map<String, String>? environmentSecrets;
      if (!remoteHttp && _environmentSecrets.text.trim().isNotEmpty) {
        environmentSecrets = _jsonField(_environmentSecrets, '敏感环境变量');
      }
      final oauthScopes = _oauthScopes.text
          .trim()
          .split(RegExp(r'\s+'))
          .where((s) => s.isNotEmpty)
          .toList();
      final oauthClientId = _oauthClientId.text.trim();
      final now = DateTime.now();
      await ref
          .read(mcpControllerProvider(_id).notifier)
          .save(
            McpServerProfile(
              id: _id,
              name: _name.text.trim(),
              endpoint: remoteHttp ? _endpoint.text.trim() : '',
              transport: _transport,
              command: remoteHttp
                  ? null
                  : McpStdioCommand(
                      executable: _executable.text.trim(),
                      args: [
                        for (final line in _arguments.text.split('\n'))
                          if (line.trim().isNotEmpty) line.trim(),
                      ],
                      cwd: _guestCwd.text.trim().isEmpty
                          ? null
                          : _guestCwd.text.trim(),
                      environment: environment ?? const {},
                      // 保留已保存的加密环境变量引用，编辑其余字段留空时不丢失。
                      environmentSecretRefs:
                          _entry?.profile.command?.environmentSecretRefs ??
                          const {},
                    ),
              definitionRevision:
                  _entry?.profile.definitionRevision ?? generateId(),
              createdAt: _entry?.profile.createdAt ?? now,
              updatedAt: now,
              enabled: _enabled,
              authMode: remoteHttp ? _authMode : McpAuthMode.none,
              credentialRef: _entry?.profile.credentialRef,
              oauthClientId:
                  remoteHttp &&
                      _authMode == McpAuthMode.oauth &&
                      oauthClientId.isNotEmpty
                  ? oauthClientId
                  : null,
              oauthScopes: remoteHttp && _authMode == McpAuthMode.oauth
                  ? oauthScopes
                  : const [],
              oauthCredentialRef: _entry?.profile.oauthCredentialRef,
              connectTimeoutSeconds: int.parse(_connectTimeout.text),
              callTimeoutSeconds: int.parse(_callTimeout.text),
            ),
            bearer: remoteHttp && _authMode == McpAuthMode.bearer
                ? _bearer.text
                : null,
            headers: headers,
            environmentSecrets: environmentSecrets,
          );
      if (!mounted) return;
      _bearer.clear();
      _headers.clear();
      _environmentSecrets.clear();
      context.pop();
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _check() async {
    if (_busy || _dirty) return;
    setState(() {
      _checking = true;
      _error = null;
      _notice = null;
    });
    try {
      await ref.read(mcpControllerProvider(_id).notifier).check();
      if (!mounted) return;
      setState(() {
        _entry = ref.read(mcpControllerProvider(_id)).value;
        _notice = '已完成连接与工具发现，未执行工具。';
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _authorizeOAuth() async {
    if (_busy || _dirty) return;
    setState(() {
      _authorizing = true;
      _error = null;
      _notice = null;
    });
    try {
      await ref.read(mcpControllerProvider(_id).notifier).authorizeOAuth();
      if (!mounted) return;
      setState(() {
        _entry = ref.read(mcpControllerProvider(_id)).value;
        _notice = 'OAuth 2.1 授权已完成，可点击「检查连接与能力」刷新目录。';
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _authorizing = false);
    }
  }

  Future<void> _clearOAuth() async {
    if (_busy) return;
    setState(() {
      _authorizing = true;
      _error = null;
      _notice = null;
    });
    try {
      await ref.read(mcpControllerProvider(_id).notifier).clearOAuth();
      if (!mounted) return;
      setState(() {
        _entry = ref.read(mcpControllerProvider(_id)).value;
        _notice = '已清除保存的 OAuth 授权令牌。';
      });
    } catch (error) {
      if (mounted) setState(() => _error = _message(error));
    } finally {
      if (mounted) setState(() => _authorizing = false);
    }
  }

  Future<void> _delete() async {
    if (_busy) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '删除 MCP 服务？',
        description: '关闭此服务的连接并删除凭据，历史工具记录保留。',
        icon: QiaoyueIcons.delete,
        tone: AppTone.error,
        content: Text(_name.text.trim()),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('取消'),
          ),
          FilledButton(
            style: AppControlStyle.dangerPrimary(context, compact: true),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('删除'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(mcpControllerProvider(_id).notifier).delete();
      if (mounted) context.pop();
    } catch (error) {
      if (mounted) {
        setState(() {
          _entry = ref.read(mcpControllerProvider(_id)).value ?? _entry;
          _error = '删除未完成，可重试删除。${_message(error)}';
        });
      }
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    ref.watch(mcpControllerProvider(_id));
    final assistants = ref.watch(assistantsProvider);
    final deleting = _entry?.profile.deleting == true;
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 14,
      height: 22,
      color: qy.ink,
    );
    final helperStyle = TextStyle(
      fontSize: 12,
      height: 18 / 12,
      color: qy.ink2,
    );
    final headerTitle = widget.serverId == null
        ? '新增 MCP 服务'
        : (_name.text.trim().isEmpty ? '编辑 MCP 服务' : _name.text.trim());

    return PopScope(
      canPop: !_saving,
      child: AppScaffold(
        title: headerTitle,
        subtitle: widget.serverId == null ? null : 'MCP 服务',
        actions: [
          if (_entry != null && !_loading)
            IconButton(
              tooltip: _checking ? '正在检查连接' : '检查连接与工具',
              onPressed: _busy || _dirty || deleting ? null : _check,
              icon: _checking
                  ? const QiaoyueAnimatedIcon.loop(
                      QiaoyueMotions.testConnection,
                      semanticLabel: '正在检查连接',
                    )
                  : const QiaoyueIcon(QiaoyueIcons.testConnection),
            ),
        ],
        bottomBar: _loading || (widget.serverId != null && _entry == null)
            ? null
            : AppBottomBar(
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    key: const ValueKey('mcp-save'),
                    style: AppControlStyle.inkPrimary(context),
                    onPressed: _busy || deleting ? null : _save,
                    icon: _saving
                        ? const AppLoadingIndicator.small()
                        : const QiaoyueIcon(QiaoyueIcons.confirm, size: 18),
                    label: Text(_saving ? '保存中…' : '保存'),
                  ),
                ),
              ),
        body: _loading
            ? const Center(child: AppLoadingIndicator())
            : widget.serverId != null && _entry == null
            ? AppEmptyState(
                icon: QiaoyueIcons.error,
                title: '无法读取 MCP 服务',
                message: _error ?? '服务不存在',
                action: FilledButton.icon(
                  style: AppControlStyle.inkPrimary(context, compact: true),
                  onPressed: _load,
                  icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
                  label: const Text('重试'),
                ),
              )
            : Form(
                key: _form,
                child: ListView(
                  padding: const EdgeInsets.fromLTRB(16, 8, 16, 36),
                  children: [
                    QiaoyueGroupedCard(
                      children: [
                        QiaoyueSettingsRow(
                          icon: QiaoyueIcons.mcp,
                          title: '启用服务',
                          subtitle: '停用后助手看不到这些工具',
                          showChevron: false,
                          trailing: AppElasticSwitch(
                            value: _enabled,
                            onChanged: _busy || deleting
                                ? null
                                : (value) => setState(() {
                                    _enabled = value;
                                    _dirty = true;
                                  }),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    QiaoyueSegmentedControl<McpTransport>(
                      value: _transport,
                      options: const [
                        (value: McpTransport.streamableHttp, label: 'HTTP'),
                        (value: McpTransport.sse, label: 'SSE'),
                        (value: McpTransport.stdio, label: '本地 stdio'),
                      ],
                      onChanged: _busy || deleting
                          ? null
                          : (value) => setState(() {
                              _transport = value;
                              _dirty = true;
                            }),
                    ),
                    if (_transport == McpTransport.sse) ...[
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          '兼容旧版 MCP HTTP+SSE（2024-11-05）协议：建立 GET SSE 长连接接收 endpoint 后通过 POST 交换消息。',
                          style: helperStyle,
                        ),
                      ),
                    ] else if (_transport == McpTransport.stdio) ...[
                      const SizedBox(height: 8),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 4),
                        child: Text(
                          '在 Ubuntu 环境启动本地进程，stdin/stdout 承载 MCP 协议；需先在环境设置安装运行时（如 nodejs、python3）。',
                          style: helperStyle,
                        ),
                      ),
                    ],
                    const SizedBox(height: 20),
                    const QiaoyueSectionHeader(title: '连接'),
                    const SizedBox(height: 12),
                    const QiaoyueFieldLabel('名称', requiredField: true),
                    TextFormField(
                      key: const ValueKey('mcp-name'),
                      controller: _name,
                      enabled: !_busy && !deleting,
                      onChanged: _changed,
                      decoration: const InputDecoration(hintText: '如：GitHub'),
                      validator: (value) =>
                          value == null ||
                              value.trim().isEmpty ||
                              value.length > 100
                          ? '填写 1–100 个字符的名称'
                          : null,
                    ),
                    const SizedBox(height: 16),
                    if (_transport.isRemoteHttp) ...[
                      const QiaoyueFieldLabel('服务地址', requiredField: true),
                      TextFormField(
                        key: const ValueKey('mcp-endpoint'),
                        controller: _endpoint,
                        enabled: !_busy && !deleting,
                        onChanged: _changed,
                        keyboardType: TextInputType.url,
                        style: monoStyle,
                        decoration: InputDecoration(
                          hintText: _transport == McpTransport.sse
                              ? 'https://example.com/sse'
                              : 'https://example.com/mcp',
                        ),
                        validator: (value) =>
                            value == null || value.trim().isEmpty
                            ? '填写服务地址'
                            : null,
                      ),
                      const SizedBox(height: 16),
                      const QiaoyueFieldLabel('鉴权方式'),
                      QiaoyueSegmentedControl<McpAuthMode>(
                        value: _authMode,
                        options: const [
                          (value: McpAuthMode.none, label: '无鉴权'),
                          (value: McpAuthMode.bearer, label: 'Bearer'),
                          (value: McpAuthMode.oauth, label: 'OAuth 2.1'),
                        ],
                        onChanged: _busy || deleting
                            ? null
                            : (value) => setState(() {
                                _authMode = value;
                                _dirty = true;
                              }),
                      ),
                      if (_authMode == McpAuthMode.bearer) ...[
                        const SizedBox(height: 16),
                        const QiaoyueFieldLabel('Bearer 凭据'),
                        TextFormField(
                          key: const ValueKey('mcp-bearer'),
                          controller: _bearer,
                          enabled: !_busy && !deleting,
                          onChanged: _changed,
                          obscureText: !_bearerVisible,
                          enableSuggestions: false,
                          autocorrect: false,
                          style: monoStyle,
                          decoration: InputDecoration(
                            hintText: _entry?.profile.credentialRef != null
                                ? '已保存 · 留空保留'
                                : '输入凭据',
                            suffixIcon: IconButton(
                              tooltip: _bearerVisible ? '隐藏凭据' : '显示凭据',
                              onPressed: () => setState(
                                () => _bearerVisible = !_bearerVisible,
                              ),
                              icon: QiaoyueAnimatedIcon.trigger(
                                QiaoyueMotions.blink,
                                trigger: _bearerVisible,
                                icon: _bearerVisible
                                    ? QiaoyueIcons.hide
                                    : QiaoyueIcons.preview,
                                size: 18,
                                color: qy.ink2,
                              ),
                            ),
                          ),
                        ),
                      ] else if (_authMode == McpAuthMode.oauth) ...[
                        const SizedBox(height: 16),
                        const QiaoyueFieldLabel('OAuth Client ID（可选）'),
                        TextFormField(
                          key: const ValueKey('mcp-oauth-client-id'),
                          controller: _oauthClientId,
                          enabled: !_busy && !deleting,
                          onChanged: _changed,
                          style: monoStyle,
                          decoration: const InputDecoration(
                            hintText: '留空将通过 RFC 7591 自动动态注册',
                          ),
                        ),
                        const SizedBox(height: 12),
                        const QiaoyueFieldLabel('OAuth Scopes（可选，空格分隔）'),
                        TextFormField(
                          key: const ValueKey('mcp-oauth-scopes'),
                          controller: _oauthScopes,
                          enabled: !_busy && !deleting,
                          onChanged: _changed,
                          style: monoStyle,
                          decoration: const InputDecoration(
                            hintText: '如：read write（留空自动采用服务端建议）',
                          ),
                        ),
                        const SizedBox(height: 12),
                        QiaoyueGroupedCard(
                          children: [
                            QiaoyueSettingsRow(
                              icon: QiaoyueIcons.lock,
                              title: 'OAuth 2.1 授权状态',
                              subtitle: _entry == null || _dirty
                                  ? '先保存配置，再发起浏览器 PKCE 授权'
                                  : (_entry!.profile.isOAuthAuthorized
                                        ? '令牌已加密保存，过期时自动刷新'
                                        : '尚未授权，点击下方按钮在系统浏览器完成登录'),
                              showChevron: false,
                              trailing: QiaoyueStatusPill(
                                label: _entry?.profile.isOAuthAuthorized == true
                                    ? '已授权'
                                    : '未授权',
                                tone: _entry?.profile.isOAuthAuthorized == true
                                    ? QiaoyuePillTone.ready
                                    : QiaoyuePillTone.neutral,
                                showDot:
                                    _entry?.profile.isOAuthAuthorized == true,
                              ),
                            ),
                          ],
                        ),
                        if (_entry != null) ...[
                          const SizedBox(height: 10),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              FilledButton.icon(
                                style: AppControlStyle.inkPrimary(
                                  context,
                                  compact: true,
                                ),
                                onPressed: _busy || _dirty || deleting
                                    ? null
                                    : _authorizeOAuth,
                                icon: _authorizing
                                    ? const AppLoadingIndicator.small()
                                    : const QiaoyueIcon(
                                        QiaoyueIcons.externalOpen,
                                        size: 15,
                                      ),
                                label: Text(
                                  _authorizing
                                      ? '等待浏览器授权…'
                                      : (_entry!.profile.isOAuthAuthorized
                                            ? '重新 OAuth 授权'
                                            : '发起 OAuth 授权'),
                                ),
                              ),
                              if (_entry!.profile.isOAuthAuthorized)
                                OutlinedButton(
                                  style: AppControlStyle.secondaryOutlined(
                                    context,
                                    compact: true,
                                  ),
                                  onPressed: _busy || deleting
                                      ? null
                                      : _clearOAuth,
                                  child: const Text('清除授权'),
                                ),
                            ],
                          ),
                        ],
                      ],
                      const SizedBox(height: 16),
                      const QiaoyueFieldLabel('自定义请求头（JSON，可选）'),
                      TextFormField(
                        key: const ValueKey('mcp-headers'),
                        controller: _headers,
                        enabled: !_busy && !deleting,
                        onChanged: _changed,
                        minLines: 1,
                        maxLines: 4,
                        autocorrect: false,
                        style: monoStyle,
                        decoration: const InputDecoration(
                          hintText: '{"X-Api-Version": "1"}',
                        ),
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '留空保留，输入 {} 清除。'
                        '${_entry?.profile.headerRefs.isNotEmpty == true ? "已保存：${_entry!.profile.headerRefs.keys.join('、')}" : ""}',
                        style: helperStyle,
                      ),
                    ] else ...[
                      const QiaoyueFieldLabel('启动程序', requiredField: true),
                      TextFormField(
                        key: const ValueKey('mcp-executable'),
                        controller: _executable,
                        enabled: !_busy && !deleting,
                        onChanged: _changed,
                        style: monoStyle,
                        decoration: const InputDecoration(
                          hintText: 'npx、node、python3 或 /usr/bin/node',
                        ),
                        validator: (value) =>
                            value == null ||
                                value.trim().isEmpty ||
                                value.contains('\n') ||
                                value.contains('\r')
                            ? '填写启动程序命令或路径'
                            : null,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '支持命令名（通过 /usr/bin/env 查找）或 Ubuntu 内绝对路径',
                        style: helperStyle,
                      ),
                      const SizedBox(height: 16),
                      const QiaoyueFieldLabel('启动参数（可选，每行一个）'),
                      TextFormField(
                        key: const ValueKey('mcp-arguments'),
                        controller: _arguments,
                        enabled: !_busy && !deleting,
                        onChanged: _changed,
                        minLines: 1,
                        maxLines: 4,
                        style: monoStyle,
                        decoration: const InputDecoration(
                          hintText: '/usr/lib/server.js',
                        ),
                      ),
                      const SizedBox(height: 16),
                      const QiaoyueFieldLabel('guest 工作目录（可选）'),
                      TextFormField(
                        key: const ValueKey('mcp-cwd'),
                        controller: _guestCwd,
                        enabled: !_busy && !deleting,
                        onChanged: _changed,
                        style: monoStyle,
                        decoration: InputDecoration(
                          hintText: UbuntuFilesystemLayout.mcpGuestPath(_id),
                        ),
                        validator: (value) =>
                            value != null &&
                                value.trim().isNotEmpty &&
                                !value.trim().startsWith('/')
                            ? 'guest 工作目录应以 / 开头'
                            : null,
                      ),
                      const SizedBox(height: 16),
                      const QiaoyueFieldLabel('环境变量（JSON，可选）'),
                      TextFormField(
                        key: const ValueKey('mcp-environment'),
                        controller: _environment,
                        enabled: !_busy && !deleting,
                        onChanged: _changed,
                        minLines: 1,
                        maxLines: 4,
                        autocorrect: false,
                        style: monoStyle,
                        decoration: const InputDecoration(
                          hintText: '{"DEBUG": "1"}',
                        ),
                      ),
                      const SizedBox(height: 16),
                      const QiaoyueFieldLabel('敏感环境变量（JSON，可选）'),
                      TextFormField(
                        key: const ValueKey('mcp-environment-secrets'),
                        controller: _environmentSecrets,
                        enabled: !_busy && !deleting,
                        onChanged: _changed,
                        minLines: 1,
                        maxLines: 4,
                        enableSuggestions: false,
                        autocorrect: false,
                        obscureText: true,
                        style: monoStyle,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        '留空保留，输入 {} 清除。'
                        '${_entry?.profile.command?.environmentSecretRefs.isNotEmpty == true ? "已保存：${_entry!.profile.command!.environmentSecretRefs.keys.join('、')}" : ""}',
                        style: helperStyle,
                      ),
                    ],
                    const SizedBox(height: 16),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const QiaoyueFieldLabel('连接超时（秒）'),
                              TextFormField(
                                controller: _connectTimeout,
                                enabled: !_busy && !deleting,
                                onChanged: _changed,
                                keyboardType: TextInputType.number,
                                style: monoStyle,
                                validator: (value) {
                                  final n = int.tryParse(value ?? '');
                                  return n == null || n < 1 || n > 120
                                      ? '1–120'
                                      : null;
                                },
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              const QiaoyueFieldLabel('调用超时（秒）'),
                              TextFormField(
                                controller: _callTimeout,
                                enabled: !_busy && !deleting,
                                onChanged: _changed,
                                keyboardType: TextInputType.number,
                                style: monoStyle,
                                validator: (value) {
                                  final n = int.tryParse(value ?? '');
                                  return n == null || n < 1 || n > 300
                                      ? '1–300'
                                      : null;
                                },
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    if (_entry == null || _dirty)
                      Text('保存配置后，可检查连接和发现工具。', style: helperStyle),
                    if (_entry != null) ...[
                      Row(
                        children: [
                          OutlinedButton.icon(
                            style: AppControlStyle.secondaryOutlined(
                              context,
                              compact: true,
                            ),
                            onPressed: _busy || _dirty || deleting
                                ? null
                                : _check,
                            icon: _checking
                                ? const QiaoyueAnimatedIcon.loop(
                                    QiaoyueMotions.testConnection,
                                    size: 15,
                                    semanticLabel: '正在检查连接',
                                  )
                                : const QiaoyueIcon(
                                    QiaoyueIcons.testConnection,
                                    size: 15,
                                  ),
                            label: Text(_checking ? '正在检查…' : '检查连接与工具'),
                          ),
                          if (_checking) ...[
                            const SizedBox(width: 8),
                            TextButton(
                              onPressed: () => ref
                                  .read(mcpControllerProvider(_id).notifier)
                                  .cancelCheck(),
                              child: const Text('取消检查'),
                            ),
                          ],
                        ],
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      _McpErrorDiagnostic(error: _error!),
                    ],
                    if (_notice != null || _entry?.protocolVersion != null) ...[
                      const SizedBox(height: 12),
                      QiaoyueStatusBanner(
                        icon: QiaoyueIcons.success,
                        motion: QiaoyueMotions.success,
                        title: '连接正常',
                        message: _entry?.protocolVersion != null
                            ? [
                                'MCP ${_entry!.protocolVersion}',
                                '${_entry!.tools.length} 个工具',
                                if (_entry!.resources.isNotEmpty ||
                                    _entry!.resourceTemplates.isNotEmpty)
                                  '${_entry!.resources.length + _entry!.resourceTemplates.length} 项资源',
                                if (_entry!.prompts.isNotEmpty)
                                  '${_entry!.prompts.length} 个提示词',
                              ].join(' · ')
                            : _notice,
                        tone: QiaoyuePillTone.ready,
                      ),
                    ],
                    if (_entry?.protocolVersion case final version?) ...[
                      const SizedBox(height: 20),
                      _McpToolDirectory(
                        protocolVersion: version,
                        tools: _entry!.tools,
                      ),
                      if (_entry!.resources.isNotEmpty ||
                          _entry!.resourceTemplates.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        _McpResourceDirectory(
                          resources: _entry!.resources,
                          templates: _entry!.resourceTemplates,
                        ),
                      ],
                      if (_entry!.prompts.isNotEmpty) ...[
                        const SizedBox(height: 20),
                        _McpPromptDirectory(prompts: _entry!.prompts),
                      ],
                    ],
                    if (_entry != null) ...[
                      const SizedBox(height: 20),
                      const QiaoyueSectionHeader(title: '哪些助手可以用'),
                      const SizedBox(height: 8),
                      assistants.when(
                        loading: () => Text('读取中…', style: helperStyle),
                        error: (_, _) => Text('助手范围读取失败', style: helperStyle),
                        data: (items) {
                          final enabledList = items
                              .where((a) => a.mcpServerIds.contains(_id))
                              .toList();
                          if (enabledList.isEmpty) {
                            return Text(
                              '尚未向任何助手开放，在助手编辑页中启用。',
                              style: helperStyle,
                            );
                          }
                          return Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final item in enabledList)
                                Container(
                                  constraints: const BoxConstraints(
                                    minHeight: 32,
                                  ),
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 12,
                                    vertical: 5,
                                  ),
                                  decoration: BoxDecoration(
                                    color: qy.user,
                                    borderRadius: AppRadius.innerAll,
                                    border: Border.all(color: qy.ink),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      QiaoyueIcon(
                                        QiaoyueIcons.confirm,
                                        size: 14,
                                        color: qy.ink,
                                      ),
                                      const SizedBox(width: 4),
                                      Flexible(
                                        child: Text(
                                          item.name,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: TextStyle(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w600,
                                            color: qy.ink,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          );
                        },
                      ),
                      const SizedBox(height: 24),
                      const QiaoyueSectionHeader(title: '危险操作', danger: true),
                      const SizedBox(height: 8),
                      QiaoyueGroupedCard(
                        children: [
                          QiaoyueSettingsRow(
                            icon: QiaoyueIcons.delete,
                            title: '删除 MCP 服务',
                            subtitle: '关闭连接并删除凭据，历史工具记录保留',
                            danger: true,
                            showChevron: false,
                            onTap: _busy ? null : _delete,
                          ),
                        ],
                      ),
                    ],
                  ],
                ),
              ),
      ),
    );
  }
}

class _McpToolDirectory extends StatelessWidget {
  const _McpToolDirectory({required this.protocolVersion, required this.tools});

  final String protocolVersion;
  final List<ToolSnapshot> tools;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSectionHeader(
          title: '工具 · ${tools.length}',
          trailing: Text(
            'MCP $protocolVersion',
            style: TextStyle(fontSize: 12, color: qy.ink2),
          ),
        ),
        const SizedBox(height: 8),
        if (tools.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
            child: Text(
              '尚未发现工具',
              style: TextStyle(fontSize: 13, color: qy.ink2),
            ),
          )
        else
          QiaoyueGroupedCard(
            children: [
              for (final tool in tools)
                Theme(
                  data: Theme.of(context)
                      .copyWith(dividerColor: Colors.transparent),
                  child: ExpansionTile(
                    key: ValueKey('mcp-tool-${tool.name}'),
                    tilePadding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 2,
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(14, 0, 14, 12),
                    leading: Container(
                      width: 32,
                      height: 32,
                      decoration: BoxDecoration(
                        color: qy.user,
                        borderRadius: AppRadius.innerAll,
                      ),
                      alignment: Alignment.center,
                      child: QiaoyueIcon(
                        QiaoyueIcons.mcp,
                        size: 16,
                        color: qy.ink,
                      ),
                    ),
                    title: Text(
                      tool.source.originalName,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: QiaoyueTypography.mono(
                        fontSize: 14,
                        height: 20,
                        fontWeight: FontWeight.w500,
                        color: qy.ink,
                      ),
                    ),
                    subtitle: Text(
                      tool.description.isEmpty ? '无说明' : tool.description,
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        fontSize: 12.5,
                        height: 18 / 12.5,
                        color: qy.ink2,
                      ),
                    ),
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(10),
                        decoration: BoxDecoration(
                          color: qy.code,
                          borderRadius: AppRadius.innerAll,
                          border: Border.all(color: qy.line),
                        ),
                        child: SelectableText(
                          const JsonEncoder.withIndent('  ')
                              .convert(tool.inputSchema),
                          style: QiaoyueTypography.mono(
                            fontSize: 12,
                            height: 18,
                            color: qy.ink3,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
      ],
    );
  }
}

class _McpResourceDirectory extends StatelessWidget {
  const _McpResourceDirectory({
    required this.resources,
    required this.templates,
  });

  final List<McpResource> resources;
  final List<McpResourceTemplate> templates;

  @override
  Widget build(BuildContext context) {
    final total = resources.length + templates.length;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSectionHeader(title: '资源与模板 · $total'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            for (final resource in resources)
              QiaoyueSettingsRow(
                icon: QiaoyueIcons.database,
                title: resource.displayName,
                subtitle: [
                  resource.uri,
                  if (resource.mimeType != null) resource.mimeType!,
                ].join(' · '),
                showChevron: false,
              ),
            for (final template in templates)
              QiaoyueSettingsRow(
                icon: QiaoyueIcons.fileCode,
                title: template.displayName,
                subtitle: template.uriTemplate,
                showChevron: false,
                trailing: const QiaoyueStatusPill(
                  label: '模板',
                  tone: QiaoyuePillTone.neutral,
                  showDot: false,
                ),
              ),
          ],
        ),
      ],
    );
  }
}

class _McpPromptDirectory extends StatelessWidget {
  const _McpPromptDirectory({required this.prompts});

  final List<McpPrompt> prompts;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueSectionHeader(title: '提示词模板 · ${prompts.length}'),
        const SizedBox(height: 8),
        QiaoyueGroupedCard(
          children: [
            for (final prompt in prompts)
              QiaoyueSettingsRow(
                icon: QiaoyueIcons.prompt,
                title: prompt.displayName,
                subtitle: [
                  if (prompt.arguments.isNotEmpty)
                    '参数：${prompt.arguments.map((a) => a.required ? '${a.name}*' : a.name).join(', ')}',
                  if (prompt.description != null &&
                      prompt.description!.trim().isNotEmpty)
                    prompt.description!.trim(),
                ].join(' · '),
                showChevron: false,
              ),
          ],
        ),
      ],
    );
  }
}

class _McpErrorDiagnostic extends StatelessWidget {
  const _McpErrorDiagnostic({required this.error});

  final String error;

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final split = error.indexOf('\n');
    final headline = split < 0 ? error : error.substring(0, split).trim();
    final detail = split < 0 ? '' : error.substring(split + 1).trim();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        QiaoyueStatusBanner(
          icon: QiaoyueIcons.error,
          title: headline.isEmpty ? '连接测试失败' : headline,
          tone: QiaoyuePillTone.warning,
        ),
        if (detail.isNotEmpty) ...[
          const SizedBox(height: 8),
          Container(
            constraints: const BoxConstraints(maxHeight: 180),
            padding: const EdgeInsets.all(10),
            decoration: BoxDecoration(
              color: qy.code,
              borderRadius: AppRadius.panelAll,
              border: Border.all(color: qy.line),
            ),
            child: SingleChildScrollView(
              child: SelectableText(
                detail,
                style: QiaoyueTypography.mono(
                  fontSize: 11.5,
                  height: 17,
                  color: qy.ink3,
                  tabular: false,
                ),
              ),
            ),
          ),
        ],
      ],
    );
  }
}
