import 'package:riverpod_annotation/riverpod_annotation.dart';

import '../../core/error/failure.dart';
import '../datasources/local/settings_storage.dart';
import '../datasources/remote/image_generation_client.dart';
import '../models/image_generation.dart';
import '../models/media_generation.dart';
import '../models/tool_source.dart';
import 'media_generation_repository.dart';
import 'provider_profile_repository.dart';

part 'image_generation_repository.g.dart';

/// 单个可供 `generate_image` 调度的已绑定生图模型（默认或备选）。
class ImageGenerationModelChoice {
  const ImageGenerationModelChoice({
    required this.selectorKey,
    required this.profileName,
    required this.binding,
    this.note,
    this.isDefault = false,
  });

  /// AI 在 `model` 参数中使用的选择标识：优先 `modelId`，跨服务商重名时附加服务商名。
  final String selectorKey;
  final String profileName;
  final MediaGenerationBinding binding;
  final String? note;
  final bool isDefault;
}

/// 完整的生图模型绑定清单（1 个默认模型 + 0..N 个备选模型）。
class ImageGenerationCatalogBinding {
  const ImageGenerationCatalogBinding({
    required this.defaultChoice,
    required this.choices,
    required this.revision,
  });

  final ImageGenerationModelChoice defaultChoice;
  final List<ImageGenerationModelChoice> choices;
  final String revision;

  bool get hasMultiple => choices.length > 1;
}

class ImageGenerationRepository extends MediaGenerationRepository {
  const ImageGenerationRepository(
    SettingsStorage settings,
    Future<ProviderProfileRepository> Function() profiles,
  ) : super(MediaGenerationKind.image, settings, profiles);

  static const _client = ImageGenerationClient();

  /// 解析默认生图模型及所有有效的备选生图模型（失效的备选服务商自动跳过，不阻塞默认生图）。
  Future<ImageGenerationCatalogBinding?> catalogBinding() async {
    final settings = read();
    if (settings == null) return null;
    final defaultBinding = await binding();
    if (defaultBinding == null) return null;

    final defaultProfile = await profile(defaultBinding.target.profileId);
    final rawEntries =
        <
          ({
            String profileName,
            MediaGenerationBinding binding,
            String? note,
            bool isDefault,
          })
        >[
          (
            profileName: defaultProfile?.name ?? '',
            binding: defaultBinding,
            note: null,
            isDefault: true,
          ),
        ];

    final seenTargets = <(String, String)>{
      (defaultBinding.target.profileId, defaultBinding.target.modelId),
    };
    for (final preset in settings.imagePresets) {
      final key = (preset.target.profileId, preset.target.modelId);
      if (!seenTargets.add(key)) continue;
      final resolved = await resolveImagePresetBinding(preset);
      if (resolved == null) continue;
      final presetProfile = await profile(preset.target.profileId);
      rawEntries.add((
        profileName: presetProfile?.name ?? '',
        binding: resolved,
        note: preset.note,
        isDefault: false,
      ));
    }

    // 检查是否存在跨服务商的同名 modelId，若有冲突则自动附带服务商名以消除歧义。
    final modelIdCounts = <String, int>{};
    for (final entry in rawEntries) {
      final id = entry.binding.target.modelId;
      modelIdCounts[id] = (modelIdCounts[id] ?? 0) + 1;
    }
    final usedKeys = <String>{};
    final choices = <ImageGenerationModelChoice>[];
    for (var i = 0; i < rawEntries.length; i++) {
      final entry = rawEntries[i];
      final id = entry.binding.target.modelId;
      var selectorKey = (modelIdCounts[id] ?? 0) > 1
          ? (entry.profileName.isNotEmpty
                ? '$id (${entry.profileName})'
                : '$id#${i + 1}')
          : id;
      if (!usedKeys.add(selectorKey)) {
        selectorKey = '$selectorKey#${i + 1}';
        usedKeys.add(selectorKey);
      }
      choices.add(
        ImageGenerationModelChoice(
          selectorKey: selectorKey,
          profileName: entry.profileName,
          binding: entry.binding,
          note: entry.note,
          isDefault: entry.isDefault,
        ),
      );
    }

    final catalogRevision = definitionDigest([
      for (final c in choices) [c.selectorKey, c.binding.revision, c.note],
    ]);
    if (!identical(settings, read())) return null;
    return ImageGenerationCatalogBinding(
      defaultChoice: choices.first,
      choices: List.unmodifiable(choices),
      revision: catalogRevision,
    );
  }

  Future<List<ImageCatalogModel>> listModels(
    String profileId,
    ImageGenerationProtocol protocol,
    Future<void> cancellation,
  ) async {
    final provider = await profile(profileId);
    if (provider == null || !supportsMediaGeneration(provider.protocol)) {
      throw const OperationFailure('请选择可用的图像服务商');
    }
    final base = MediaGenerationRepository.mediaBaseUri(
      provider.baseUrl,
      image: protocol,
    );
    if (base == null) throw const OperationFailure('图像服务商地址无效');
    final credentials = await profileCredentials(provider);
    if (provider.requiresKey && credentials.apiKey.trim().isEmpty) {
      throw const OperationFailure('图像服务商尚未配置 API Key');
    }
    return _client.listModels(
      baseUri: base,
      protocol: protocol,
      apiKey: provider.requiresKey ? credentials.apiKey : null,
      customHeaders: credentials.customHeaders,
      proxy: credentials.proxy,
      cancellation: cancellation,
    );
  }

  Future<ImageGenerationResult> generate({
    required MediaGenerationBinding binding,
    required ImageGenerationRequest request,
    required Future<void> cancellation,
    required void Function() checkCancellation,
    String? expectedCatalogRevision,
    void Function(String)? onProgress,
  }) async {
    final credentials = expectedCatalogRevision == null
        ? await readCredentials(binding)
        : await readCredentialsForTarget(
            binding,
            isStillValid: () async {
              final current = await catalogBinding();
              return current != null &&
                  current.revision == expectedCatalogRevision &&
                  current.choices.any(
                    (c) =>
                        c.binding.target == binding.target &&
                        c.binding.revision == binding.revision,
                  );
            },
          );
    checkCancellation();
    return _client.generate(
      baseUri: binding.baseUri,
      protocol: binding.image!.protocol,
      modelId: binding.target.modelId,
      apiKey: binding.requiresKey ? credentials.apiKey : null,
      customHeaders: credentials.customHeaders,
      proxy: credentials.proxy,
      request: request,
      cancellation: cancellation,
      onProgress: onProgress,
    );
  }
}

@Riverpod(keepAlive: true, dependencies: [settingsStorage])
ImageGenerationRepository imageGenerationRepository(Ref ref) =>
    ImageGenerationRepository(
      ref.watch(settingsStorageProvider),
      () => ref.read(providerProfileRepositoryProvider.future),
    );
