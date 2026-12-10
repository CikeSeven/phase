import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/error/failure.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/app_radius.dart';
import '../../../core/theme/app_spacing.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../../data/models/ssh_profile.dart';
import '../../../data/repositories/ssh_profile_repository.dart';
import 'ssh_connection_manager.dart';
import 'ssh_host_key_dialog.dart';
import '../../../core/widgets/icons/icons.dart';

/// 新增或编辑 SSH 远程主机配置页。
class SshProfileEditPage extends ConsumerStatefulWidget {
  const SshProfileEditPage({super.key, this.profileId});

  final String? profileId;

  @override
  ConsumerState<SshProfileEditPage> createState() => _SshProfileEditPageState();
}

class _SshProfileEditPageState extends ConsumerState<SshProfileEditPage> {
  final _name = TextEditingController();
  final _host = TextEditingController();
  final _port = TextEditingController(text: '22');
  final _username = TextEditingController();
  final _remoteRoot = TextEditingController(text: '/root');
  final _password = TextEditingController();
  final _privateKey = TextEditingController();
  final _passphrase = TextEditingController();

  SshAuthKind _authKind = SshAuthKind.privateKey;
  SshProfile? _existing;
  bool _loading = false;
  bool _saving = false;
  bool _testing = false;
  bool _obscurePassword = true;
  bool _obscurePassphrase = true;
  String? _error;
  SshConnectionTestResult? _testResult;

  @override
  void initState() {
    super.initState();
    if (widget.profileId != null) {
      _loadExisting(widget.profileId!);
    }
  }

  @override
  void dispose() {
    _name.dispose();
    _host.dispose();
    _port.dispose();
    _username.dispose();
    _remoteRoot.dispose();
    _password.dispose();
    _privateKey.dispose();
    _passphrase.dispose();
    super.dispose();
  }

  Future<void> _loadExisting(String id) async {
    setState(() => _loading = true);
    try {
      final repo = await ref.read(sshProfileRepositoryProvider.future);
      final profile = await repo.get(id);
      if (!mounted) return;
      if (profile != null) {
        _existing = profile;
        _name.text = profile.name;
        _host.text = profile.host;
        _port.text = profile.port.toString();
        _username.text = profile.username;
        _remoteRoot.text = profile.defaultRemoteRoot;
        _authKind = profile.authKind;
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  SshCredentials? _draftCredentials() {
    if (_authKind == SshAuthKind.password) {
      final pwd = _password.text;
      if (pwd.isEmpty) return null;
      return SshCredentials(password: pwd);
    }
    final key = _privateKey.text.trim();
    final pass = _passphrase.text;
    if (key.isEmpty && pass.isEmpty) return null;
    return SshCredentials(
      privateKey: key.isEmpty ? null : key,
      passphrase: pass.isEmpty ? null : pass,
    );
  }

  SshProfile? _buildPreviewProfile() {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim()) ?? 0;
    final user = _username.text.trim();
    final root = _remoteRoot.text.trim().isEmpty
        ? '/root'
        : _remoteRoot.text.trim();
    if (host.isEmpty || port < 1 || port > 65535 || user.isEmpty) {
      setState(() => _error = '请完整填写有效的主机地址、端口（1–65535）与用户名');
      return null;
    }
    if (!root.startsWith('/')) {
      setState(() => _error = '默认远端目录必须是绝对路径（以 / 开头）');
      return null;
    }
    final now = DateTime.now();
    return SshProfile(
      id: _existing?.id ?? 'preview',
      name: _name.text.trim().isEmpty ? host : _name.text.trim(),
      host: host,
      port: port,
      username: user,
      authKind: _authKind,
      credentialRef: _existing?.credentialRef,
      defaultRemoteRoot: root,
      hostKeyType:
          _existing != null &&
              _existing!.host == host &&
              _existing!.port == port
          ? _existing!.hostKeyType
          : null,
      hostKeyFingerprint:
          _existing != null &&
              _existing!.host == host &&
              _existing!.port == port
          ? _existing!.hostKeyFingerprint
          : null,
      createdAt: _existing?.createdAt ?? now,
      updatedAt: now,
    );
  }

  Future<void> _testConnection() async {
    if (_testing || _saving) return;
    setState(() {
      _error = null;
      _testResult = null;
    });
    final preview = _buildPreviewProfile();
    if (preview == null) return;

    setState(() => _testing = true);
    try {
      final manager = ref.read(sshConnectionManagerProvider);
      final result = await manager.testConnection(
        preview,
        overrideCredentials: _draftCredentials(),
        persistTrustedHostKey: _existing != null,
        onHostKeyChallenge: (challenge) {
          if (!mounted) return Future<bool>.value(false);
          return showSshHostKeyDialog(context, challenge);
        },
      );
      if (!mounted) return;
      if (result.ok && _existing != null) {
        final repo = await ref.read(sshProfileRepositoryProvider.future);
        final refreshed = await repo.get(_existing!.id);
        if (refreshed != null) _existing = refreshed;
      }
      setState(() => _testResult = result);
    } finally {
      if (mounted) setState(() => _testing = false);
    }
  }

  Future<void> _clearHostKey() async {
    final existing = _existing;
    if (existing == null) return;
    try {
      await ref.read(sshConnectionManagerProvider).disconnect(existing.id);
      final repo = await ref.read(sshProfileRepositoryProvider.future);
      await repo.clearTrustedHostKey(existing.id);
      final refreshed = await repo.get(existing.id);
      if (!mounted) return;
      setState(() => _existing = refreshed);
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: const Text('已清除已信任主机指纹')));
    } on Failure catch (failure) {
      if (!mounted) return;
      setState(() => _error = failure.userMessage);
    }
  }

  Future<void> _save() async {
    if (_saving) return;
    setState(() => _error = null);
    final port = int.tryParse(_port.text.trim()) ?? 0;
    final creds = _draftCredentials();
    if (_existing == null && (creds == null || creds.isEmpty)) {
      setState(
        () => _error = _authKind == SshAuthKind.password
            ? '填写 SSH 登录密码'
            : '粘贴 PEM 格式私钥',
      );
      return;
    }
    setState(() => _saving = true);
    try {
      final repo = await ref.read(sshProfileRepositoryProvider.future);
      final saved = await repo.save(
        id: _existing?.id,
        name: _name.text.trim().isEmpty ? _host.text.trim() : _name.text.trim(),
        host: _host.text,
        port: port,
        username: _username.text,
        authKind: _authKind,
        defaultRemoteRoot: _remoteRoot.text,
        credentials: creds,
      );
      if (_testResult?.ok == true &&
          _testResult?.hostKeyFingerprint != null &&
          _testResult?.hostKeyType != null &&
          !saved.hasTrustedHostKey) {
        await repo.updateTrustedHostKey(
          saved.id,
          keyType: _testResult!.hostKeyType!,
          fingerprint: _testResult!.hostKeyFingerprint!,
        );
      }
      await ref.read(sshConnectionManagerProvider).disconnect(saved.id);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: Text('已保存 ${saved.name}')));
      Navigator.pop(context, saved.id);
    } on Failure catch (failure) {
      if (!mounted) return;
      setState(() => _error = failure.userMessage);
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final isEditing = widget.profileId != null;

    return AppScaffold(
      title: isEditing ? '编辑 SSH 主机' : '添加 SSH 主机',
      body: _loading
          ? const Center(child: AppLoadingIndicator())
          : ListView(
              padding: const EdgeInsets.fromLTRB(
                AppSpacing.page,
                AppSpacing.s,
                AppSpacing.page,
                AppSpacing.xxl,
              ),
              children: [
                if (_error != null) ...[
                  QiaoyueFieldError(_error!),
                  const SizedBox(height: 12),
                ],
                const QiaoyueFieldLabel('主机名称', requiredField: true),
                TextField(
                  controller: _name,
                  textInputAction: TextInputAction.next,
                  decoration: const InputDecoration(hintText: '例如：开发机 / 生产服务器'),
                ),
                const SizedBox(height: 14),
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      flex: 3,
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const QiaoyueFieldLabel('主机地址', requiredField: true),
                          TextField(
                            controller: _host,
                            keyboardType: TextInputType.url,
                            textInputAction: TextInputAction.next,
                            style: QiaoyueTypography.mono(
                              fontSize: 13.5,
                              height: 20,
                              color: qy.ink,
                            ),
                            decoration: const InputDecoration(
                              hintText: '192.168.1.10 或 host.example.com',
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const QiaoyueFieldLabel('端口', requiredField: true),
                          TextField(
                            controller: _port,
                            keyboardType: TextInputType.number,
                            textInputAction: TextInputAction.next,
                            style: QiaoyueTypography.mono(
                              fontSize: 13.5,
                              height: 20,
                              color: qy.ink,
                            ),
                            decoration: const InputDecoration(hintText: '22'),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                const QiaoyueFieldLabel('用户名', requiredField: true),
                TextField(
                  controller: _username,
                  textInputAction: TextInputAction.next,
                  style: QiaoyueTypography.mono(
                    fontSize: 13.5,
                    height: 20,
                    color: qy.ink,
                  ),
                  decoration: const InputDecoration(hintText: 'ubuntu / root'),
                ),
                const SizedBox(height: 14),
                const QiaoyueFieldLabel('默认远端工作目录'),
                TextField(
                  controller: _remoteRoot,
                  textInputAction: TextInputAction.next,
                  style: QiaoyueTypography.mono(
                    fontSize: 13.5,
                    height: 20,
                    color: qy.ink,
                  ),
                  decoration: const InputDecoration(hintText: '/root'),
                ),
                const SizedBox(height: 16),
                const QiaoyueSectionHeader(title: '认证方式'),
                const SizedBox(height: 8),
                QiaoyueSegmentedControl<SshAuthKind>(
                  value: _authKind,
                  options: const [
                    (value: SshAuthKind.privateKey, label: '私钥（PEM）'),
                    (value: SshAuthKind.password, label: '密码登录'),
                  ],
                  onChanged: (next) => setState(() => _authKind = next),
                ),
                const SizedBox(height: 14),
                if (_authKind == SshAuthKind.password) ...[
                  QiaoyueFieldLabel('登录密码', requiredField: !isEditing),
                  TextField(
                    controller: _password,
                    obscureText: _obscurePassword,
                    decoration: InputDecoration(
                      hintText: isEditing && _existing?.credentialRef != null
                          ? '已保存，留空保持不变'
                          : '输入 SSH 登录密码',
                      suffixIcon: IconButton(
                        tooltip: _obscurePassword ? '显示密码' : '隐藏密码',
                        onPressed: () => setState(
                          () => _obscurePassword = !_obscurePassword,
                        ),
                        icon: QiaoyueAnimatedIcon.trigger(
                          QiaoyueMotions.blink,
                          trigger: _obscurePassword,
                          icon: _obscurePassword
                              ? QiaoyueIcons.preview
                              : QiaoyueIcons.hide,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ] else ...[
                  QiaoyueFieldLabel(
                    '私钥内容（OpenSSH / PEM）',
                    requiredField: !isEditing,
                  ),
                  TextField(
                    controller: _privateKey,
                    minLines: 4,
                    maxLines: 8,
                    style: QiaoyueTypography.mono(
                      fontSize: 12,
                      height: 18,
                      color: qy.ink,
                    ),
                    decoration: InputDecoration(
                      hintText: isEditing && _existing?.credentialRef != null
                          ? '已保存安全私钥，留空保持不变'
                          : '-----BEGIN OPENSSH PRIVATE KEY-----',
                    ),
                  ),
                  const SizedBox(height: 12),
                  const QiaoyueFieldLabel('私钥口令（如私钥未加密可留空）'),
                  TextField(
                    controller: _passphrase,
                    obscureText: _obscurePassphrase,
                    decoration: InputDecoration(
                      hintText: '可选',
                      suffixIcon: IconButton(
                        tooltip: _obscurePassphrase ? '显示口令' : '隐藏口令',
                        onPressed: () => setState(
                          () => _obscurePassphrase = !_obscurePassphrase,
                        ),
                        icon: QiaoyueAnimatedIcon.trigger(
                          QiaoyueMotions.blink,
                          trigger: _obscurePassphrase,
                          icon: _obscurePassphrase
                              ? QiaoyueIcons.preview
                              : QiaoyueIcons.hide,
                          size: 18,
                        ),
                      ),
                    ),
                  ),
                ],
                if (_existing?.hasTrustedHostKey == true) ...[
                  const SizedBox(height: 18),
                  const QiaoyueSectionHeader(title: '已信任主机指纹'),
                  const SizedBox(height: 8),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: qy.surface,
                      borderRadius: AppRadius.cardAll,
                      border: Border.all(color: qy.line),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            Expanded(
                              child: Text(
                                _existing!.hostKeyType ?? 'SSH Host Key',
                                style: QiaoyueTypography.mono(
                                  fontSize: 12,
                                  height: 16,
                                  fontWeight: FontWeight.w600,
                                  color: qy.ink2,
                                ),
                              ),
                            ),
                            TextButton(
                              onPressed: _clearHostKey,
                              child: Text(
                                '清除指纹',
                                style: TextStyle(fontSize: 12.5, color: qy.err),
                              ),
                            ),
                          ],
                        ),
                        SelectableText(
                          _existing!.hostKeyFingerprint!,
                          style: QiaoyueTypography.mono(
                            fontSize: 12,
                            height: 18,
                            color: qy.ink,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                if (_testResult != null) ...[
                  const SizedBox(height: 16),
                  QiaoyueStatusBanner(
                    icon: _testResult!.ok
                        ? QiaoyueIcons.success
                        : QiaoyueIcons.error,
                    motion: _testResult!.ok ? QiaoyueMotions.success : null,
                    title: _testResult!.ok ? '连接成功' : '连接失败',
                    message: _testResult!.ok
                        ? '远端目录：${_testResult!.remoteCwd ?? _remoteRoot.text}'
                        : _testResult!.message,
                    tone: _testResult!.ok
                        ? QiaoyuePillTone.ready
                        : QiaoyuePillTone.warning,
                  ),
                ],
                const SizedBox(height: 22),
                Row(
                  children: [
                    Expanded(
                      child: OutlinedButton.icon(
                        style: AppControlStyle.secondaryOutlined(context),
                        onPressed: _testing || _saving ? null : _testConnection,
                        icon: _testing
                            ? const QiaoyueAnimatedIcon.loop(
                                QiaoyueMotions.testConnection,
                                size: 17,
                                semanticLabel: '正在测试连接',
                              )
                            : const QiaoyueIcon(
                                QiaoyueIcons.testConnection,
                                size: 17,
                              ),
                        label: Text(_testing ? '测试中…' : '测试连接'),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: FilledButton(
                        style: AppControlStyle.inkPrimary(context),
                        onPressed: _saving ? null : _save,
                        child: Text(_saving ? '保存中…' : '保存配置'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}
