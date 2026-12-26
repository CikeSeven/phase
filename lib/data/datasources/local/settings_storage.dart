import 'package:flutter/material.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'dart:convert';

import '../../models/conversation_mode.dart';
import '../../models/execution_scope.dart';
import '../../models/generating_send_mode.dart';
import '../../models/command_channel.dart';
import '../../models/mcp_server_profile.dart';
import '../../models/tool_discovery_strategy.dart';
import '../../models/permission_mode.dart';
import '../../models/storage_mount.dart';
import '../../models/image_generation.dart';
import '../../models/media_generation.dart';
import '../../models/model_routing.dart';
import '../../models/reasoning_effort.dart';
import '../../models/video_generation.dart';
import '../../models/web_search_settings.dart';
import '../../models/tool_permission.dart';
import '../../../core/error/failure.dart';

part 'settings_storage.g.dart';

/// shared_preferences 的设置项封装：只放非敏感的偏好设置。
class SettingsStorage {
  SettingsStorage(this._prefs);

  final SharedPreferences _prefs;
  List<ToolPermissionRule>? _permissionRules;
  bool _writingPermissionRules = false;
  final _mediaGeneration = <MediaGenerationKind, MediaGenerationSettings?>{};
  final _writingMediaGeneration = <MediaGenerationKind>{};
  ModelRoutingConfig? _modelRouting;
  bool _writingModelRouting = false;
  Map<String, Map<String, ReasoningEffort>>? _modelReasoningEfforts;
  ReasoningEffort? _legacyUnboundReasoningEffort;

  List<ToolPermissionRule> readToolPermissionRules() {
    if (_permissionRules case final cached?) return cached;
    try {
      final value = _prefs.getString('tool_permission_rules_v1');
      if (value == null) return _permissionRules = const [];
      final rules = [
        for (final entry in jsonDecode(value) as List)
          ToolPermissionRule.fromJson(entry as Map<String, dynamic>),
      ];
      if (rules.map((rule) => rule.key).toSet().length != rules.length) {
        throw const FormatException('Duplicate tool permission rules');
      }
      return _permissionRules = List.unmodifiable(rules);
    } on Object {
      throw const StorageFailure('工具规则读取失败，任务未获授权');
    }
  }

  Future<void> writeToolPermissionRules(List<ToolPermissionRule> rules) async {
    if (_writingPermissionRules) throw const OperationFailure('工具规则正在保存');
    // SharedPreferences 先改内存缓存再提交；执行器只能读取已成功提交的规则。
    readToolPermissionRules();
    final next = List<ToolPermissionRule>.unmodifiable(rules);
    _writingPermissionRules = true;
    try {
      for (final rule in next) {
        ToolPermissionRule.fromJson(rule.toJson());
      }
      if (next.map((rule) => rule.key).toSet().length != next.length ||
          !await _prefs.setString(
            'tool_permission_rules_v1',
            jsonEncode(next.map((rule) => rule.toJson()).toList()),
          )) {
        throw const StorageFailure('工具规则保存失败');
      }
      _permissionRules = next;
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('工具规则保存失败');
    } finally {
      _writingPermissionRules = false;
    }
  }

  WebSearchSettings readWebSearch() {
    final value = _prefs.getString('web_search_v1');
    if (value == null) return const WebSearchSettings();
    try {
      return WebSearchSettings.fromJson(
        jsonDecode(value) as Map<String, dynamic>,
      );
    } on Object {
      throw const StorageFailure('网页搜索配置读取失败');
    }
  }

  Future<void> writeWebSearch(WebSearchSettings value) async {
    value.validate();
    try {
      if (!await _prefs.setString(
        'web_search_v1',
        jsonEncode(value.toJson()),
      )) {
        throw const StorageFailure('网页搜索配置保存失败');
      }
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('网页搜索配置保存失败');
    }
  }

  MediaGenerationSettings? readMediaGeneration(MediaGenerationKind kind) =>
      _mediaGeneration.putIfAbsent(kind, () => _readMediaGeneration(kind));

  MediaGenerationSettings? _readMediaGeneration(MediaGenerationKind kind) {
    final value = _prefs.getString('${kind.name}_generation_v1');
    if (value == null) return null;
    try {
      final json = jsonDecode(value);
      if (json
          case {
            'profileId': final String profileId,
            'modelId': final String modelId,
          }
          when profileId.isNotEmpty && modelId.isNotEmpty) {
        final image =
            kind == MediaGenerationKind.image &&
                json is Map<String, dynamic> &&
                json['image'] is Map<String, dynamic>
            ? ImageGenerationOptions.fromJson(
                json['image'] as Map<String, dynamic>,
              )
            : null;
        final video =
            kind == MediaGenerationKind.video && json is Map<String, dynamic>
            ? VideoGenerationOptions.fromJson(
                json['video'] as Map<String, dynamic>,
              )
            : null;
        final imagePresets = <ImageModelPreset>[];
        if (kind == MediaGenerationKind.image &&
            json is Map<String, dynamic> &&
            json['imagePresets'] is List) {
          final seen = <(String, String)>{(profileId, modelId)};
          for (final entry in json['imagePresets'] as List) {
            if (imagePresets.length >=
                MediaGenerationSettings.maxImagePresets) {
              break;
            }
            final parsed = ImageModelPreset.tryFromJson(entry);
            if (parsed == null) continue;
            final key = (parsed.target.profileId, parsed.target.modelId);
            if (seen.add(key)) imagePresets.add(parsed);
          }
        }
        return MediaGenerationSettings(
          (profileId: profileId, modelId: modelId),
          image: image,
          video: video,
          imagePresets: List.unmodifiable(imagePresets),
        );
      }
    } on Object {
      // The settings dialog can replace an invalid saved selection.
    }
    return null;
  }

  Future<void> writeMediaGeneration(
    MediaGenerationKind kind,
    MediaGenerationSettings? target,
  ) async {
    if (!_writingMediaGeneration.add(kind)) {
      throw OperationFailure('${kind.label}设置正在保存');
    }
    final key = '${kind.name}_generation_v1';
    try {
      readMediaGeneration(kind);
      final saved = target == null
          ? await _prefs.remove(key)
          : await _prefs.setString(key, jsonEncode(target.toJson()));
      if (!saved) throw OperationFailure('${kind.label}设置保存失败');
      _mediaGeneration[kind] = target;
    } on Failure {
      rethrow;
    } on Exception {
      throw OperationFailure('${kind.label}设置保存失败');
    } finally {
      _writingMediaGeneration.remove(kind);
    }
  }

  ModelRoutingConfig readModelRouting() =>
      _modelRouting ??= _readModelRouting();

  ModelRoutingConfig _readModelRouting() {
    final value = _prefs.getString('model_routing_v1');
    if (value == null) return const ModelRoutingConfig();
    try {
      final decoded = jsonDecode(value);
      if (decoded is Map<String, dynamic>) {
        return ModelRoutingConfig.fromJson(decoded);
      }
    } on Object {
      // 损坏的路由配置回退为默认跟随主模型，不阻断启动或设置页。
    }
    return const ModelRoutingConfig();
  }

  Future<void> writeModelRouting(ModelRoutingConfig config) async {
    if (_writingModelRouting) {
      throw const OperationFailure('模型路由正在保存');
    }
    _writingModelRouting = true;
    try {
      final saved = await _prefs.setString(
        'model_routing_v1',
        jsonEncode(config.toJson()),
      );
      if (!saved) throw const StorageFailure('模型路由保存失败');
      _modelRouting = config;
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('模型路由保存失败');
    } finally {
      _writingModelRouting = false;
    }
  }

  ExecutionScope readExecutionScope() {
    final value = _prefs.getString('execution_scope');
    if (value == null) return const ExecutionScope();
    try {
      return ExecutionScope.fromJson(jsonDecode(value) as Map<String, dynamic>);
    } on Object {
      throw const OperationFailure('执行范围读取失败，请重新设置');
    }
  }

  Future<void> writeExecutionScope(ExecutionScope scope) async {
    if (!await _prefs.setString(
      'execution_scope',
      jsonEncode(scope.toJson()),
    )) {
      throw const OperationFailure('执行范围保存失败，请重试');
    }
  }

  CommandChannelSettings readCommandChannels() {
    final value = _prefs.getString('command_channels');
    if (value == null) return const CommandChannelSettings();
    try {
      return CommandChannelSettings.fromJson(
        jsonDecode(value) as Map<String, dynamic>,
      );
    } on Object {
      throw const OperationFailure('命令通道设置读取失败');
    }
  }

  Future<void> writeCommandChannels(CommandChannelSettings value) async {
    if (!await _prefs.setString(
      'command_channels',
      jsonEncode(value.toJson()),
    )) {
      throw const OperationFailure('命令通道设置保存失败，请重试');
    }
  }

  static const _storageMountsKey = 'storage_mounts_v1';

  List<StorageMount> readStorageMounts() {
    final value = _prefs.getString(_storageMountsKey);
    if (value == null) return const [];
    try {
      final decoded = jsonDecode(value) as List<dynamic>;
      return List.unmodifiable([
        for (final entry in decoded)
          StorageMount.fromJson(
            (entry as Map<dynamic, dynamic>).cast<String, dynamic>(),
          ),
      ]);
    } on Object {
      return const [];
    }
  }

  Future<void> writeStorageMounts(List<StorageMount> mounts) async {
    if (!await _prefs.setString(
      _storageMountsKey,
      jsonEncode([for (final mount in mounts) mount.toJson()]),
    )) {
      throw const OperationFailure('手机存储挂载设置保存失败，请重试');
    }
  }

  static const _ubuntuRootChrootKey = 'ubuntu_root_chroot_v1';

  /// Root 模式开启时是否直接以原生 `su` + `chroot` 运行 Ubuntu；默认开启。
  bool readUbuntuRootChroot() => _prefs.getBool(_ubuntuRootChrootKey) ?? true;

  Future<void> writeUbuntuRootChroot(bool enabled) async {
    if (!await _prefs.setBool(_ubuntuRootChrootKey, enabled)) {
      throw const OperationFailure('Ubuntu 运行引擎设置保存失败，请重试');
    }
  }

  static const _defaultPermissionModeKey = 'default_permission_mode_v1';

  /// 新建会话的默认权限模式；未设置或遇到已移除模式时回退审批模式。
  PermissionMode readDefaultPermissionMode() =>
      permissionModeFromName(_prefs.getString(_defaultPermissionModeKey));

  Future<void> writeDefaultPermissionMode(PermissionMode mode) async {
    if (!await _prefs.setString(_defaultPermissionModeKey, mode.name)) {
      throw const OperationFailure('默认权限保存失败，请重试');
    }
  }

  static const _defaultConversationModeKey = 'default_conversation_mode_v1';

  /// 普通新会话的默认对话模式；未设置时默认 Agent（项目会话独立默认 Agent）。
  ConversationMode readDefaultConversationMode() => conversationModeFromName(
    _prefs.getString(_defaultConversationModeKey),
    fallback: ConversationMode.agent,
  );

  Future<void> writeDefaultConversationMode(ConversationMode mode) async {
    if (!await _prefs.setString(_defaultConversationModeKey, mode.name)) {
      throw const OperationFailure('默认对话模式保存失败，请重试');
    }
  }

  static const _themeModeKey = 'theme_mode';

  ThemeMode readThemeMode() {
    return switch (_prefs.getString(_themeModeKey)) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> writeThemeMode(ThemeMode mode) {
    return _prefs.setString(_themeModeKey, mode.name);
  }

  static const _inputTextAnimationKey = 'input_text_animation_v1';

  /// 聊天输入框文字输入与删除动效开关；默认开启。
  bool readInputTextAnimationEnabled() =>
      _prefs.getBool(_inputTextAnimationKey) ?? true;

  Future<void> writeInputTextAnimationEnabled(bool enabled) async {
    try {
      if (!await _prefs.setBool(_inputTextAnimationKey, enabled)) {
        throw const StorageFailure('输入框文字动画设置保存失败');
      }
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('输入框文字动画设置保存失败');
    }
  }

  static const _generationSpeedDisplayKey = 'generation_speed_display_v1';

  /// 输入框模型生成速度（tok/s）展示开关；默认开启。
  bool readGenerationSpeedDisplayEnabled() =>
      _prefs.getBool(_generationSpeedDisplayKey) ?? true;

  Future<void> writeGenerationSpeedDisplayEnabled(bool enabled) async {
    try {
      if (!await _prefs.setBool(_generationSpeedDisplayKey, enabled)) {
        throw const StorageFailure('生成速度显示设置保存失败');
      }
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('生成速度显示设置保存失败');
    }
  }

  static const _liveIslandEnabledKey = 'live_island_enabled_v1';

  /// Android 16+ 灵动岛（实时动态）展示开关；默认开启。
  bool readLiveIslandEnabled() => _prefs.getBool(_liveIslandEnabledKey) ?? true;

  Future<void> writeLiveIslandEnabled(bool enabled) async {
    try {
      if (!await _prefs.setBool(_liveIslandEnabledKey, enabled)) {
        throw const StorageFailure('灵动岛设置保存失败');
      }
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('灵动岛设置保存失败');
    }
  }

  static const _settingsPredictiveBackKey = 'settings_predictive_back_v1';

  /// 设置与助手页预测性返回预览开关；默认关闭（松手后水平退出）。
  bool readSettingsPredictiveBackEnabled() =>
      _prefs.getBool(_settingsPredictiveBackKey) ?? false;

  Future<void> writeSettingsPredictiveBackEnabled(bool enabled) async {
    try {
      if (!await _prefs.setBool(_settingsPredictiveBackKey, enabled)) {
        throw const StorageFailure('返回手势预测设置保存失败');
      }
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('返回手势预测设置保存失败');
    }
  }

  static const _generatingSendModeKey = 'generating_send_mode_v1';

  /// 消息生成期间单击/长按发送按钮的模式；默认单击排队、长按引导。
  GeneratingSendMode readGeneratingSendMode() =>
      generatingSendModeFromName(_prefs.getString(_generatingSendModeKey));

  Future<void> writeGeneratingSendMode(GeneratingSendMode mode) async {
    try {
      if (!await _prefs.setString(_generatingSendModeKey, mode.name)) {
        throw const StorageFailure('生成中发送方式保存失败');
      }
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('生成中发送方式保存失败');
    }
  }

  static const _lastProfileIdKey = 'last_profile_id';
  static const _lastModelKey = 'last_model';
  static const _lastReasoningEffortKey = 'last_reasoning_effort';
  static const _modelReasoningEffortsKey = 'model_reasoning_efforts_v1';

  String? readLastProfileId() => _prefs.getString(_lastProfileIdKey);

  String? readLastModel() => _prefs.getString(_lastModelKey);

  /// 记录「最近使用的服务商 × 模型」，下次启动与默认选择以此为准。
  Future<void> writeLastModelSelection({
    required String profileId,
    required String model,
  }) async {
    // 若旧版全局 last_reasoning_effort 尚未迁移到按模型映射，先固化到旧模型名下，
    // 防止改写 last_profile_id / last_model 后被误算到新模型。
    if (_prefs.getString(_modelReasoningEffortsKey) == null &&
        _prefs.getString(_lastReasoningEffortKey) != null) {
      final migrated = _ensureModelReasoningEffortsLoaded();
      await _persistModelReasoningEfforts(migrated);
    }
    try {
      if (!await _prefs.setString(_lastProfileIdKey, profileId) ||
          !await _prefs.setString(_lastModelKey, model)) {
        throw const StorageFailure('模型选择保存失败');
      }
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('模型选择保存失败');
    }
  }

  /// 读取指定模型（服务商 × 模型 ID）绑定的推理等级；未记录时默认关闭。
  ReasoningEffort readModelReasoningEffort({
    required String profileId,
    required String model,
  }) {
    final map = _ensureModelReasoningEffortsLoaded();
    final stored = map[profileId]?[model];
    if (stored != null) return stored;
    if (_legacyUnboundReasoningEffort case final fallback?) {
      return fallback;
    }
    return ReasoningEffort.off;
  }

  /// 保存指定模型（服务商 × 模型 ID）绑定的推理等级。
  Future<void> writeModelReasoningEffort({
    required String profileId,
    required String model,
    required ReasoningEffort effort,
  }) async {
    final current = _ensureModelReasoningEffortsLoaded();
    final next = <String, Map<String, ReasoningEffort>>{
      for (final entry in current.entries)
        entry.key: Map<String, ReasoningEffort>.of(entry.value),
    };
    next.putIfAbsent(profileId, () => {})[model] = effort;
    await _persistModelReasoningEfforts(next);
  }

  Map<String, Map<String, ReasoningEffort>>
  _ensureModelReasoningEffortsLoaded() {
    if (_modelReasoningEfforts case final cached?) return cached;
    final raw = _prefs.getString(_modelReasoningEffortsKey);
    if (raw != null) {
      final parsed = <String, Map<String, ReasoningEffort>>{};
      try {
        final decoded = jsonDecode(raw);
        if (decoded is Map) {
          for (final profileEntry in decoded.entries) {
            final profileId = profileEntry.key;
            final rawModels = profileEntry.value;
            if (profileId is! String ||
                profileId.isEmpty ||
                rawModels is! Map) {
              continue;
            }
            final models = <String, ReasoningEffort>{};
            for (final modelEntry in rawModels.entries) {
              final modelId = modelEntry.key;
              final effortName = modelEntry.value;
              if (modelId is! String ||
                  modelId.isEmpty ||
                  effortName is! String) {
                continue;
              }
              models[modelId] = ReasoningEffort.fromName(effortName);
            }
            if (models.isNotEmpty) {
              parsed[profileId] = models;
            }
          }
        }
      } on Object {
        // 损坏的推理等级映射回退为空表，避免阻断模型选择与启动。
      }
      _legacyUnboundReasoningEffort = null;
      return _modelReasoningEfforts = parsed;
    }

    // 兼容旧版全局单一 last_reasoning_effort：归属到当时记录的 last_profile_id × last_model，
    // 未指定模型时仅在首次写入前作为全局回退。
    final migrated = <String, Map<String, ReasoningEffort>>{};
    final legacyEffortName = _prefs.getString(_lastReasoningEffortKey);
    if (legacyEffortName != null) {
      final legacyEffort = ReasoningEffort.fromName(legacyEffortName);
      final legacyProfileId = _prefs.getString(_lastProfileIdKey);
      final legacyModel = _prefs.getString(_lastModelKey);
      if (legacyProfileId != null &&
          legacyProfileId.isNotEmpty &&
          legacyModel != null &&
          legacyModel.isNotEmpty) {
        migrated[legacyProfileId] = {legacyModel: legacyEffort};
      } else {
        _legacyUnboundReasoningEffort = legacyEffort;
      }
    }
    return _modelReasoningEfforts = migrated;
  }

  Future<void> _persistModelReasoningEfforts(
    Map<String, Map<String, ReasoningEffort>> next,
  ) async {
    final encoded = jsonEncode({
      for (final entry in next.entries)
        entry.key: {
          for (final modelEntry in entry.value.entries)
            modelEntry.key: modelEntry.value.name,
        },
    });
    try {
      if (!await _prefs.setString(_modelReasoningEffortsKey, encoded)) {
        throw const StorageFailure('推理等级保存失败');
      }
      _modelReasoningEfforts = next;
      _legacyUnboundReasoningEffort = null;
      await _prefs.remove(_lastReasoningEffortKey);
    } on Failure {
      rethrow;
    } on Object {
      throw const StorageFailure('推理等级保存失败');
    }
  }

  /// 「存量模型统一默认支持推理」迁移是否已完成。
  static const _reasoningSupportMigratedKey = 'reasoning_support_migrated_v1';

  bool readReasoningSupportMigrated() =>
      _prefs.getBool(_reasoningSupportMigratedKey) ?? false;

  Future<void> writeReasoningSupportMigrated() {
    return _prefs.setBool(_reasoningSupportMigratedKey, true);
  }

  static const _mcpToolExposureModeKey = 'mcp_tool_exposure_mode_v1';
  static const _toolDiscoveryStrategyKey = 'tool_discovery_strategy_v1';

  McpToolExposureMode readMcpToolExposureMode() =>
      mcpToolExposureModeFromName(_prefs.getString(_mcpToolExposureModeKey));

  Future<void> writeMcpToolExposureMode(McpToolExposureMode mode) async {
    if (!await _prefs.setString(_mcpToolExposureModeKey, mode.name)) {
      throw const StorageFailure('MCP 工具暴露模式保存失败');
    }
    final mapped = switch (mode) {
      McpToolExposureMode.auto => ToolDiscoveryStrategy.auto,
      McpToolExposureMode.direct => ToolDiscoveryStrategy.direct,
      McpToolExposureMode.proxy => ToolDiscoveryStrategy.mcpProxyOnly,
    };
    await _prefs.setString(_toolDiscoveryStrategyKey, mapped.name);
  }

  /// 读取统一工具发现策略；老版本未写入新键时自动兼容已有 MCP 暴露模式配置。
  ToolDiscoveryStrategy readToolDiscoveryStrategy() {
    final explicit = _prefs.getString(_toolDiscoveryStrategyKey);
    if (explicit != null) {
      return toolDiscoveryStrategyFromName(explicit);
    }
    final legacy = _prefs.getString(_mcpToolExposureModeKey);
    return switch (legacy) {
      'direct' => ToolDiscoveryStrategy.direct,
      'proxy' => ToolDiscoveryStrategy.mcpProxyOnly,
      _ => ToolDiscoveryStrategy.auto,
    };
  }

  Future<void> writeToolDiscoveryStrategy(
    ToolDiscoveryStrategy strategy,
  ) async {
    if (!await _prefs.setString(_toolDiscoveryStrategyKey, strategy.name)) {
      throw const StorageFailure('工具发现策略保存失败');
    }
    final legacyMode = switch (strategy) {
      ToolDiscoveryStrategy.auto => McpToolExposureMode.auto,
      ToolDiscoveryStrategy.direct => McpToolExposureMode.direct,
      ToolDiscoveryStrategy.mcpProxyOnly ||
      ToolDiscoveryStrategy.hybrid => McpToolExposureMode.proxy,
    };
    await _prefs.setString(_mcpToolExposureModeKey, legacyMode.name);
  }
}

/// 在 main() 中用真实实例 override。
@Riverpod(keepAlive: true, dependencies: [])
SharedPreferences sharedPreferences(Ref ref) {
  throw UnimplementedError('sharedPreferences 需要在 ProviderScope 处 override');
}

@Riverpod(keepAlive: true, dependencies: [sharedPreferences])
SettingsStorage settingsStorage(Ref ref) {
  return SettingsStorage(ref.watch(sharedPreferencesProvider));
}
