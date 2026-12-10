import 'package:flutter/material.dart';

import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/id.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_dropdown.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/provider_gateway.dart';
import '../../core/widgets/icons/icons.dart';

/// 代理设置编辑结果；账号密码仅随内存返回，由上层写入 SecureKeyStorage。
class ProviderProxyDraftResult {
  const ProviderProxyDraftResult({
    required this.config,
    this.pendingCredentials,
    this.removedCredentialsRef,
  });

  final ProviderProxyConfig config;
  final ProxyCredentials? pendingCredentials;
  final String? removedCredentialsRef;
}

/// 服务商级 HTTP / SOCKS5 代理配置弹窗。
class ProviderProxyDialog extends StatefulWidget {
  const ProviderProxyDialog({
    required this.initialConfig,
    this.initialPendingCredentials,
    super.key,
  });

  final ProviderProxyConfig initialConfig;
  final ProxyCredentials? initialPendingCredentials;

  @override
  State<ProviderProxyDialog> createState() => _ProviderProxyDialogState();
}

class _ProviderProxyDialogState extends State<ProviderProxyDialog> {
  late ProxyMode _mode = widget.initialConfig.mode;
  final _quickUrlController = TextEditingController();
  late final _hostController = TextEditingController(
    text: widget.initialConfig.host ?? '',
  );
  late final _portController = TextEditingController(
    text: widget.initialConfig.port?.toString() ?? '',
  );
  late final _usernameController = TextEditingController(
    text: widget.initialPendingCredentials?.username ?? '',
  );
  late final _passwordController = TextEditingController(
    text: widget.initialPendingCredentials?.password ?? '',
  );
  bool _passwordVisible = false;
  bool _clearAuth = false;
  String? _error;

  bool get _hasExistingAuth =>
      widget.initialConfig.credentialsRef != null ||
      widget.initialPendingCredentials != null;

  @override
  void dispose() {
    _quickUrlController.dispose();
    _hostController.dispose();
    _portController.dispose();
    _usernameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  void _parseQuickUrl() {
    final parsed = ProviderProxyConfig.parseUrl(_quickUrlController.text);
    if (parsed == null) {
      setState(() => _error = '支持 http://、https:// 或 socks5:// 代理地址');
      return;
    }
    setState(() {
      _mode = parsed.mode;
      _hostController.text = parsed.host;
      _portController.text = parsed.port.toString();
      if (parsed.username != null || parsed.password != null) {
        _usernameController.text = parsed.username ?? '';
        _passwordController.text = parsed.password ?? '';
        _clearAuth = false;
      }
      _error = null;
    });
  }

  void _save() {
    final oldRef = widget.initialConfig.credentialsRef;
    if (_mode == ProxyMode.system || _mode == ProxyMode.direct) {
      Navigator.of(context).pop(
        ProviderProxyDraftResult(
          config: ProviderProxyConfig(mode: _mode),
          removedCredentialsRef: oldRef,
        ),
      );
      return;
    }

    final endpointError = validateProxyEndpoint(
      _mode,
      _hostController.text,
      _portController.text,
    );
    if (endpointError != null) {
      setState(() => _error = endpointError);
      return;
    }

    final host = _hostController.text.trim();
    final port = int.parse(_portController.text.trim());
    final user = _usernameController.text.trim();
    final pass = _passwordController.text;
    if (user.contains('\r') ||
        user.contains('\n') ||
        pass.contains('\r') ||
        pass.contains('\n')) {
      setState(() => _error = '代理认证信息不能包含换行');
      return;
    }

    if (_clearAuth) {
      Navigator.of(context).pop(
        ProviderProxyDraftResult(
          config: ProviderProxyConfig(mode: _mode, host: host, port: port),
          removedCredentialsRef: oldRef,
        ),
      );
      return;
    }

    if (user.isNotEmpty || pass.isNotEmpty) {
      final nextRef = generateId();
      Navigator.of(context).pop(
        ProviderProxyDraftResult(
          config: ProviderProxyConfig(
            mode: _mode,
            host: host,
            port: port,
            credentialsRef: nextRef,
          ),
          pendingCredentials: ProxyCredentials(username: user, password: pass),
          removedCredentialsRef: oldRef,
        ),
      );
      return;
    }

    // 认证输入框均留空时保留原有认证槽位。
    Navigator.of(context).pop(
      ProviderProxyDraftResult(
        config: ProviderProxyConfig(
          mode: _mode,
          host: host,
          port: port,
          credentialsRef: oldRef,
        ),
        pendingCredentials: widget.initialPendingCredentials,
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 14,
      height: 22,
      color: qy.ink,
    );
    final isCustom = _mode == ProxyMode.http || _mode == ProxyMode.socks5;

    return AppDialog(
      title: '代理设置',
      icon: QiaoyueIcons.proxy,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const QiaoyueFieldLabel('代理模式'),
          AppDropdown<ProxyMode>(
            key: const ValueKey('proxy-mode-dropdown'),
            label: '代理模式',
            value: _mode,
            options: const {
              ProxyMode.system: '跟随系统',
              ProxyMode.direct: '直连（不使用代理）',
              ProxyMode.http: 'HTTP / HTTPS 代理',
              ProxyMode.socks5: 'SOCKS5 代理',
            },
            onChanged: (value) => setState(() {
              _mode = value;
              _error = null;
            }),
          ),
          if (isCustom) ...[
            const SizedBox(height: 14),
            const QiaoyueFieldLabel('快捷粘贴代理地址'),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    key: const ValueKey('proxy-quick-url'),
                    controller: _quickUrlController,
                    autocorrect: false,
                    style: monoStyle,
                    decoration: const InputDecoration(
                      hintText: 'socks5://127.0.0.1:1080',
                    ),
                    onSubmitted: (_) => _parseQuickUrl(),
                  ),
                ),
                const SizedBox(width: 8),
                OutlinedButton(
                  key: const ValueKey('proxy-parse-url'),
                  style: AppControlStyle.secondaryOutlined(
                    context,
                    compact: true,
                  ),
                  onPressed: _parseQuickUrl,
                  child: const Text('解析'),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Expanded(
                  flex: 3,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const QiaoyueFieldLabel('主机', requiredField: true),
                      TextField(
                        key: const ValueKey('proxy-host-input'),
                        controller: _hostController,
                        autocorrect: false,
                        style: monoStyle,
                        decoration: const InputDecoration(
                          hintText: '127.0.0.1',
                        ),
                        textInputAction: TextInputAction.next,
                        onChanged: (_) {
                          if (_error != null) setState(() => _error = null);
                        },
                      ),
                    ],
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  flex: 2,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const QiaoyueFieldLabel('端口', requiredField: true),
                      TextField(
                        key: const ValueKey('proxy-port-input'),
                        controller: _portController,
                        keyboardType: TextInputType.number,
                        style: monoStyle,
                        decoration: InputDecoration(
                          hintText: _mode == ProxyMode.socks5 ? '1080' : '7890',
                        ),
                        textInputAction: TextInputAction.next,
                        onChanged: (_) {
                          if (_error != null) setState(() => _error = null);
                        },
                      ),
                    ],
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            Row(
              children: [
                const Expanded(child: QiaoyueFieldLabel('代理认证（可选）')),
                if (_hasExistingAuth)
                  TextButton(
                    key: const ValueKey('proxy-toggle-clear-auth'),
                    style: TextButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 6),
                      minimumSize: const Size(0, 28),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    onPressed: () => setState(() {
                      _clearAuth = !_clearAuth;
                      if (_clearAuth) {
                        _usernameController.clear();
                        _passwordController.clear();
                      }
                    }),
                    child: Text(
                      _clearAuth ? '撤销清除' : '清除已存认证',
                      style: TextStyle(
                        fontSize: 12,
                        color: _clearAuth ? qy.ink : qy.err,
                      ),
                    ),
                  ),
              ],
            ),
            if (_clearAuth)
              Text(
                '应用后将清除已保存的代理认证凭据。',
                style: TextStyle(fontSize: 12.5, color: qy.err),
              )
            else ...[
              TextField(
                key: const ValueKey('proxy-username-input'),
                controller: _usernameController,
                autocorrect: false,
                style: monoStyle,
                decoration: InputDecoration(
                  hintText: _hasExistingAuth ? '留空保留原用户名' : '用户名（可选）',
                ),
                textInputAction: TextInputAction.next,
              ),
              const SizedBox(height: 10),
              TextField(
                key: const ValueKey('proxy-password-input'),
                controller: _passwordController,
                obscureText: !_passwordVisible,
                autocorrect: false,
                enableSuggestions: false,
                style: monoStyle,
                decoration: InputDecoration(
                  hintText: _hasExistingAuth ? '留空保留原密码' : '密码（可选）',
                  suffixIcon: IconButton(
                    tooltip: _passwordVisible ? '隐藏密码' : '显示密码',
                    onPressed: () =>
                        setState(() => _passwordVisible = !_passwordVisible),
                    icon: QiaoyueIcon(
                      _passwordVisible
                          ? QiaoyueIcons.hide
                          : QiaoyueIcons.preview,
                      size: 18,
                      color: qy.ink2,
                    ),
                  ),
                ),
              ),
            ],
          ],
          if (_error != null) ...[
            const SizedBox(height: 10),
            QiaoyueFieldError(_error!),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        FilledButton(
          key: const ValueKey('confirm-proxy-config'),
          onPressed: _save,
          child: const Text('应用'),
        ),
      ],
    );
  }
}
