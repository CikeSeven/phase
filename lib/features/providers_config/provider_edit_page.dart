import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/error/failure.dart';
import '../../../core/error/provider_error.dart';
import '../../../core/theme/app_control_style.dart';
import '../../../core/theme/qiaoyue_colors.dart';
import '../../../core/utils/id.dart';
import '../../../core/widgets/app_dialog.dart';
import '../../../core/widgets/app_empty_state.dart';
import '../../../core/widgets/app_icon_badge.dart';
import '../../../core/widgets/app_loading_indicator.dart';
import '../../../core/widgets/app_option_sheet.dart';
import '../../../core/widgets/app_scaffold.dart';
import '../../../core/widgets/app_snack_bar.dart';
import '../../../core/widgets/qiaoyue_primitives.dart';
import '../../data/datasources/local/model_catalog_cache.dart';
import '../../../data/models/api_protocol.dart';
import '../../../data/models/openai_compat.dart';
import '../../../data/models/profile_model.dart';
import '../../../data/models/provider_gateway.dart';
import '../../../data/models/provider_profile.dart';
import '../../../data/repositories/provider_profile_repository.dart';
import '../../../providers/presets/provider_preset.dart';
import '../../../providers/provider_factory.dart';
import 'provider_api_keys_sheet.dart';
import 'provider_form_sections.dart';
import 'provider_gateway_draft.dart';
import 'provider_gateway_section.dart';
import 'provider_headers_sheet.dart';
import 'provider_model_dialog.dart';
import 'provider_model_editor.dart';
import 'provider_native_search_section.dart';
import 'provider_preset_sheet.dart';
import 'provider_proxy_dialog.dart';
import 'provider_timeout_dialog.dart';
import '../../core/widgets/icons/icons.dart';

/// 服务商配置编辑页：新增确认后创建，已有配置的有效修改自动保存并支持显式保存。
class ProviderEditPage extends ConsumerStatefulWidget {
  const ProviderEditPage({super.key, this.profileId});

  /// null 表示新增。
  final String? profileId;

  @override
  ConsumerState<ProviderEditPage> createState() => _ProviderEditPageState();
}

class _ProviderEditPageState extends ConsumerState<ProviderEditPage> {
  final _formKey = GlobalKey<FormState>();
  final _baseUrlFieldKey = GlobalKey<FormFieldState<String>>();
  final _nameController = TextEditingController();
  final _baseUrlController = TextEditingController();
  final _apiKeyController = TextEditingController();

  String? _profileId;
  String? _savedApiKey;
  String? _loadError;
  String _presetId = 'custom';
  ApiProtocol _protocol = ApiProtocol.openaiCompletions;
  OpenAiCompat? _compatOverrides;
  final ProviderGatewayDraft _gatewayDraft = ProviderGatewayDraft();
  final _modelList = ValueNotifier<List<ProfileModel>>(const []);
  String? _defaultModel;
  bool _apiKeyVisible = false;
  bool _loading = true;
  bool _saving = false;
  bool _modalOpen = false;
  bool _testing = false;
  int _testRequestId = 0;
  int? _testedModelCount;
  String? _testError;
  ProviderProfileRepository? _repository;
  DateTime? _createdAt;
  ScaffoldMessengerState? _messenger;
  Timer? _autoSaveTimer;
  Future<void>? _autoSaveFuture;
  ({ProviderProfile profile, String apiKey, int revision})? _pendingSave;
  int _revision = 0;
  String? _saveError;
  String? _deleteError;
  bool _dirty = false;
  bool _leaving = false;
  bool _deleting = false;
  bool _deletePending = false;

  List<ProfileModel> get _models => _modelList.value;
  ProviderPreset get _preset => presetById(_presetId);
  bool get _editing => widget.profileId != null;
  bool get _busy => (!_editing && _saving) || _modalOpen || _deletePending;

  @override
  void initState() {
    super.initState();
    _profileId = widget.profileId;
    _load();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _messenger = ScaffoldMessenger.of(context);
  }

  Future<void> _load() async {
    if (widget.profileId == null) {
      setState(() => _loading = false);
      return;
    }
    setState(() {
      _loading = true;
      _loadError = null;
    });
    try {
      final repository = await ref.read(
        providerProfileRepositoryProvider.future,
      );
      final profile = await repository.getProfile(widget.profileId!);
      if (profile == null) {
        if (mounted) {
          setState(() {
            _loadError = '服务商配置已不存在。';
            _loading = false;
          });
        }
        return;
      }
      final apiKey = await repository.readApiKey(profile.id);
      if (!mounted) return;
      setState(() {
        _repository = repository;
        _createdAt = profile.createdAt;
        _nameController.text = profile.name;
        _baseUrlController.text = profile.baseUrl;
        _apiKeyController.text = apiKey ?? '';
        _savedApiKey = apiKey;
        _presetId = profile.presetId;
        _protocol = profile.protocol;
        _compatOverrides = profile.compatOverrides;
        _gatewayDraft.load(profile.gatewayConfig);
        final models = List.of(profile.models);
        final fallback = profile.defaultModel;
        if (fallback != null &&
            fallback.isNotEmpty &&
            models.every((model) => model.id != fallback)) {
          final catalog = ref.read(modelCatalogProvider).value;
          final modalities = catalog?.lookupInputModalities(
            profile.presetId,
            fallback,
          );
          models.insert(
            0,
            ProfileModel(
              id: fallback,
              supportsReasoning:
                  catalog?.lookupSupportsReasoning(
                    profile.presetId,
                    fallback,
                  ) ??
                  false,
              supportsImages: modalities?.image ?? true,
              supportsAudio: modalities?.audio ?? false,
              supportsVideo: modalities?.video ?? false,
            ),
          );
        }
        _modelList.value = models;
        _defaultModel = profile.defaultModel;
        _loading = false;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        _loadError = error is Failure ? error.userMessage : '读取配置或安全存储失败。';
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _leaving = true;
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
    _startAutoSave();
    if (_dirty && _pendingSave == null && !_saving && !_deletePending) {
      _showSaveFailure(_saveError ?? '更改未保存，需修正表单中的错误。');
    }
    _modelList.dispose();
    _nameController.dispose();
    _baseUrlController.dispose();
    _apiKeyController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final qy = context.qy;
    final headerTitle = !_editing
        ? '新增服务商'
        : (_nameController.text.trim().isEmpty
              ? '编辑服务商'
              : _nameController.text.trim());
    final headerSubtitle = _loading || _loadError != null
        ? null
        : _editing
        ? (_deletePending
              ? (_deleting ? '删除中…' : '删除未完成')
              : _dirty
              ? (_saveError != null ? '未保存' : '保存中…')
              : '服务商 · 已保存')
        : (_saving ? '保存中…' : '从预设或自定义开始');

    return AppScaffold(
      title: headerTitle,
      subtitle: headerSubtitle,
      actions: [
        if (!_loading && _loadError == null)
          IconButton(
            key: const ValueKey('save-provider'),
            tooltip: '保存',
            onPressed: _busy || _saving ? null : _save,
            icon: _saving
                ? const AppLoadingIndicator.small(semanticsLabel: '正在保存配置')
                : const QiaoyueIcon(QiaoyueIcons.confirm),
          ),
      ],
      bottomBar: !_loading && _loadError == null && !_editing
          ? QiaoyueSaveBar(
              dirtyCount: 1,
              saving: _saving,
              saveLabel: '创建服务商',
              onSave: _busy || _saving ? null : _save,
            )
          : null,
      body: _loading
          ? const Center(child: AppLoadingIndicator(semanticsLabel: '正在读取配置'))
          : _loadError != null
          ? AppEmptyState(
              icon: QiaoyueIcons.offline,
              title: '无法读取服务商配置',
              message: '$_loadError\n读取成功前不可编辑或保存。',
              action: FilledButton.icon(
                style: AppControlStyle.inkPrimary(context, compact: true),
                onPressed: _load,
                icon: const QiaoyueIcon(QiaoyueIcons.retry, size: 16),
                label: const Text('重试'),
              ),
            )
          : Form(
              key: _formKey,
              child: CustomScrollView(
                key: const ValueKey('provider-edit-scroll'),
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  if (_saveError != null || _deleteError != null)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
                        child: QiaoyueStatusBanner(
                          icon: QiaoyueIcons.error,
                          title: _deleteError ?? _saveError!,
                          tone: QiaoyuePillTone.warning,
                          action: TextButton(
                            key: ValueKey(
                              _deletePending
                                  ? 'retry-delete-provider'
                                  : 'retry-save-provider',
                            ),
                            style: TextButton.styleFrom(
                              foregroundColor: qy.err,
                              minimumSize: const Size(48, 36),
                            ),
                            onPressed: _deletePending
                                ? (_deleting ? null : _delete)
                                : (_busy ? null : _scheduleAutoSave),
                            child: const Text('重试'),
                          ),
                        ),
                      ),
                    ),
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          ProviderFormSections(
                            preset: _preset,
                            protocol: _protocol,
                            nameController: _nameController,
                            baseUrlController: _baseUrlController,
                            apiKeyController: _apiKeyController,
                            baseUrlFieldKey: _baseUrlFieldKey,
                            apiKeyVisible: _apiKeyVisible,
                            hasSavedKey: _savedApiKey?.isNotEmpty ?? false,
                            hasCompatOverrides: _compatOverrides != null,
                            enabled: !_busy,
                            testing: _testing,
                            testedModelCount: _testedModelCount,
                            testError: _testError,
                            onChoosePreset: _choosePreset,
                            onProtocolChanged: _changeProtocol,
                            onConnectionChanged: () {
                              setState(_invalidateTest);
                              _scheduleAutoSave(debounce: true);
                            },
                            onToggleKeyVisibility: () => setState(
                              () => _apiKeyVisible = !_apiKeyVisible,
                            ),
                            onTest: _testConnection,
                          ),
                          ProviderGatewaySection(
                            protocol: _protocol,
                            requiresApiKey: _preset.requiresApiKey,
                            gatewayConfig: _gatewayDraft.config,
                            enabled: !_busy,
                            onEditApiKeys: _editApiKeys,
                            onEditProxy: _editProxy,
                            onEditHeaders: _editHeaders,
                            onEditTimeout: _editTimeout,
                            onPromptCacheRoutingChanged: (routing) {
                              if (_busy ||
                                  routing ==
                                      _gatewayDraft.config.promptCacheRouting) {
                                return;
                              }
                              setState(() {
                                _gatewayDraft.config = _gatewayDraft.config
                                    .copyWith(promptCacheRouting: routing);
                              });
                              _scheduleAutoSave();
                            },
                            onAnthropicCacheChanged: (retention) {
                              if (_busy ||
                                  retention ==
                                      _gatewayDraft
                                          .config
                                          .anthropicCacheRetention) {
                                return;
                              }
                              setState(() {
                                _gatewayDraft.setAnthropicCacheRetention(
                                  retention,
                                );
                              });
                              _scheduleAutoSave();
                            },
                          ),
                          ProviderNativeSearchSection(
                            protocol: _protocol,
                            presetId: _presetId,
                            baseUrl: _baseUrlController.text.trim(),
                            config: _gatewayDraft.config.nativeSearch,
                            enabled: !_busy,
                            onChanged: (next) {
                              if (_busy) return;
                              setState(() {
                                _gatewayDraft.setNativeSearch(next);
                              });
                              _scheduleAutoSave();
                            },
                          ),
                        ],
                      ),
                    ),
                  ),
                  ValueListenableBuilder(
                    valueListenable: _modelList,
                    builder: (context, models, _) => ProviderModelEditor(
                      presetId: _presetId,
                      models: models,
                      enabled: !_busy,
                      onAdd: _addModel,
                      onModelChanged: _changeModel,
                      onRemove: _removeModel,
                    ),
                  ),
                  if (_editing)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 24, 16, 36),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            const QiaoyueSectionHeader(
                              title: '危险操作',
                              danger: true,
                            ),
                            const SizedBox(height: 8),
                            QiaoyueGroupedCard(
                              children: [
                                QiaoyueSettingsRow(
                                  key: const ValueKey('delete-provider'),
                                  icon: QiaoyueIcons.delete,
                                  title: _deleting ? '正在删除…' : '删除服务商',
                                  subtitle: '同时删除本机保存的 API Key',
                                  danger: true,
                                  showChevron: false,
                                  onTap: _deleting || _modalOpen
                                      ? null
                                      : _delete,
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    const SliverToBoxAdapter(child: SizedBox(height: 36)),
                ],
              ),
            ),
    );
  }

  void _invalidateTest() {
    _testRequestId++;
    _testing = false;
    _testedModelCount = null;
    _testError = null;
  }

  Future<T?> _showEditorModal<T>(Future<T?> Function() show) async {
    if (_busy) return null;
    FocusScope.of(context).unfocus();
    setState(() => _modalOpen = true);
    try {
      return await show();
    } finally {
      if (mounted) setState(() => _modalOpen = false);
    }
  }

  Future<void> _choosePreset() async {
    final preset = await _showEditorModal(
      () => showAppOptionSheet<ProviderPreset>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (_) => ProviderPresetSheet(selectedId: _presetId),
      ),
    );
    if (preset == null || !mounted || preset.id == _presetId) return;
    setState(() {
      _presetId = preset.id;
      if (widget.profileId == null) _protocol = preset.protocol;
      final nextBaseUrl = widget.profileId == null
          ? preset.baseUrl
          : preset.baseUrlForProtocol(_protocol);
      if (nextBaseUrl.isNotEmpty) _baseUrlController.text = nextBaseUrl;
      if (_nameController.text.trim().isEmpty && preset.id != 'custom') {
        _nameController.text = preset.name;
      }
      _invalidateTest();
    });
    _scheduleAutoSave();
  }

  void _changeProtocol(ApiProtocol protocol) {
    if (_busy || protocol == _protocol) return;
    setState(() {
      _protocol = protocol;
      if (_preset.protocolBaseUrls.containsKey(protocol) &&
          (_baseUrlController.text.trim().isEmpty ||
              _preset.isDefaultBaseUrl(_baseUrlController.text))) {
        _baseUrlController.text = _preset.baseUrlForProtocol(protocol);
      }
      if (protocol != ApiProtocol.openaiResponses &&
          protocol != ApiProtocol.openaiCompletions &&
          _gatewayDraft.config.promptCacheRouting ==
              PromptCacheRouting.bodyKey) {
        _gatewayDraft.config = _gatewayDraft.config.copyWith(
          promptCacheRouting: PromptCacheRouting.auto,
        );
      }
      final currentStrategy = _gatewayDraft.config.nativeSearch.strategy;
      if (!supportedNativeSearchStrategies(protocol)
          .contains(currentStrategy)) {
        _gatewayDraft.setNativeSearch(
          _gatewayDraft.config.nativeSearch.copyWith(
            strategy: NativeSearchStrategy.auto,
          ),
        );
      }
      _invalidateTest();
    });
    _scheduleAutoSave();
  }

  void _changeModel(ProfileModel model) {
    // 新增页只通知列表，避免每次切换能力都重建连接表单和网关设置。
    // 替换快照使正在进行的自动保存仍看到对应版本的内容。
    _modelList.value = [
      for (final entry in _models)
        if (entry.id == model.id) model else entry,
    ];
    _scheduleAutoSave();
  }

  Future<void> _addModel() async {
    final model = await _showEditorModal(
      () => showAppDialog<ProfileModel>(
        context: context,
        builder: (_) => ProviderModelDialog(
          presetId: _presetId,
          containsId: (id) => _models.any((model) => model.id == id),
        ),
      ),
    );
    if (model == null || !mounted) return;
    if (_models.every((entry) => entry.id != model.id)) {
      _modelList.value = [..._models, model];
    }
    _defaultModel ??= model.id;
    _scheduleAutoSave();
  }

  Future<void> _removeModel(ProfileModel model) async {
    var confirmed = false;
    final remove = await _showEditorModal(
      () => showAppDialog<bool>(
        context: context,
        builder: (context) => AppDialog(
          title: '移除模型？',
          description: _editing ? '从此配置中移除，不会删除远端模型。' : '保存后从此配置中移除，不会删除远端模型。',
          icon: QiaoyueIcons.remove,
          tone: AppTone.error,
          content: Text(
            model.id,
            style: QiaoyueTypography.mono(
              fontSize: 13.5,
              height: 20,
              color: context.qy.ink,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(context).pop(false),
              child: const Text('取消'),
            ),
            FilledButton(
              key: const ValueKey('confirm-remove-model'),
              style: AppControlStyle.dangerPrimary(context, compact: true),
              onPressed: () {
                if (confirmed) return;
                confirmed = true;
                Navigator.of(context).pop(true);
              },
              child: const Text('移除'),
            ),
          ],
        ),
      ),
    );
    if (remove != true || !mounted) return;
    _modelList.value = _models.where((entry) => entry.id != model.id).toList();
    if (_defaultModel == model.id) _defaultModel = null;
    _scheduleAutoSave();
  }

  Future<void> _editApiKeys() async {
    final enteredLegacy = _apiKeyController.text.trim();
    final legacyKey = enteredLegacy.isNotEmpty ? enteredLegacy : _savedApiKey;
    final result = await _showEditorModal(
      () => showAppOptionSheet<ProviderApiKeysDraftResult>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (_) => ProviderApiKeysSheet(
          initialKeys: _gatewayDraft.config.apiKeys,
          initialActiveKeyId: _gatewayDraft.config.activeApiKeyId,
          initialRotationMode: _gatewayDraft.config.apiKeyRotationMode,
          initialPendingSecrets: _gatewayDraft.pendingApiKeySecrets,
          legacyApiKey: legacyKey,
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _gatewayDraft.applyApiKeys(result);
      _invalidateTest();
    });
    _scheduleAutoSave();
  }

  Future<void> _editHeaders() async {
    final result = await _showEditorModal(
      () => showAppOptionSheet<ProviderHeadersDraftResult>(
        context: context,
        backgroundColor: Colors.transparent,
        builder: (_) => ProviderHeadersSheet(
          initialHeaders: _gatewayDraft.config.customHeaders,
          initialPendingSecrets: _gatewayDraft.pendingHeaderSecrets,
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _gatewayDraft.applyHeaders(result);
      _invalidateTest();
    });
    _scheduleAutoSave();
  }

  Future<void> _editProxy() async {
    final result = await _showEditorModal(
      () => showAppDialog<ProviderProxyDraftResult>(
        context: context,
        builder: (_) => ProviderProxyDialog(
          initialConfig: _gatewayDraft.config.proxy,
          initialPendingCredentials: _gatewayDraft.pendingProxyCredentials,
        ),
      ),
    );
    if (result == null || !mounted) return;
    setState(() {
      _gatewayDraft.applyProxy(result);
      _invalidateTest();
    });
    _scheduleAutoSave();
  }

  Future<void> _editTimeout() async {
    final result = await _showEditorModal(
      () => showAppDialog<ProviderTimeoutConfig>(
        context: context,
        builder: (_) =>
            ProviderTimeoutDialog(initialConfig: _gatewayDraft.config.timeouts),
      ),
    );
    if (result == null || !mounted || result == _gatewayDraft.config.timeouts) {
      return;
    }
    setState(() => _gatewayDraft.setTimeouts(result));
    _scheduleAutoSave();
  }

  Future<void> _testConnection() async {
    if (_busy || _testing || _loading || _loadError != null) return;
    if (!_baseUrlFieldKey.currentState!.validate()) {
      await Scrollable.ensureVisible(_baseUrlFieldKey.currentContext!);
      return;
    }
    final requestId = ++_testRequestId;
    final profile = ProviderProfile(
      id: _profileId ?? 'unsaved',
      name: _nameController.text.trim(),
      protocol: _protocol,
      baseUrl: _baseUrlController.text.trim(),
      requiresKey: _preset.requiresApiKey,
      presetId: _presetId,
      compatOverrides: _compatOverrides,
      gatewayConfig: _gatewayDraft.config,
      createdAt: DateTime.now(),
    );
    setState(() {
      _testing = true;
      _testedModelCount = null;
      _testError = null;
    });
    String? activeApiKey;
    List<String> redactionSecrets = const [];
    try {
      final credentials = await _gatewayDraft.buildTestCredentials(
        profile: profile,
        isEditing: _editing,
        enteredLegacyKey: _apiKeyController.text.trim(),
        savedLegacyKey: _savedApiKey,
        cachedRepository: _repository,
        loadRepository: () =>
            ref.read(providerProfileRepositoryProvider.future),
      );
      activeApiKey = credentials.apiKey;
      redactionSecrets = credentials.redactionSecrets;
      if (!mounted || requestId != _testRequestId) return;
      final provider = buildAiProviderWithCredentials(
        ref.read(aiProviderFactoryProvider),
        profile,
        credentials,
      );
      final List<ProfileModel> fetched;
      try {
        fetched = await provider.listModels();
      } finally {
        closeAiProvider(provider);
      }
      if (!mounted || requestId != _testRequestId) return;
      final ids = fetched
          .map((model) => model.id)
          .where((id) => id.trim().isNotEmpty)
          .toSet();
      final catalog = ref.read(modelCatalogProvider).value;
      setState(() {
        final merged = {for (final model in _models) model.id: model};
        for (final id in ids) {
          final modalities = catalog?.lookupInputModalities(_presetId, id);
          merged.putIfAbsent(
            id,
            () => ProfileModel(
              id: id,
              enabled: false,
              supportsReasoning:
                  catalog?.lookupSupportsReasoning(_presetId, id) ?? true,
              supportsTools: true,
              supportsImages: modalities?.image ?? true,
              supportsAudio: modalities?.audio ?? false,
              supportsVideo: modalities?.video ?? false,
            ),
          );
        }
        _modelList.value = merged.values.toList();
        _testing = false;
        _testedModelCount = ids.length;
      });
      _scheduleAutoSave();
    } catch (error) {
      if (!mounted || requestId != _testRequestId) return;
      setState(() {
        _testing = false;
        _testError = switch (error) {
          ProviderError() => error.displayMessage(
            apiKey: activeApiKey ?? _apiKeyController.text.trim(),
            extraSecrets: redactionSecrets,
          ),
          Failure() => error.userMessage,
          _ => '连接失败，检查基础地址与凭证。',
        };
      });
    }
  }

  ProviderProfile _draft() => ProviderProfile(
    id: _profileId ??= generateId(),
    name: _nameController.text.trim(),
    protocol: _protocol,
    baseUrl: _baseUrlController.text.trim(),
    requiresKey: _preset.requiresApiKey,
    presetId: _presetId,
    models: List.of(_models),
    defaultModel: _defaultModel,
    compatOverrides: _compatOverrides,
    gatewayConfig: _gatewayDraft.config,
    createdAt: _createdAt ??= DateTime.now(),
  );

  Future<void> _saveProfileAndSecrets(
    ProviderProfileRepository repository,
    ProviderProfile profile,
    String legacyApiKey,
  ) async {
    _savedApiKey = await _gatewayDraft.saveProfileAndSecrets(
      repository: repository,
      profile: profile,
      legacyApiKey: legacyApiKey,
      savedLegacyKey: _savedApiKey,
    );
  }

  void _scheduleAutoSave({bool debounce = false}) {
    if (!_editing || _loading || _loadError != null || _deletePending) return;
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
    _revision++;
    setState(() {
      _dirty = true;
      _saveError = null;
    });
    if (validateProviderName(_nameController.text) != null ||
        validateProviderBaseUrl(_baseUrlController.text) != null) {
      _pendingSave = null;
      _formKey.currentState?.validate();
      setState(() => _saveError = '更改未保存，需修正表单中的错误。');
      return;
    }
    _formKey.currentState?.validate();
    _pendingSave = (
      profile: _draft(),
      apiKey: _apiKeyController.text.trim(),
      revision: _revision,
    );
    if (debounce) {
      _autoSaveTimer = Timer(const Duration(milliseconds: 400), () {
        _autoSaveTimer = null;
        _startAutoSave();
      });
    } else {
      _startAutoSave();
    }
  }

  void _startAutoSave() {
    if (_saving || _pendingSave == null || _deletePending) return;
    _saving = true;
    _autoSaveFuture = _drainAutoSave();
  }

  Future<void> _drainAutoSave() async {
    try {
      while (!_deletePending && _autoSaveTimer == null) {
        final pending = _pendingSave;
        if (pending == null) break;
        _pendingSave = null;
        try {
          await _saveProfileAndSecrets(
            _repository!,
            pending.profile,
            pending.apiKey,
          );
          if (pending.revision == _revision) {
            _dirty = false;
            _saveError = null;
          }
        } catch (error) {
          if (_deletePending || pending.revision != _revision) continue;
          _saveError = error is Failure ? error.userMessage : '保存失败。';
          if (_leaving || !mounted) _showSaveFailure(_saveError!);
        }
      }
    } finally {
      _saving = false;
      if (mounted && !_leaving) setState(() {});
    }
  }

  void _showSaveFailure(String message) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final messenger = _messenger;
      if (messenger != null && messenger.mounted) {
        messenger.showSnackBar(buildAppSnackBar(content: Text(message)));
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Future<void> _delete() async {
    if (_deleting || _modalOpen || _profileId == null) return;
    if (!_deletePending) {
      final confirmed = await _showEditorModal(
        () => showAppDialog<bool>(
          context: context,
          builder: (context) => AppDialog(
            title: '删除服务商？',
            description: '将删除此服务商的配置、模型和本机保存的 API Key。',
            icon: QiaoyueIcons.delete,
            tone: AppTone.error,
            content: Text(_nameController.text.trim()),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(false),
                child: const Text('取消'),
              ),
              FilledButton(
                key: const ValueKey('confirm-delete-provider'),
                style: AppControlStyle.dangerPrimary(context, compact: true),
                onPressed: () => Navigator.of(context).pop(true),
                child: const Text('删除'),
              ),
            ],
          ),
        ),
      );
      if (confirmed != true || !mounted) return;
    }
    setState(() {
      _deleting = true;
      _deletePending = true;
      _deleteError = null;
      _saveError = null;
      _pendingSave = null;
      _invalidateTest();
    });
    _autoSaveTimer?.cancel();
    _autoSaveTimer = null;
    try {
      await _autoSaveFuture;
      await _repository!.deleteProfile(_profileId!);
      if (!mounted) return;
      _close();
    } catch (error) {
      _deleteError = error is Failure ? error.userMessage : '删除服务商失败。';
      if (!mounted) _showSaveFailure(_deleteError!);
    } finally {
      if (mounted) setState(() => _deleting = false);
    }
  }

  void _close() {
    if (context.canPop()) {
      context.pop();
    } else {
      context.go('/settings/providers');
    }
  }

  Future<void> _save() async {
    if (_busy || _saving || _loading || _loadError != null) return;
    final invalidFields = _formKey.currentState!.validateGranularly();
    if (invalidFields.isNotEmpty) {
      await Scrollable.ensureVisible(invalidFields.first.context);
      return;
    }
    FocusScope.of(context).unfocus();
    if (_editing) {
      _scheduleAutoSave();
      await _autoSaveFuture;
      if (!mounted || _deletePending || _dirty || _saveError != null) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: const Text('已保存服务商配置')));
      return;
    }
    final apiKey = _apiKeyController.text.trim();
    final draft = _draft();
    setState(() {
      _saving = true;
      _invalidateTest();
    });
    try {
      final repository = await ref.read(
        providerProfileRepositoryProvider.future,
      );
      await _saveProfileAndSecrets(repository, draft, apiKey);
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(buildAppSnackBar(content: const Text('已保存服务商配置')));
      _close();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        buildAppSnackBar(
          content: Text(error is Failure ? error.userMessage : '保存失败。'),
        ),
      );
      setState(() => _saving = false);
    }
  }
}
