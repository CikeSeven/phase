import 'dart:convert';

import 'package:dio/dio.dart';

import '../../../core/error/failure.dart';
import '../../models/image_generation.dart';
import '../../models/provider_gateway.dart';
import 'media_http_support.dart';
import 'web_request_scope.dart';

/// 多协议图像生成与参考图编辑客户端。
///
/// 职责边界：
/// - 输入：服务端点基础地址、协议枚举、模型 ID、鉴权/代理配置与 [ImageGenerationRequest]。
/// - 输出：[ImageGenerationResult]（1–4 张已校验魔数与像素尺寸的图片、可选改写提示词与模型文字）。
/// - 副作用：发起 HTTPS/HTTP 远端推理与产物下载请求，全程复用服务商代理配置并支持即时取消。
class ImageGenerationClient {
  const ImageGenerationClient();

  static const maxImageBytes = 24 * 1024 * 1024;
  static const _maxJsonBytes = 48 * 1024 * 1024;
  static const _timeout = Duration(minutes: 4);
  static const _dashScopePollInterval = Duration(seconds: 3);

  Future<List<ImageCatalogModel>> listModels({
    required Uri baseUri,
    required ImageGenerationProtocol protocol,
    required String? apiKey,
    required Future<void> cancellation,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
  }) async {
    final isGoogle =
        protocol == ImageGenerationProtocol.geminiNative ||
        protocol == ImageGenerationProtocol.googleImagen;
    final endpoint = isGoogle
        ? resolveGoogleApiBaseUri(baseUri).resolve('models')
        : baseUri.resolve('models');
    final scope = WebRequestScope(
      timeout: const Duration(seconds: 25),
      cancellation: cancellation,
    );
    final dio = createMediaDio(
      apiKey: apiKey,
      googleApiKeyHeader: isGoogle,
      customHeaders: customHeaders,
      proxy: proxy,
      receiveTimeout: const Duration(seconds: 25),
    );
    try {
      final response = await scope.guard(
        dio.getUri<ResponseBody>(
          endpoint,
          cancelToken: scope.cancelToken,
          options: Options(responseType: ResponseType.stream),
        ),
      );
      final json = await readMediaJsonResponse(
        response,
        scope,
        actionLabel: '读取图像模型列表',
        maxBytes: 8 * 1024 * 1024,
      );
      final rawList = isGoogle ? json['models'] : json['data'];
      return ImageCatalogModel.readList(rawList, isGoogle: isGoogle);
    } on WebFailure catch (error) {
      if (error.code == 'cancelled') {
        throw const CancelledFailure('图像模型列表读取已取消');
      }
      throw const OperationFailure('读取图像模型列表超时或响应过大');
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw const CancelledFailure('图像模型列表读取已取消');
      }
      throw const OperationFailure('无法连接服务商获取图像模型列表');
    } on FormatException {
      throw const OperationFailure('服务商返回了无法解析的模型列表');
    } finally {
      scope.close();
      dio.close(force: true);
    }
  }

  Future<ImageGenerationResult> generate({
    required Uri baseUri,
    required ImageGenerationProtocol protocol,
    required String modelId,
    required String? apiKey,
    required ImageGenerationRequest request,
    required Future<void> cancellation,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    void Function(String)? onProgress,
  }) async {
    final scope = WebRequestScope(
      timeout: _timeout,
      cancellation: cancellation,
    );
    final isGoogle =
        protocol == ImageGenerationProtocol.geminiNative ||
        protocol == ImageGenerationProtocol.googleImagen;
    final dio = createMediaDio(
      apiKey: apiKey,
      googleApiKeyHeader: isGoogle,
      customHeaders: customHeaders,
      proxy: proxy,
      receiveTimeout: _timeout,
    );
    try {
      return switch (protocol) {
        ImageGenerationProtocol.openaiImages => await _generateOpenAi(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
          proxy: proxy,
          apiKey: apiKey,
        ),
        ImageGenerationProtocol.geminiNative => await _generateGeminiNative(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
        ),
        ImageGenerationProtocol.googleImagen => await _generateGoogleImagen(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
        ),
        ImageGenerationProtocol.openRouterChat => await _generateOpenRouterChat(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
          proxy: proxy,
          apiKey: apiKey,
        ),
        ImageGenerationProtocol.volcengineSeedream => await _generateSeedream(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
          proxy: proxy,
          apiKey: apiKey,
        ),
        ImageGenerationProtocol.dashScope => await _generateDashScope(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
          proxy: proxy,
          onProgress: onProgress,
        ),
        ImageGenerationProtocol.xaiImages => await _generateXai(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
          proxy: proxy,
          apiKey: apiKey,
        ),
      };
    } on WebFailure catch (error) {
      throw switch (error.code) {
        'cancelled' => const CancelledFailure('图像生成已取消'),
        'timeout' => const OperationFailure('图像生成超时，请重试'),
        'responseTooLarge' => const OperationFailure('图像生成响应超过大小上限'),
        _ => OperationFailure(
          error.userMessage.isNotEmpty
              ? error.userMessage
              : '图像下载失败，服务商需返回有效图片数据或地址',
        ),
      };
    } on DioException catch (error) {
      throw switch (error.type) {
        DioExceptionType.cancel => const CancelledFailure('图像生成已取消'),
        DioExceptionType.connectionTimeout ||
        DioExceptionType.sendTimeout ||
        DioExceptionType.receiveTimeout ||
        DioExceptionType.transformTimeout => const OperationFailure(
          '图像生成请求超时，请重试',
        ),
        _ => const NetworkFailure('图像生成网络请求失败，请检查网络连接或代理配置'),
      };
    } on Failure {
      rethrow;
    } on FormatException {
      throw const OperationFailure('生图接口返回的图像数据格式无效');
    } on Exception {
      throw const OperationFailure('未收到完整的图像生成结果');
    } finally {
      scope.close();
      dio.close(force: true);
    }
  }

  Future<ImageGenerationResult> _generateOpenAi({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required ImageGenerationRequest request,
    required ResolvedProxyConfig proxy,
    required String? apiKey,
  }) async {
    final resolvedSize = _resolveOpenAiSize(
      size: request.size,
      aspectRatio: request.aspectRatio,
    );
    final Response<ResponseBody> response;
    if (request.isEdit) {
      final endpoint = baseUri.resolve('images/edits');
      final form = FormData();
      form.fields.add(MapEntry('model', modelId));
      form.fields.add(MapEntry('prompt', request.prompt));
      if (resolvedSize != null) form.fields.add(MapEntry('size', resolvedSize));
      if (request.quality != null) {
        form.fields.add(MapEntry('quality', request.quality!));
      }
      if (request.background != null) {
        form.fields.add(MapEntry('background', request.background!));
      }
      if (request.outputFormat != null) {
        form.fields.add(MapEntry('output_format', request.outputFormat!));
      }
      if (request.count > 1) {
        form.fields.add(MapEntry('n', '${request.count}'));
      }
      for (final MapEntry(:key, :value) in request.extraParameters.entries) {
        if (value != null) form.fields.add(MapEntry(key, '$value'));
      }
      final multi = request.referenceImages.length > 1;
      final imageField = multi ? 'image[]' : 'image';
      for (final ref in request.referenceImages) {
        form.files.add(
          MapEntry(
            imageField,
            MultipartFile.fromBytes(
              ref.bytes,
              filename: ref.fileName,
              contentType: DioMediaType.parse(ref.mimeType),
            ),
          ),
        );
      }
      if (request.maskImage case final mask?) {
        form.files.add(
          MapEntry(
            'mask',
            MultipartFile.fromBytes(
              mask.bytes,
              filename: mask.fileName,
              contentType: DioMediaType.parse(mask.mimeType),
            ),
          ),
        );
      }
      response = await scope.guard(
        dio.postUri<ResponseBody>(
          endpoint,
          data: form,
          cancelToken: scope.cancelToken,
          options: Options(responseType: ResponseType.stream),
        ),
      );
    } else {
      final endpoint = baseUri.resolve('images/generations');
      final payload = <String, Object?>{
        ...request.extraParameters,
        'model': modelId,
        'prompt': request.prompt,
        'size': ?resolvedSize,
        'quality': ?request.quality,
        'background': ?request.background,
        'output_format': ?request.outputFormat,
        if (request.count > 1) 'n': request.count,
      };
      response = await scope.guard(
        dio.postUri<ResponseBody>(
          endpoint,
          data: payload,
          cancelToken: scope.cancelToken,
          options: Options(
            contentType: Headers.jsonContentType,
            responseType: ResponseType.stream,
          ),
        ),
      );
    }
    final json = await readMediaJsonResponse(
      response,
      scope,
      actionLabel: '图像生成',
      maxBytes: _maxJsonBytes,
    );
    return _extractOpenAiDataImages(
      json,
      scope: scope,
      proxy: proxy,
      authOrigin: baseUri,
      apiKey: apiKey,
    );
  }

  Future<ImageGenerationResult> _generateGeminiNative({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required ImageGenerationRequest request,
  }) async {
    final googleBase = resolveGoogleApiBaseUri(baseUri);
    final encodedModel = Uri.encodeComponent(modelId);
    final endpoint = googleBase.resolve('models/$encodedModel:generateContent');
    final parts = <Map<String, Object?>>[
      for (final ref in request.referenceImages)
        {
          'inlineData': {
            'mimeType': ref.mimeType,
            'data': base64Encode(ref.bytes),
          },
        },
      {'text': request.prompt},
    ];
    final imageConfig = <String, Object?>{
      if (request.aspectRatio != null && request.aspectRatio!.isNotEmpty)
        'aspectRatio': request.aspectRatio,
      'imageSize': ?_normalizeTierSize(request.size),
    };
    final payload = <String, Object?>{
      'contents': [
        {'role': 'user', 'parts': parts},
      ],
      'generationConfig': {
        'responseModalities': ['TEXT', 'IMAGE'],
        if (imageConfig.isNotEmpty) 'imageConfig': imageConfig,
        ...request.extraParameters,
      },
    };
    final response = await scope.guard(
      dio.postUri<ResponseBody>(
        endpoint,
        data: payload,
        cancelToken: scope.cancelToken,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.stream,
        ),
      ),
    );
    final json = await readMediaJsonResponse(
      response,
      scope,
      actionLabel: 'Gemini 图像生成',
      maxBytes: _maxJsonBytes,
    );
    final candidates = json['candidates'];
    final images = <GeneratedImage>[];
    final textParts = <String>[];
    if (candidates is List) {
      for (final candidate in candidates.whereType<Map>()) {
        final content = candidate['content'];
        final rawParts = content is Map ? content['parts'] : null;
        if (rawParts is! List) continue;
        for (final part in rawParts.whereType<Map>()) {
          final inline = part['inlineData'] ?? part['inline_data'];
          if (inline is Map) {
            final data = inline['data'];
            if (data is String && data.isNotEmpty) {
              final bytes = decodeBase64ImagePayload(
                data,
                maxBytes: maxImageBytes,
              );
              images.add(
                identifyGeneratedImage(bytes, maxBytes: maxImageBytes),
              );
            }
          }
          if (part['text'] case final String text when text.trim().isNotEmpty) {
            if (part['thought'] != true) textParts.add(text.trim());
          }
        }
      }
    }
    if (images.isEmpty) {
      final blockReason = _readGeminiBlockReason(json);
      final note = textParts.isNotEmpty ? textParts.join('\n') : blockReason;
      throw OperationFailure(
        note != null && note.isNotEmpty
            ? 'Gemini 未返回图片：$note'
            : 'Gemini 未返回图像数据，请确认所选模型支持图像输出',
      );
    }
    scope.check();
    return ImageGenerationResult(
      images: images,
      text: textParts.isEmpty ? null : textParts.join('\n'),
    );
  }

  Future<ImageGenerationResult> _generateGoogleImagen({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required ImageGenerationRequest request,
  }) async {
    final googleBase = resolveGoogleApiBaseUri(baseUri);
    final encodedModel = Uri.encodeComponent(modelId);
    final endpoint = googleBase.resolve('models/$encodedModel:predict');
    final outputMime = switch (request.outputFormat) {
      'jpeg' => 'image/jpeg',
      'webp' => 'image/webp',
      'png' => 'image/png',
      _ => null,
    };
    final params = <String, Object?>{
      'sampleCount': request.count.clamp(1, 4),
      if (request.aspectRatio != null && request.aspectRatio!.isNotEmpty)
        'aspectRatio': request.aspectRatio,
      'imageSize': ?_normalizeTierSize(request.size),
      if (outputMime != null) 'outputOptions': {'mimeType': outputMime},
      ...request.extraParameters,
    };
    final payload = <String, Object?>{
      'instances': [
        {'prompt': request.prompt},
      ],
      'parameters': params,
    };
    final response = await scope.guard(
      dio.postUri<ResponseBody>(
        endpoint,
        data: payload,
        cancelToken: scope.cancelToken,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.stream,
        ),
      ),
    );
    final json = await readMediaJsonResponse(
      response,
      scope,
      actionLabel: 'Google Imagen 生图',
      maxBytes: _maxJsonBytes,
    );
    final predictions = json['predictions'];
    final images = <GeneratedImage>[];
    if (predictions is List) {
      for (final item in predictions.whereType<Map>()) {
        final encoded = item['bytesBase64Encoded'];
        if (encoded is String && encoded.isNotEmpty) {
          final bytes = decodeBase64ImagePayload(
            encoded,
            maxBytes: maxImageBytes,
          );
          images.add(identifyGeneratedImage(bytes, maxBytes: maxImageBytes));
        }
      }
    }
    if (images.isEmpty) {
      throw const OperationFailure('Google Imagen 未返回图像数据');
    }
    scope.check();
    return ImageGenerationResult(images: images);
  }

  Future<ImageGenerationResult> _generateOpenRouterChat({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required ImageGenerationRequest request,
    required ResolvedProxyConfig proxy,
    required String? apiKey,
  }) async {
    final endpoint = baseUri.resolve('chat/completions');
    final userContent = request.referenceImages.isEmpty
        ? request.prompt
        : <Map<String, Object?>>[
            for (final ref in request.referenceImages)
              {
                'type': 'image_url',
                'image_url': {'url': ref.toDataUrl()},
              },
            {'type': 'text', 'text': request.prompt},
          ];
    final imageConfig = <String, Object?>{
      if (request.aspectRatio != null && request.aspectRatio!.isNotEmpty)
        'aspect_ratio': request.aspectRatio,
      'image_size': ?_normalizeTierSize(request.size),
    };
    final payload = <String, Object?>{
      ...request.extraParameters,
      'model': modelId,
      'modalities': ['image', 'text'],
      'messages': [
        {'role': 'user', 'content': userContent},
      ],
      if (imageConfig.isNotEmpty) 'image_config': imageConfig,
    };
    final response = await scope.guard(
      dio.postUri<ResponseBody>(
        endpoint,
        data: payload,
        cancelToken: scope.cancelToken,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.stream,
        ),
      ),
    );
    final json = await readMediaJsonResponse(
      response,
      scope,
      actionLabel: 'OpenRouter 图像生成',
      maxBytes: _maxJsonBytes,
    );
    final choices = json['choices'];
    final images = <GeneratedImage>[];
    final textParts = <String>[];
    final urlsToFetch = <String>[];

    void collectUrlOrData(String raw) {
      if (raw.startsWith('data:')) {
        final bytes = decodeBase64ImagePayload(raw, maxBytes: maxImageBytes);
        images.add(identifyGeneratedImage(bytes, maxBytes: maxImageBytes));
      } else if (raw.startsWith('http://') || raw.startsWith('https://')) {
        urlsToFetch.add(raw);
      }
    }

    if (choices is List) {
      for (final choice in choices.whereType<Map>()) {
        final message = choice['message'];
        if (message is! Map) continue;
        final msgImages = message['images'];
        if (msgImages is List) {
          for (final item in msgImages.whereType<Map>()) {
            final nested = item['image_url'];
            final url = nested is Map
                ? nested['url']
                : (item['url'] ?? item['b64_json']);
            if (url is String && url.isNotEmpty) {
              if (item['b64_json'] == url && !url.startsWith('data:')) {
                final bytes = decodeBase64ImagePayload(
                  url,
                  maxBytes: maxImageBytes,
                );
                images.add(
                  identifyGeneratedImage(bytes, maxBytes: maxImageBytes),
                );
              } else {
                collectUrlOrData(url);
              }
            }
          }
        }
        final content = message['content'];
        if (content is String && content.trim().isNotEmpty) {
          textParts.add(content.trim());
        } else if (content is List) {
          for (final part in content.whereType<Map>()) {
            if (part['type'] == 'image_url') {
              final nested = part['image_url'];
              final url = nested is Map ? nested['url'] : part['url'];
              if (url is String && url.isNotEmpty) collectUrlOrData(url);
            } else if (part['text'] case final String text
                when text.trim().isNotEmpty) {
              textParts.add(text.trim());
            }
          }
        }
      }
    }

    for (final url in urlsToFetch) {
      final bytes = await downloadMediaBytes(
        url: url,
        scope: scope,
        proxy: proxy,
        maxBytes: maxImageBytes,
        authOrigin: baseUri,
        authHeaders: {
          if (apiKey != null && apiKey.isNotEmpty)
            'Authorization': 'Bearer $apiKey',
        },
      );
      images.add(identifyGeneratedImage(bytes, maxBytes: maxImageBytes));
    }

    if (images.isEmpty) {
      final note = textParts.isNotEmpty ? textParts.join('\n') : null;
      throw OperationFailure(
        note != null
            ? 'OpenRouter 模型未返回图片：$note'
            : 'OpenRouter 未返回图像数据，请确认所选模型支持图像输出',
      );
    }
    scope.check();
    return ImageGenerationResult(
      images: images,
      text: textParts.isEmpty ? null : textParts.join('\n'),
    );
  }

  Future<ImageGenerationResult> _generateSeedream({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required ImageGenerationRequest request,
    required ResolvedProxyConfig proxy,
    required String? apiKey,
  }) async {
    final arkBase = resolveVolcengineApiBaseUri(baseUri);
    final endpoint = arkBase.resolve('images/generations');
    final resolvedSize =
        request.size ?? _aspectRatioToSeedreamSize(request.aspectRatio);
    final payload = <String, Object?>{
      ...request.extraParameters,
      'model': modelId,
      'prompt': request.prompt,
      'size': ?resolvedSize,
      if (request.count > 1) 'n': request.count,
      if (request.referenceImages.length == 1)
        'image': request.referenceImages.single.toDataUrl()
      else if (request.referenceImages.length > 1)
        'image': [for (final ref in request.referenceImages) ref.toDataUrl()],
      'response_format': 'b64_json',
    };
    final response = await scope.guard(
      dio.postUri<ResponseBody>(
        endpoint,
        data: payload,
        cancelToken: scope.cancelToken,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.stream,
        ),
      ),
    );
    final json = await readMediaJsonResponse(
      response,
      scope,
      actionLabel: 'Seedream 图像生成',
      maxBytes: _maxJsonBytes,
    );
    return _extractOpenAiDataImages(
      json,
      scope: scope,
      proxy: proxy,
      authOrigin: arkBase,
      apiKey: apiKey,
    );
  }

  Future<ImageGenerationResult> _generateDashScope({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required ImageGenerationRequest request,
    required ResolvedProxyConfig proxy,
    void Function(String)? onProgress,
  }) async {
    final dashBase = resolveDashScopeApiBaseUri(baseUri);
    final endpoint = dashBase.resolve(
      'services/aigc/text2image/image-synthesis',
    );
    final size = _resolveDashScopeSize(
      size: request.size,
      aspectRatio: request.aspectRatio,
    );
    final payload = <String, Object?>{
      'model': modelId,
      'input': {
        'prompt': request.prompt,
        if (request.negativePrompt != null &&
            request.negativePrompt!.isNotEmpty)
          'negative_prompt': request.negativePrompt,
      },
      'parameters': {
        'size': ?size,
        'n': request.count.clamp(1, 4),
        ...request.extraParameters,
      },
    };
    final submit = await scope.guard(
      dio.postUri<ResponseBody>(
        endpoint,
        data: payload,
        cancelToken: scope.cancelToken,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.stream,
          headers: const {'X-DashScope-Async': 'enable'},
        ),
      ),
    );
    var json = await readMediaJsonResponse(
      submit,
      scope,
      actionLabel: '阿里云百炼生图',
      maxBytes: 8 * 1024 * 1024,
    );
    var output = json['output'] as Map<String, dynamic>?;
    final taskId = output?['task_id'] as String?;
    var status = (output?['task_status'] as String? ?? '').toUpperCase();
    if (taskId != null && taskId.isNotEmpty) {
      final taskUri = dashBase.resolve('tasks/${Uri.encodeComponent(taskId)}');
      while (const {'PENDING', 'RUNNING', 'SUSPENDED'}.contains(status)) {
        onProgress?.call(status == 'PENDING' ? '图像排队中' : '图像生成中');
        await scope.guard(Future<void>.delayed(_dashScopePollInterval));
        final poll = await scope.guard(
          dio.getUri<ResponseBody>(
            taskUri,
            cancelToken: scope.cancelToken,
            options: Options(responseType: ResponseType.stream),
          ),
        );
        json = await readMediaJsonResponse(
          poll,
          scope,
          actionLabel: '查询生图任务',
          maxBytes: 8 * 1024 * 1024,
        );
        output = json['output'] as Map<String, dynamic>?;
        status = (output?['task_status'] as String? ?? '').toUpperCase();
      }
      if (status != 'SUCCEEDED') {
        final reason = extractErrorMessageFromObject(output ?? json);
        throw MediaApiFailure(
          reason != null ? '阿里云百炼生图失败：$reason' : '阿里云百炼生图任务未成功（$status）',
          providerMessage: reason,
          taskId: taskId,
        );
      }
    }

    final urls = <String>[];
    String? revisedPrompt;
    final results = output?['results'];
    if (results is List) {
      for (final item in results.whereType<Map>()) {
        if (item['url'] case final String u when u.isNotEmpty) urls.add(u);
        if (revisedPrompt == null && item['actual_prompt'] is String) {
          revisedPrompt = item['actual_prompt'] as String;
        }
      }
    }
    if (urls.isEmpty) {
      throw const OperationFailure('阿里云百炼未返回生成的图片地址');
    }
    onProgress?.call('正在下载图片');
    final images = <GeneratedImage>[];
    for (final url in urls) {
      final bytes = await downloadMediaBytes(
        url: url,
        scope: scope,
        proxy: proxy,
        maxBytes: maxImageBytes,
      );
      images.add(identifyGeneratedImage(bytes, maxBytes: maxImageBytes));
    }
    scope.check();
    return ImageGenerationResult(images: images, revisedPrompt: revisedPrompt);
  }

  Future<ImageGenerationResult> _generateXai({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required ImageGenerationRequest request,
    required ResolvedProxyConfig proxy,
    required String? apiKey,
  }) async {
    final endpoint = baseUri.resolve(
      request.isEdit ? 'images/edits' : 'images/generations',
    );
    final payload = <String, Object?>{
      ...request.extraParameters,
      'model': modelId,
      'prompt': request.prompt,
      if (request.count > 1) 'n': request.count,
      if (request.aspectRatio != null && request.aspectRatio!.isNotEmpty)
        'aspect_ratio': request.aspectRatio,
      'resolution': ?_normalizeLowerTierSize(request.size),
      'quality': ?request.quality,
      if (request.referenceImages.length == 1)
        'image': {'url': request.referenceImages.single.toDataUrl()}
      else if (request.referenceImages.length > 1)
        'images': [
          for (final ref in request.referenceImages) {'url': ref.toDataUrl()},
        ],
      'response_format': 'b64_json',
    };
    final response = await scope.guard(
      dio.postUri<ResponseBody>(
        endpoint,
        data: payload,
        cancelToken: scope.cancelToken,
        options: Options(
          contentType: Headers.jsonContentType,
          responseType: ResponseType.stream,
        ),
      ),
    );
    final json = await readMediaJsonResponse(
      response,
      scope,
      actionLabel: 'xAI 图像生成',
      maxBytes: _maxJsonBytes,
    );
    return _extractOpenAiDataImages(
      json,
      scope: scope,
      proxy: proxy,
      authOrigin: baseUri,
      apiKey: apiKey,
    );
  }

  Future<ImageGenerationResult> _extractOpenAiDataImages(
    Map<String, dynamic> json, {
    required WebRequestScope scope,
    required ResolvedProxyConfig proxy,
    required Uri authOrigin,
    required String? apiKey,
  }) async {
    final rawData = json['data'];
    if (rawData is! List || rawData.isEmpty) {
      throw const OperationFailure('服务商未返回图像数据');
    }
    final images = <GeneratedImage>[];
    String? revisedPrompt;
    for (final item in rawData.whereType<Map>()) {
      if (revisedPrompt == null && item['revised_prompt'] is String) {
        final rp = (item['revised_prompt'] as String).trim();
        if (rp.isNotEmpty) revisedPrompt = rp;
      }
      if (item['b64_json'] case final String encoded when encoded.isNotEmpty) {
        final bytes = decodeBase64ImagePayload(
          encoded,
          maxBytes: maxImageBytes,
        );
        images.add(identifyGeneratedImage(bytes, maxBytes: maxImageBytes));
        continue;
      }
      if (item['url'] case final String url when url.isNotEmpty) {
        final bytes = await downloadMediaBytes(
          url: url,
          scope: scope,
          proxy: proxy,
          maxBytes: maxImageBytes,
          authOrigin: authOrigin,
          authHeaders: {
            if (apiKey != null && apiKey.isNotEmpty)
              'Authorization': 'Bearer $apiKey',
          },
        );
        images.add(identifyGeneratedImage(bytes, maxBytes: maxImageBytes));
      }
    }
    if (images.isEmpty) {
      throw const OperationFailure('服务商未返回图像数据');
    }
    scope.check();
    return ImageGenerationResult(images: images, revisedPrompt: revisedPrompt);
  }

  static String? _resolveOpenAiSize({String? size, String? aspectRatio}) {
    if (size != null && size.isNotEmpty) {
      final normalized = size.trim().toLowerCase().replaceAll('*', 'x');
      if (RegExp(r'^[1-9][0-9]{0,3}x[1-9][0-9]{0,3}$').hasMatch(normalized) ||
          normalized == 'auto') {
        return normalized;
      }
    }
    return switch (aspectRatio) {
      '1:1' => '1024x1024',
      '16:9' || '3:2' || '4:3' || '5:4' || '21:9' => '1536x1024',
      '9:16' || '2:3' || '3:4' || '4:5' => '1024x1536',
      _ => null,
    };
  }

  static String? _aspectRatioToSeedreamSize(String? aspectRatio) =>
      switch (aspectRatio) {
        '1:1' => '2048x2048',
        '16:9' => '2560x1440',
        '9:16' => '1440x2560',
        '4:3' => '2304x1728',
        '3:4' => '1728x2304',
        '5:4' => '2240x1792',
        '4:5' => '1792x2240',
        '3:2' => '2496x1664',
        '2:3' => '1664x2496',
        '21:9' => '3024x1296',
        _ => null,
      };

  static String? _resolveDashScopeSize({String? size, String? aspectRatio}) {
    if (size != null && size.isNotEmpty) {
      final normalized = size.trim().toLowerCase().replaceAll('x', '*');
      if (RegExp(r'^[1-9][0-9]{2,3}\*[1-9][0-9]{2,3}$').hasMatch(normalized)) {
        return normalized;
      }
    }
    return switch (aspectRatio) {
      '1:1' => '1024*1024',
      '16:9' => '1280*720',
      '9:16' => '720*1280',
      '4:3' => '1280*960',
      '3:4' => '960*1280',
      '5:4' => '1280*1024',
      '4:5' => '1024*1280',
      '3:2' => '1440*960',
      '2:3' => '960*1440',
      '21:9' => '1440*640',
      _ => null,
    };
  }

  static String? _normalizeTierSize(String? size) {
    if (size == null) return null;
    final upper = size.trim().toUpperCase();
    return const {'512', '1K', '2K', '4K'}.contains(upper) ? upper : null;
  }

  static String? _normalizeLowerTierSize(String? size) {
    final tier = _normalizeTierSize(size);
    return tier?.toLowerCase();
  }

  static String? _readGeminiBlockReason(Map<String, dynamic> json) {
    final feedback = json['promptFeedback'];
    if (feedback is Map && feedback['blockReason'] is String) {
      return '请求被安全策略拦截（${feedback['blockReason']}）';
    }
    final candidates = json['candidates'];
    if (candidates is List &&
        candidates.isNotEmpty &&
        candidates.first is Map) {
      final reason = (candidates.first as Map)['finishReason'];
      if (reason is String && reason != 'STOP') {
        return '生成中止（$reason）';
      }
    }
    return null;
  }
}
