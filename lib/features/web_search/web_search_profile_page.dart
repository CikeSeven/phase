import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../core/error/failure.dart';
import '../../core/theme/app_control_style.dart';
import '../../core/theme/app_radius.dart';
import '../../core/theme/qiaoyue_colors.dart';
import '../../core/utils/id.dart';
import '../../core/widgets/app_bottom_bar.dart';
import '../../core/widgets/app_dialog.dart';
import '../../core/widgets/app_dropdown.dart';
import '../../core/widgets/app_empty_state.dart';
import '../../core/widgets/app_icon_badge.dart';
import '../../core/widgets/app_loading_indicator.dart';
import '../../core/widgets/app_scaffold.dart';
import '../../core/widgets/qiaoyue_primitives.dart';
import '../../data/models/web_search_settings.dart';
import '../tools/tool.dart';
import 'web_search_controller.dart';
import 'web_search_form_widgets.dart';
import '../../core/widgets/icons/icons.dart';

class WebSearchProfilePage extends ConsumerStatefulWidget {
  const WebSearchProfilePage({this.profileId, super.key});
  final String? profileId;

  @override
  ConsumerState<WebSearchProfilePage> createState() =>
      _WebSearchProfilePageState();
}

class _WebSearchProfilePageState extends ConsumerState<WebSearchProfilePage> {
  final _form = GlobalKey<FormState>();
  final _name = TextEditingController();
  final _endpoint = TextEditingController();
  final _apiKey = TextEditingController();
  final _model = TextEditingController();
  final _region = TextEditingController();
  final _language = TextEditingController();
  final _engines = TextEditingController();
  final _maxTokens = TextEditingController();
  final _maxUses = TextEditingController();
  late final String _id;
  WebSearchProfile? _profile;
  WebSearchProviderKind _kind = WebSearchProviderKind.deepseek;
  String _searchDepth = 'basic';
  String _searchType = 'auto';
  bool _loading = true;
  bool _saving = false;
  bool _checking = false;
  bool _dirty = false;
  bool _hasKey = false;
  bool _keyVisible = false;
  bool _clearKey = false;
  String? _error;
  String? _notice;
  RunCancellation? _checkCancellation;
  bool get _busy => _saving || _checking;

  @override
  void initState() {
    super.initState();
    _id = widget.profileId ?? generateId();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final state = await ref.read(webSearchControllerProvider.future);
      final profile = state.settings.profiles
          .where((item) => item.id == _id)
          .firstOrNull;
      if (widget.profileId != null && profile == null) {
        throw const OperationFailure('搜索服务已不存在');
      }
      final configured =
          profile != null &&
          await ref
              .read(webSearchControllerProvider.notifier)
              .credentialStatus(profile);
      if (!mounted) return;
      _profile = profile;
      _kind = profile?.kind ?? _kind;
      _name.text = profile?.name ?? _kind.label;
      _endpoint.text = profile?.baseUrl ?? _kind.defaultBaseUrl;
      _model.text = profile?.resolvedModel ?? _kind.defaultModel;
      _region.text = profile?.region ?? '';
      _language.text = profile?.language ?? '';
      _engines.text = profile?.engines ?? '';
      _maxTokens.text = '${profile?.maxTokens ?? 4096}';
      _maxUses.text = '${profile?.maxUses ?? 5}';
      setState(() {
        _hasKey = configured;
        _searchDepth = profile?.searchDepth ?? 'basic';
        _searchType = profile?.searchType ?? 'auto';
        _loading = false;
      });
    } on Failure catch (error) {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = error.userMessage;
        });
      }
    } on Object {
      if (mounted) {
        setState(() {
          _loading = false;
          _error = '搜索配置读取失败';
        });
      }
    }
  }

  void _changed([String? _]) => setState(() {
    _dirty = true;
    _error = null;
    _notice = null;
  });

  void _changeKind(WebSearchProviderKind kind) {
    if (kind == _kind || _profile != null) return;
    _kind = kind;
    _name.text = kind.label;
    _endpoint.text = kind.defaultBaseUrl;
    _model.text = kind.defaultModel;
    _region.clear();
    _language.clear();
    _engines.clear();
    _apiKey.clear();
    _clearKey = false;
    _changed();
  }

  WebSearchProfile _draft() =>
      (_profile ??
              WebSearchProfile(
                id: _id,
                name: _name.text.trim(),
                kind: _kind,
                baseUrl: _endpoint.text.trim(),
              ))
          .copyWith(
            name: _name.text.trim(),
            baseUrl: _endpoint.text.trim().replaceFirst(RegExp(r'/+$'), ''),
            enabled: true,
            model: _model.text.trim(),
            region: _region.text.trim(),
            language: _language.text.trim(),
            engines: _engines.text.trim(),
            searchDepth: _searchDepth,
            searchType: _searchType,
            maxTokens: int.tryParse(_maxTokens.text.trim()) ?? 4096,
            maxUses: int.tryParse(_maxUses.text.trim()) ?? 5,
          );

  void _closePage() {
    if (!mounted) return;
    setState(() {
      _dirty = false;
      _saving = false;
    });
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) context.pop();
    });
  }

  Future<void> _save() async {
    if (_busy || !_form.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref
          .read(webSearchControllerProvider.notifier)
          .saveProfile(_draft(), apiKey: _apiKey.text, clearKey: _clearKey);
      _apiKey.clear();
      _closePage();
    } on Failure catch (error) {
      if (mounted) setState(() => _error = error.userMessage);
    } on Object {
      if (mounted) setState(() => _error = '搜索服务保存失败');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _check() async {
    if (_busy || !_form.currentState!.validate()) return;
    final cancellation = RunCancellation();
    _checkCancellation = cancellation;
    setState(() {
      _checking = true;
      _error = null;
      _notice = null;
    });
    try {
      final result = await ref
          .read(webSearchControllerProvider.notifier)
          .checkProfile(
            _draft().copyWith(clearCredential: _clearKey),
            apiKey: _apiKey.text,
            cancellation: cancellation.whenCancelled,
          );
      if (mounted && !cancellation.isCancelled) {
        setState(() => _notice = '连接正常 · 返回 ${result.sources.length} 个来源');
      }
    } on WebFailure catch (error) {
      if (!mounted) return;
      if (error.code == 'cancelled') {
        setState(() => _notice = '检查已停止');
      } else {
        setState(() => _error = error.userMessage);
      }
    } on Failure catch (error) {
      if (mounted) setState(() => _error = error.userMessage);
    } on Object {
      if (mounted) setState(() => _error = '无法检查搜索服务');
    } finally {
      _checkCancellation = null;
      if (mounted) setState(() => _checking = false);
    }
  }

  Future<void> _delete() async {
    if (_busy || _profile == null) return;
    final confirmed = await showAppDialog<bool>(
      context: context,
      builder: (context) => AppDialog(
        title: '删除搜索服务？',
        description: '同时删除此服务的搜索凭据，历史搜索结果保留。',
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
    if (!mounted || confirmed != true) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      await ref.read(webSearchControllerProvider.notifier).deleteProfile(_id);
      _closePage();
    } on Failure catch (error) {
      if (mounted) {
        setState(() {
          _profile = ref
              .read(webSearchControllerProvider)
              .value
              ?.settings
              .profiles
              .where((item) => item.id == _id)
              .firstOrNull;
          _error = '删除未完成，可重试。${error.userMessage}';
        });
      }
    } on Object {
      if (mounted) setState(() => _error = '删除未完成，可重试');
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  @override
  void dispose() {
    _checkCancellation?.cancel();
    for (final controller in [
      _name,
      _endpoint,
      _apiKey,
      _model,
      _region,
      _language,
      _engines,
      _maxTokens,
      _maxUses,
    ]) {
      controller.dispose();
    }
    super.dispose();
  }

  Widget _textField(
    TextEditingController controller,
    String label, {
    bool required = false,
    bool mono = false,
    TextInputType? keyboardType,
    String? helperText,
    String? hintText,
  }) {
    final qy = context.qy;
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          QiaoyueFieldLabel(label, requiredField: required),
          TextFormField(
            controller: controller,
            enabled: !_busy && _profile?.deleting != true,
            keyboardType: keyboardType,
            autocorrect: false,
            style: mono
                ? QiaoyueTypography.mono(
                    fontSize: 14,
                    height: 22,
                    color: qy.ink,
                  )
                : null,
            decoration: InputDecoration(hintText: hintText),
            onChanged: _changed,
            validator: required
                ? (value) =>
                      value?.trim().isNotEmpty == true ? null : '填写$label'
                : null,
          ),
          if (helperText != null) ...[
            const SizedBox(height: 6),
            Text(
              helperText,
              style: TextStyle(fontSize: 12, height: 18 / 12, color: qy.ink2),
            ),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final missing = widget.profileId != null && _profile == null;
    final deleting = _profile?.deleting == true;
    final monoStyle = QiaoyueTypography.mono(
      fontSize: 14,
      height: 22,
      color: qy.ink,
    );

    return WebDraftBackGuard(
      dirty: _dirty,
      busy: _busy,
      onBusyBack: () => _checkCancellation?.cancel(),
      child: AppScaffold(
        title: widget.profileId == null
            ? '新增搜索服务'
            : (_name.text.trim().isEmpty ? '编辑搜索服务' : _name.text.trim()),
        subtitle: widget.profileId == null ? null : '网页搜索',
        bottomBar: _loading || missing
            ? null
            : AppBottomBar(
                child: SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    style: AppControlStyle.inkPrimary(context),
                    onPressed: _busy || deleting ? null : _save,
                    icon: _saving
                        ? const AppLoadingIndicator.small()
                        : const QiaoyueIcon(QiaoyueIcons.confirm, size: 18),
                    label: Text(_saving ? '保存中…' : '保存服务'),
                  ),
                ),
              ),
        body: _loading
            ? const Center(child: AppLoadingIndicator())
            : missing
            ? AppEmptyState(
                icon: QiaoyueIcons.error,
                title: '无法读取搜索服务',
                message: _error ?? '搜索服务不存在',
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
                    const QiaoyueSectionHeader(title: '基本信息'),
                    const SizedBox(height: 12),
                    if (widget.profileId == null) ...[
                      const QiaoyueFieldLabel('搜索提供方'),
                      AppDropdown<WebSearchProviderKind>(
                        label: '搜索提供方',
                        value: _kind,
                        options: {
                          for (final kind in WebSearchProviderKind.values)
                            kind: kind.label,
                        },
                        onChanged: _busy ? null : _changeKind,
                      ),
                      const SizedBox(height: 10),
                    ],
                    Container(
                      padding: const EdgeInsets.all(12),
                      decoration: BoxDecoration(
                        color: qy.surface,
                        borderRadius: AppRadius.panelAll,
                        border: Border.all(color: qy.line),
                      ),
                      child: Row(
                        children: [
                          WebSearchProviderBadge(kind: _kind),
                          const SizedBox(width: 12),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  _kind.label,
                                  style: TextStyle(
                                    fontSize: 15,
                                    fontWeight: FontWeight.w500,
                                    color: qy.ink,
                                  ),
                                ),
                                Text(
                                  webSearchProviderDescription(_kind),
                                  style: TextStyle(
                                    fontSize: 12.5,
                                    height: 18 / 12.5,
                                    color: qy.ink2,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          if (!_kind.requiresKey)
                            const QiaoyueStatusPill(
                              label: '免密钥',
                              tone: QiaoyuePillTone.ready,
                              showDot: false,
                            ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                    _textField(_name, '服务名称', required: true),
                    const SizedBox(height: 4),
                    const QiaoyueSectionHeader(title: '接口与凭据'),
                    const SizedBox(height: 12),
                    _textField(
                      _endpoint,
                      '基础地址',
                      required: true,
                      mono: true,
                      keyboardType: TextInputType.url,
                    ),
                    if (_kind != WebSearchProviderKind.duckDuckGo &&
                        _kind != WebSearchProviderKind.bing) ...[
                      QiaoyueFieldLabel(
                        _kind == WebSearchProviderKind.searxng
                            ? 'Bearer 令牌（可选）'
                            : !_kind.requiresKey
                            ? 'API Key（可选）'
                            : 'API Key',
                      ),
                      TextFormField(
                        controller: _apiKey,
                        enabled: !_busy && !deleting && !_clearKey,
                        obscureText: !_keyVisible,
                        enableSuggestions: false,
                        autocorrect: false,
                        style: monoStyle,
                        decoration: InputDecoration(
                          hintText: _hasKey
                              ? (_clearKey ? '保存后将移除原密钥' : '已保存 · 留空保留')
                              : '输入密钥',
                          suffixIcon: IconButton(
                            tooltip: _keyVisible ? '隐藏密钥' : '显示密钥',
                            onPressed: _busy
                                ? null
                                : () => setState(
                                    () => _keyVisible = !_keyVisible,
                                  ),
                            icon: QiaoyueAnimatedIcon.trigger(
                              QiaoyueMotions.blink,
                              trigger: _keyVisible,
                              icon: _keyVisible
                                  ? QiaoyueIcons.hide
                                  : QiaoyueIcons.preview,
                              size: 18,
                              color: qy.ink2,
                            ),
                          ),
                        ),
                        onChanged: _changed,
                      ),
                      if (_hasKey) ...[
                        const SizedBox(height: 6),
                        Align(
                          alignment: AlignmentDirectional.centerEnd,
                          child: TextButton(
                            onPressed: _busy || deleting
                                ? null
                                : () => setState(() {
                                    _clearKey = !_clearKey;
                                    if (_clearKey) _apiKey.clear();
                                    _changed();
                                  }),
                            style: TextButton.styleFrom(
                              foregroundColor: _clearKey ? qy.ink : qy.err,
                              minimumSize: const Size(48, 32),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 8,
                              ),
                            ),
                            child: Text(_clearKey ? '取消移除' : '移除已存密钥'),
                          ),
                        ),
                      ],
                      const SizedBox(height: 16),
                    ],
                    if (_kind.usesModel ||
                        _kind == WebSearchProviderKind.deepseek ||
                        _kind == WebSearchProviderKind.exa ||
                        _kind == WebSearchProviderKind.tavily ||
                        _kind == WebSearchProviderKind.duckDuckGo ||
                        _kind == WebSearchProviderKind.brave ||
                        _kind == WebSearchProviderKind.searxng ||
                        _kind == WebSearchProviderKind.bing ||
                        _kind == WebSearchProviderKind.serper) ...[
                      const QiaoyueSectionHeader(title: '搜索行为与参数'),
                      const SizedBox(height: 12),
                      if (_kind.usesModel) ...[
                        _textField(_model, '搜索模型', required: true, mono: true),
                        WebNumberField(
                          controller: _maxTokens,
                          label: '搜索回答 token 上限',
                          suffixText: 'tokens',
                          minimum: 256,
                          maximum: 32768,
                          enabled: !_busy && !deleting,
                          onChanged: _changed,
                        ),
                      ],
                      if (_kind == WebSearchProviderKind.deepseek)
                        WebNumberField(
                          controller: _maxUses,
                          label: '单个查询最多原生搜索次数',
                          suffixText: '次',
                          minimum: 1,
                          maximum: 20,
                          helperText: '单次查询中 DeepSeek 最多调用的原生搜索次数 (1–20)',
                          enabled: !_busy && !deleting,
                          onChanged: _changed,
                        ),
                      if (_kind == WebSearchProviderKind.exa) ...[
                        const QiaoyueFieldLabel('检索模式'),
                        AppDropdown<String>(
                          label: '检索模式',
                          value: _searchType,
                          options: const {
                            'auto': '自动 (Auto)',
                            'keyword': '关键词 (Keyword)',
                            'neural': '语义 (Neural)',
                          },
                          onChanged: _busy || deleting
                              ? null
                              : (value) {
                                  if (value == _searchType) return;
                                  setState(() {
                                    _searchType = value;
                                    _changed();
                                  });
                                },
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (_kind == WebSearchProviderKind.tavily) ...[
                        const QiaoyueFieldLabel('搜索深度'),
                        AppDropdown<String>(
                          label: '搜索深度',
                          value: _searchDepth,
                          options: const {
                            'basic': '标准深度 (Basic)',
                            'advanced': '深入检索 (Advanced)',
                          },
                          onChanged: _busy || deleting
                              ? null
                              : (value) {
                                  if (value == _searchDepth) return;
                                  setState(() {
                                    _searchDepth = value;
                                    _changed();
                                  });
                                },
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (_kind == WebSearchProviderKind.duckDuckGo ||
                          _kind == WebSearchProviderKind.brave)
                        _textField(
                          _region,
                          _kind == WebSearchProviderKind.brave
                              ? '国家代码（可选，如 cn）'
                              : '地区（可选，如 cn-zh）',
                          mono: true,
                        ),
                      if (_kind == WebSearchProviderKind.brave ||
                          _kind == WebSearchProviderKind.searxng ||
                          _kind == WebSearchProviderKind.bing ||
                          _kind == WebSearchProviderKind.serper)
                        _textField(
                          _language,
                          _kind == WebSearchProviderKind.serper
                              ? '地区代码（可选，如 cn、us）'
                              : '语言代码（可选，如 zh-CN、zh）',
                          mono: true,
                        ),
                      if (_kind == WebSearchProviderKind.searxng)
                        _textField(
                          _engines,
                          '搜索引擎（可选，逗号分隔，如 google,bing）',
                          mono: true,
                        ),
                    ],
                    const SizedBox(height: 4),
                    Row(
                      children: [
                        OutlinedButton.icon(
                          style: AppControlStyle.secondaryOutlined(
                            context,
                            compact: true,
                          ),
                          onPressed: deleting || _saving
                              ? null
                              : _checking
                              ? () => _checkCancellation?.cancel()
                              : _check,
                          icon: _checking
                              ? const QiaoyueAnimatedIcon.loop(
                                  QiaoyueMotions.testConnection,
                                  size: 15,
                                  semanticLabel: '正在测试连接',
                                )
                              : const QiaoyueIcon(
                                  QiaoyueIcons.testConnection,
                                  size: 15,
                                ),
                          label: Text(_checking ? '停止测试' : '测试连接'),
                        ),
                      ],
                    ),
                    if (_notice != null) ...[
                      const SizedBox(height: 12),
                      QiaoyueStatusBanner(
                        icon: QiaoyueIcons.success,
                        motion: QiaoyueMotions.success,
                        title: _notice!,
                        tone: QiaoyuePillTone.ready,
                      ),
                    ],
                    if (_error != null) ...[
                      const SizedBox(height: 12),
                      QiaoyueStatusBanner(
                        icon: QiaoyueIcons.error,
                        title: _error!,
                        tone: QiaoyuePillTone.warning,
                      ),
                    ],
                    if (_profile != null) ...[
                      const SizedBox(height: 24),
                      const QiaoyueSectionHeader(title: '危险操作', danger: true),
                      const SizedBox(height: 8),
                      QiaoyueGroupedCard(
                        children: [
                          QiaoyueSettingsRow(
                            icon: QiaoyueIcons.delete,
                            title: deleting ? '重试删除搜索服务' : '删除搜索服务',
                            subtitle: '同时删除本机保存的搜索密钥',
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
