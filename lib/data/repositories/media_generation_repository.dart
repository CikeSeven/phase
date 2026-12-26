import '../../core/error/failure.dart';
import '../datasources/local/settings_storage.dart';
import '../datasources/remote/media_http_support.dart';
import '../models/api_protocol.dart';
import '../models/image_generation.dart';
import '../models/media_generation.dart';
import '../models/provider_gateway.dart';
import '../models/provider_profile.dart';
import '../models/tool_source.dart';
import '../models/video_generation.dart';
import 'provider_profile_repository.dart';

typedef MediaGenerationBinding = ({
  MediaGenerationTarget target,
  Uri baseUri,
  Uri endpoint,
  ApiProtocol apiProtocol,
  bool requiresKey,
  ImageGenerationOptions? image,
  VideoGenerationOptions? video,
  String revision,
});

abstract class MediaGenerationRepository {
  const MediaGenerationRepository(this.kind, this._settings, this._profiles);

  final MediaGenerationKind kind;
  final SettingsStorage _settings;
  final Future<ProviderProfileRepository> Function() _profiles;

  MediaGenerationSettings? read() => _settings.readMediaGeneration(kind);

  Future<ProviderProfile?> profile(String id) async =>
      (await _profiles()).getProfile(id);

  Future<String?> profileKey(ProviderProfile profile) async {
    if (!profile.requiresKey) return null;
    final resolved = await profileCredentials(profile);
    return resolved.apiKey.isEmpty ? null : resolved.apiKey;
  }

  /// 解析服务商的完整运行期网关凭据（含多 Key 轮询、加密自定义请求头与代理）。
  Future<ProviderRuntimeCredentials> profileCredentials(
    ProviderProfile profile,
  ) async => (await _profiles()).credentialResolver.resolve(profile);

  Future<void> save(MediaGenerationSettings? settings) async {
    if (settings != null) {
      if (await _bindingFor(settings) == null) {
        throw OperationFailure('请选择有效的服务商和${kind.modelLabel}');
      }
      if (kind == MediaGenerationKind.image &&
          settings.imagePresets.isNotEmpty) {
        for (final preset in settings.imagePresets) {
          if (await resolveImagePresetBinding(preset) == null) {
            throw OperationFailure('备选图像模型「${preset.target.modelId}」的服务商或协议无效');
          }
        }
      }
    }
    await _settings.writeMediaGeneration(kind, settings);
  }

  Future<MediaGenerationBinding?> binding() async {
    final settings = read();
    if (settings == null) return null;
    final binding = await _bindingFor(settings);
    return identical(settings, read()) ? binding : null;
  }

  /// 解析单个备选图像模型条目的运行期绑定（供多模型切换与保存前校验复用）。
  Future<MediaGenerationBinding?> resolveImagePresetBinding(
    ImageModelPreset preset,
  ) => _bindingForTarget(
    target: preset.target,
    imageOptions: preset.options,
    videoOptions: null,
  );

  Future<MediaGenerationBinding?> _bindingFor(
    MediaGenerationSettings settings,
  ) => _bindingForTarget(
    target: settings.target,
    imageOptions: settings.image,
    videoOptions: settings.video,
    extraRevisionSeed: settings.imagePresets.isEmpty
        ? null
        : [for (final p in settings.imagePresets) p.toJson()],
  );

  Future<MediaGenerationBinding?> _bindingForTarget({
    required MediaGenerationTarget target,
    required ImageGenerationOptions? imageOptions,
    required VideoGenerationOptions? videoOptions,
    Object? extraRevisionSeed,
  }) async {
    final video = videoOptions;
    if ((kind == MediaGenerationKind.video) != (video != null) ||
        target.modelId.trim().isEmpty ||
        target.modelId.length > 256) {
      return null;
    }
    final profile = await this.profile(target.profileId);
    if (profile == null || !supportsMediaGeneration(profile.protocol)) {
      return null;
    }

    // 生图配置向后兼容：未显式写入 ImageGenerationOptions 的老配置自动按服务商+模型推断协议。
    final image = kind == MediaGenerationKind.image
        ? (imageOptions ??
                  ImageGenerationOptions(
                    ImageGenerationProtocol.infer(
                      apiProtocol: profile.protocol,
                      baseUrl: profile.baseUrl,
                      modelId: target.modelId,
                    ),
                  ))
              .normalizedForProtocol()
        : null;

    if (image != null && !image.protocol.compatibleWith(profile.protocol)) {
      return null;
    }
    if (video != null && !video.protocol.compatibleWith(profile.protocol)) {
      return null;
    }

    final baseUri = mediaBaseUri(
      profile.baseUrl,
      image: image?.protocol,
      video: video?.protocol,
    );
    if (baseUri == null) return null;

    final endpoint = _resolveEndpoint(
      baseUri,
      modelId: target.modelId,
      image: image?.protocol,
      video: video?.protocol,
    );

    return (
      target: target,
      baseUri: baseUri,
      endpoint: endpoint,
      apiProtocol: profile.protocol,
      requiresKey: profile.requiresKey,
      image: image,
      video: video,
      revision: definitionDigest([
        target.profileId,
        target.modelId,
        endpoint.toString(),
        profile.protocol.name,
        profile.requiresKey,
        if (image != null) image.toJson(),
        if (video != null) video.toJson(),
        ?extraRevisionSeed,
      ]),
    );
  }

  static Uri _resolveEndpoint(
    Uri baseUri, {
    required String modelId,
    ImageGenerationProtocol? image,
    VideoGenerationProtocol? video,
  }) {
    if (image != null) {
      return switch (image) {
        ImageGenerationProtocol.geminiNative => resolveGoogleApiBaseUri(
          baseUri,
        ).resolve('models/${Uri.encodeComponent(modelId)}:generateContent'),
        ImageGenerationProtocol.googleImagen => resolveGoogleApiBaseUri(
          baseUri,
        ).resolve('models/${Uri.encodeComponent(modelId)}:predict'),
        ImageGenerationProtocol.dashScope => resolveDashScopeApiBaseUri(
          baseUri,
        ).resolve(image.endpoint),
        ImageGenerationProtocol.volcengineSeedream =>
          resolveVolcengineApiBaseUri(baseUri).resolve(image.endpoint),
        _ => baseUri.resolve(image.endpoint),
      };
    }
    if (video != null) {
      return switch (video) {
        VideoGenerationProtocol.googleVeo => resolveGoogleApiBaseUri(
          baseUri,
        ).resolve('models/${Uri.encodeComponent(modelId)}:predictLongRunning'),
        VideoGenerationProtocol.dashScope => resolveDashScopeApiBaseUri(
          baseUri,
        ).resolve(video.endpoint),
        VideoGenerationProtocol.seedance => resolveVolcengineApiBaseUri(
          baseUri,
        ).resolve(video.endpoint),
        _ => baseUri.resolve(video.endpoint),
      };
    }
    return baseUri;
  }

  static Uri? mediaBaseUri(
    String url, {
    ImageGenerationProtocol? image,
    VideoGenerationProtocol? video,
  }) {
    final baseUri = Uri.tryParse(url);
    if (baseUri == null ||
        !const {'http', 'https'}.contains(baseUri.scheme) ||
        baseUri.host.isEmpty ||
        baseUri.userInfo.isNotEmpty ||
        baseUri.hasQuery ||
        baseUri.hasFragment) {
      return null;
    }
    final path = baseUri.path;
    final isVolcengine =
        video == VideoGenerationProtocol.seedance ||
        image == ImageGenerationProtocol.volcengineSeedream;
    final basePath = (path.isEmpty || path == '/') && isVolcengine
        ? '/api/v3/'
        : path.endsWith('/')
        ? path
        : '$path/';
    return baseUri.replace(path: basePath);
  }

  Future<ProviderRuntimeCredentials> readCredentials(
    MediaGenerationBinding target,
  ) async {
    if (read()?.target != target.target) throw _changed;
    final profiles = await _profiles();
    final provider = await profiles.getProfile(target.target.profileId);
    if (provider == null) throw _changed;
    final credentials = await profiles.credentialResolver.resolve(provider);
    if ((await binding())?.revision != target.revision) throw _changed;
    if (target.requiresKey && credentials.apiKey.trim().isEmpty) {
      throw OperationFailure('${kind.label}服务商尚未配置 API Key');
    }
    return credentials;
  }

  /// 按具体目标绑定读取运行期凭据（支持跨服务商的备选生图模型）。
  Future<ProviderRuntimeCredentials> readCredentialsForTarget(
    MediaGenerationBinding target, {
    required Future<bool> Function() isStillValid,
  }) async {
    final profiles = await _profiles();
    final provider = await profiles.getProfile(target.target.profileId);
    if (provider == null) throw _changed;
    final credentials = await profiles.credentialResolver.resolve(provider);
    if (!await isStillValid()) throw _changed;
    if (target.requiresKey && credentials.apiKey.trim().isEmpty) {
      throw OperationFailure('${kind.label}服务商尚未配置 API Key');
    }
    return credentials;
  }

  Future<String?> readApiKey(MediaGenerationBinding target) async {
    final credentials = await readCredentials(target);
    return target.requiresKey ? credentials.apiKey : null;
  }

  OperationFailure get _changed =>
      OperationFailure('${kind.modelLabel}设置已变化，请在新消息里重试');
}
