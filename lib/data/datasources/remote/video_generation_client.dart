import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

import '../../../core/error/failure.dart';
import '../../models/provider_gateway.dart';
import '../../models/video_generation.dart';
import 'media_http_support.dart';
import 'web_fetch_client.dart';
import 'web_request_scope.dart';

/// 多协议视频生成客户端：
/// 支持火山方舟 Seedance、OpenRouter、Google Gemini Veo、OpenAI Sora、
/// 阿里云百炼通义万相、xAI Grok 与通用 OpenAI 兼容网关。
///
/// 特性：
/// - 支持文生视频、首帧图生视频、首尾帧插值、参考图视频与断点任务续查（`resumeTaskId`）；
/// - 全程复用服务商代理，包括下载视频与 3xx 重定向（跨主机自动剥离鉴权头）；
/// - 完整提取并脱敏服务商报错原因与任务编号，取消时对支持的协议尝试取消远端任务。
class VideoGenerationClient {
  const VideoGenerationClient();

  static const _maxVideoBytes = 256 * 1024 * 1024;
  static const _pollInterval = Duration(seconds: 10);
  static const _timeout = Duration(minutes: 15);
  static final _jobIdPattern = RegExp(
    r'^[A-Za-z0-9_-][A-Za-z0-9_.:/-]{0,239}$',
  );

  Future<List<VideoCatalogModel>> listModels({
    required Uri baseUri,
    required VideoGenerationProtocol protocol,
    required String? apiKey,
    required Future<void> cancellation,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
  }) async {
    final isGoogle = protocol == VideoGenerationProtocol.googleVeo;
    final endpoint = switch (protocol) {
      VideoGenerationProtocol.googleVeo => resolveGoogleApiBaseUri(
        baseUri,
      ).resolve('models'),
      VideoGenerationProtocol.openRouter => baseUri.resolve('videos/models'),
      VideoGenerationProtocol.seedance => resolveVolcengineApiBaseUri(
        baseUri,
      ).resolve('models'),
      _ => baseUri.resolve('models'),
    };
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
        actionLabel: '读取视频模型列表',
        maxBytes: 8 * 1024 * 1024,
      );
      final rawList = isGoogle ? json['models'] : json['data'];
      return VideoCatalogModel.readList(rawList, protocol, isGoogle: isGoogle);
    } on WebFailure catch (error) {
      if (error.code == 'cancelled') {
        throw const CancelledFailure('视频模型查询已停止');
      }
      throw const OperationFailure('读取视频模型列表超时或响应过大');
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        throw const CancelledFailure('视频模型查询已停止');
      }
      throw const OperationFailure('无法连接视频服务商获取模型列表');
    } on FormatException {
      throw const OperationFailure('服务商返回了无法解析的视频模型列表');
    } finally {
      scope.close();
      dio.close(force: true);
    }
  }

  Future<VideoGenerationResult> generate({
    required Uri baseUri,
    required VideoGenerationProtocol protocol,
    required String? apiKey,
    required String modelId,
    required VideoGenerationRequest request,
    required File destination,
    required Future<void> cancellation,
    Map<String, String> customHeaders = const {},
    ResolvedProxyConfig proxy = const ResolvedProxyConfig.system(),
    void Function(String)? onProgress,
    Duration pollInterval = _pollInterval,
  }) async {
    final scope = WebRequestScope(
      timeout: _timeout,
      cancellation: cancellation,
    );
    final isGoogle = protocol == VideoGenerationProtocol.googleVeo;
    final dio = createMediaDio(
      apiKey: apiKey,
      googleApiKeyHeader: isGoogle,
      customHeaders: customHeaders,
      proxy: proxy,
      receiveTimeout: const Duration(seconds: 90),
    );
    String? jobId;
    Uri? cancelUri;
    try {
      return switch (protocol) {
        VideoGenerationProtocol.googleVeo => await _runGoogleVeo(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          apiKey: apiKey,
          modelId: modelId,
          request: request,
          destination: destination,
          proxy: proxy,
          onProgress: onProgress,
          pollInterval: pollInterval,
          onJobId: (id) => jobId = id,
        ),
        VideoGenerationProtocol.dashScope => await _runDashScope(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          modelId: modelId,
          request: request,
          destination: destination,
          proxy: proxy,
          onProgress: onProgress,
          pollInterval: pollInterval,
          onJobId: (id) => jobId = id,
        ),
        _ => await _runStandardJobProtocol(
          dio: dio,
          scope: scope,
          baseUri: baseUri,
          protocol: protocol,
          apiKey: apiKey,
          modelId: modelId,
          request: request,
          destination: destination,
          proxy: proxy,
          onProgress: onProgress,
          pollInterval: pollInterval,
          onJobRegistered: (id, uriForCancel) {
            jobId = id;
            cancelUri = uriForCancel;
          },
        ),
      };
    } on WebFailure catch (error) {
      if (error.code == 'cancelled') {
        if (cancelUri != null) {
          unawaited(
            _bestEffortRemoteCancel(cancelUri!, apiKey, customHeaders, proxy),
          );
        }
        throw const CancelledFailure('视频生成已取消');
      }
      throw switch (error.code) {
        'timeout' => MediaApiFailure(
          jobId == null
              ? '等待视频服务响应超时'
              : '等待视频任务超时（任务编号 $jobId，可稍后用 resume_task_id 续查）',
          taskId: jobId,
        ),
        'responseTooLarge' => const OperationFailure('视频文件或服务响应超过 256 MiB 上限'),
        _ => MediaApiFailure(
          jobId == null ? '视频服务响应无效' : '视频下载失败（任务编号 $jobId）',
          taskId: jobId,
        ),
      };
    } on DioException catch (error) {
      if (error.type == DioExceptionType.cancel) {
        if (cancelUri != null) {
          unawaited(
            _bestEffortRemoteCancel(cancelUri!, apiKey, customHeaders, proxy),
          );
        }
        throw const CancelledFailure('视频生成已取消');
      }
      throw MediaApiFailure(
        jobId == null
            ? '连接视频服务失败，请检查网络或代理设置'
            : '视频连接中断（任务编号 $jobId，可稍后用 resume_task_id 续查）',
        taskId: jobId,
      );
    } on FileSystemException {
      throw const OperationFailure('无法写入视频文件，请检查可用存储空间');
    } on FormatException {
      throw const OperationFailure('视频服务返回了无法解析的数据');
    } finally {
      scope.close();
      dio.close(force: true);
    }
  }

  Future<VideoGenerationResult> _runStandardJobProtocol({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required VideoGenerationProtocol protocol,
    required String? apiKey,
    required String modelId,
    required VideoGenerationRequest request,
    required File destination,
    required ResolvedProxyConfig proxy,
    required void Function(String)? onProgress,
    required Duration pollInterval,
    required void Function(String id, Uri? cancelUri) onJobRegistered,
  }) async {
    final normalizedBase = protocol == VideoGenerationProtocol.seedance
        ? resolveVolcengineApiBaseUri(baseUri)
        : baseUri;
    final submitEndpoint = normalizedBase.resolve(protocol.endpoint);
    final statusBase = protocol == VideoGenerationProtocol.xaiVideo
        ? normalizedBase.resolve('videos')
        : submitEndpoint;

    Map<String, dynamic> job;
    String id;
    Uri pollUri;

    if (request.isResume) {
      id = request.resumeTaskId!.trim();
      _validateJobId(id);
      pollUri = _appendSegment(statusBase, id);
      onProgress?.call('正在查询远端视频任务状态');
      onJobRegistered(id, protocol.supportsRemoteCancel ? pollUri : null);
      job = await _getJson(dio, scope, pollUri, actionLabel: '查询视频任务');
    } else {
      onProgress?.call('正在提交视频生成任务');
      job = await _submitStandardJob(
        dio: dio,
        scope: scope,
        endpoint: submitEndpoint,
        protocol: protocol,
        modelId: modelId,
        request: request,
      );
      final rawId = job['id'] ?? job['request_id'] ?? job['task_id'];
      if (rawId is! String || !_jobIdPattern.hasMatch(rawId)) {
        throw const OperationFailure('视频服务未返回有效的任务编号');
      }
      id = rawId;
      final pollingUrl = job['polling_url'];
      pollUri = pollingUrl is String && pollingUrl.isNotEmpty
          ? WebFetchClient.validateUrl(pollingUrl)
          : _appendSegment(statusBase, id);
      onJobRegistered(
        id,
        protocol.supportsRemoteCancel ? _appendSegment(statusBase, id) : null,
      );
    }

    var status = _normalizeStatus(job['status']);
    while (_isPendingStatus(status)) {
      final pct = job['progress'];
      final phase = const {'pending', 'queued', 'submitted'}.contains(status)
          ? '视频排队中'
          : '视频生成中';
      onProgress?.call(
        pct is num && pct >= 0 && pct <= 100
            ? '$phase · ${pct.round()}%'
            : phase,
      );
      await scope.guard(Future<void>.delayed(pollInterval));
      try {
        job = await _getJson(dio, scope, pollUri, actionLabel: '查询视频任务');
        status = _normalizeStatus(job['status']);
      } on RateLimitFailure {
        onProgress?.call('视频服务限流，稍后自动重试查询');
      } on ServerFailure {
        onProgress?.call('视频服务繁忙，等待恢复查询');
      }
    }

    if (status == 'cancelled' || status == 'canceled') {
      throw const CancelledFailure('服务商取消了视频任务');
    }
    if (status == 'expired') {
      throw MediaApiFailure('视频任务已过期（$id）', taskId: id);
    }
    if (status == 'failed' || status == 'error') {
      final detail = extractErrorMessageFromObject(job['error'] ?? job);
      throw MediaApiFailure(
        detail != null ? '视频生成失败（$id）：$detail' : '视频服务生成失败（$id）',
        providerMessage: detail,
        taskId: id,
      );
    }
    if (!_isSucceededStatus(status)) {
      throw MediaApiFailure('视频服务返回了无法识别的任务状态「$status」（$id）', taskId: id);
    }

    onProgress?.call('正在下载视频');
    final downloadUrl = _extractDownloadUrl(
      job,
      protocol: protocol,
      statusBase: statusBase,
      id: id,
    );
    await downloadMediaToFile(
      url: downloadUrl,
      destination: destination,
      scope: scope,
      proxy: proxy,
      maxBytes: _maxVideoBytes,
      authOrigin: normalizedBase,
      authHeaders: {
        if (apiKey != null && apiKey.isNotEmpty)
          HttpHeaders.authorizationHeader: 'Bearer $apiKey',
      },
    );
    await verifyVideoFileHeader(destination);
    scope.check();
    return VideoGenerationResult(
      taskId: id,
      remoteDurationSeconds: _extractRemoteDuration(job),
      remoteResolution: _extractRemoteResolution(job),
    );
  }

  Future<Map<String, dynamic>> _submitStandardJob({
    required Dio dio,
    required WebRequestScope scope,
    required Uri endpoint,
    required VideoGenerationProtocol protocol,
    required String modelId,
    required VideoGenerationRequest request,
  }) async {
    final usesMultipart =
        (protocol == VideoGenerationProtocol.openaiSora ||
            protocol == VideoGenerationProtocol.compatible) &&
        request.firstFrame != null;
    if (usesMultipart) {
      final form = FormData();
      form.fields.add(MapEntry('model', modelId));
      form.fields.add(MapEntry('prompt', request.prompt));
      for (final MapEntry(:key, :value) in request.parameters.entries) {
        if (value != null) form.fields.add(MapEntry(key, '$value'));
      }
      final ref = request.firstFrame!;
      form.files.add(
        MapEntry(
          'input_reference',
          MultipartFile.fromBytes(
            ref.bytes,
            filename: ref.fileName,
            contentType: DioMediaType.parse(ref.mimeType),
          ),
        ),
      );
      final response = await scope.guard(
        dio.postUri<ResponseBody>(
          endpoint,
          data: form,
          cancelToken: scope.cancelToken,
          options: Options(responseType: ResponseType.stream),
        ),
      );
      return readMediaJsonResponse(
        response,
        scope,
        actionLabel: '视频生成',
        maxBytes: 1024 * 1024,
      );
    }

    final payload = <String, Object?>{...request.parameters, 'model': modelId};
    switch (protocol) {
      case VideoGenerationProtocol.seedance:
        payload['content'] = <Map<String, Object?>>[
          {'type': 'text', 'text': request.prompt},
          if (request.firstFrame case final first?)
            {
              'type': 'image_url',
              'image_url': {'url': first.toDataUrl()},
              'role': 'first_frame',
            },
          if (request.lastFrame case final last?)
            {
              'type': 'image_url',
              'image_url': {'url': last.toDataUrl()},
              'role': 'last_frame',
            },
          for (final ref in request.referenceImages)
            {
              'type': 'image_url',
              'image_url': {'url': ref.toDataUrl()},
              'role': 'reference_image',
            },
        ];
      case VideoGenerationProtocol.openRouter:
        payload['prompt'] = request.prompt;
        if (request.firstFrame != null || request.lastFrame != null) {
          payload['frame_images'] = <Map<String, Object?>>[
            if (request.firstFrame case final first?)
              {
                'type': 'image_url',
                'image_url': {'url': first.toDataUrl()},
                'frame_type': 'first_frame',
              },
            if (request.lastFrame case final last?)
              {
                'type': 'image_url',
                'image_url': {'url': last.toDataUrl()},
                'frame_type': 'last_frame',
              },
          ];
        } else if (request.referenceImages.isNotEmpty) {
          payload['input_references'] = [
            for (final ref in request.referenceImages)
              {
                'type': 'image_url',
                'image_url': {'url': ref.toDataUrl()},
              },
          ];
        }
      case VideoGenerationProtocol.xaiVideo:
        payload['prompt'] = request.prompt;
        if (request.firstFrame case final first?) {
          payload['image'] = {'url': first.toDataUrl()};
        }
      case VideoGenerationProtocol.openaiSora:
        payload['prompt'] = request.prompt;
        // OpenAI Sora /v1/videos 某些版本接受字符串 seconds（如 "4" / "8"）。
        if (payload['seconds'] case final int sec) {
          payload['seconds'] = '$sec';
        }
      case VideoGenerationProtocol.compatible:
      case VideoGenerationProtocol.googleVeo:
      case VideoGenerationProtocol.dashScope:
        payload['prompt'] = request.prompt;
    }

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
    return readMediaJsonResponse(
      response,
      scope,
      actionLabel: '视频生成',
      maxBytes: 1024 * 1024,
    );
  }

  Future<VideoGenerationResult> _runGoogleVeo({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String? apiKey,
    required String modelId,
    required VideoGenerationRequest request,
    required File destination,
    required ResolvedProxyConfig proxy,
    required void Function(String)? onProgress,
    required Duration pollInterval,
    required void Function(String id) onJobId,
  }) async {
    final googleBase = resolveGoogleApiBaseUri(baseUri);
    Map<String, dynamic> operation;
    String opName;

    if (request.isResume) {
      opName = request.resumeTaskId!.trim();
      _validateJobId(opName);
      onJobId(opName);
      onProgress?.call('正在查询 Veo 视频任务状态');
      operation = await _getJson(
        dio,
        scope,
        googleBase.resolve(opName),
        actionLabel: '查询 Veo 任务',
      );
    } else {
      onProgress?.call('正在提交 Veo 视频任务');
      final encodedModel = Uri.encodeComponent(modelId);
      final submitUri = googleBase.resolve(
        'models/$encodedModel:predictLongRunning',
      );
      final instance = <String, Object?>{'prompt': request.prompt};
      if (request.firstFrame case final first?) {
        instance['image'] = {
          'mimeType': first.mimeType,
          'bytesBase64Encoded': base64Encode(first.bytes),
        };
      }
      if (request.lastFrame case final last?) {
        instance['lastFrame'] = {
          'mimeType': last.mimeType,
          'bytesBase64Encoded': base64Encode(last.bytes),
        };
      }
      final params = <String, Object?>{};
      for (final MapEntry(:key, :value) in request.parameters.entries) {
        if (value == null) continue;
        final mappedKey = switch (key) {
          'aspect_ratio' => 'aspectRatio',
          'duration' || 'seconds' => 'durationSeconds',
          'generate_audio' => 'generateAudio',
          'negative_prompt' => 'negativePrompt',
          _ => key,
        };
        params[mappedKey] = value;
      }
      final response = await scope.guard(
        dio.postUri<ResponseBody>(
          submitUri,
          data: {
            'instances': [instance],
            if (params.isNotEmpty) 'parameters': params,
          },
          cancelToken: scope.cancelToken,
          options: Options(
            contentType: Headers.jsonContentType,
            responseType: ResponseType.stream,
          ),
        ),
      );
      operation = await readMediaJsonResponse(
        response,
        scope,
        actionLabel: 'Google Veo 视频生成',
        maxBytes: 1024 * 1024,
      );
      final rawName = operation['name'];
      if (rawName is! String || rawName.isEmpty) {
        throw const OperationFailure('Google Veo 未返回任务操作名称');
      }
      opName = rawName;
      onJobId(opName);
    }

    final pollUri = googleBase.resolve(opName);
    while (operation['done'] != true) {
      onProgress?.call('Veo 视频生成中');
      await scope.guard(Future<void>.delayed(pollInterval));
      try {
        operation = await _getJson(
          dio,
          scope,
          pollUri,
          actionLabel: '查询 Veo 任务',
        );
      } on RateLimitFailure {
        onProgress?.call('Veo 服务限流，稍后自动重试查询');
      } on ServerFailure {
        onProgress?.call('Veo 服务繁忙，等待恢复查询');
      }
    }

    if (operation['error'] != null) {
      final detail = extractErrorMessageFromObject(operation['error']);
      throw MediaApiFailure(
        detail != null ? 'Veo 视频生成失败：$detail' : 'Veo 视频生成失败（$opName）',
        providerMessage: detail,
        taskId: opName,
      );
    }

    final resp = operation['response'] as Map<String, dynamic>?;
    final genResp = resp?['generateVideoResponse'] as Map<String, dynamic>?;
    final samples = genResp?['generatedSamples'] as List?;
    final firstSample =
        samples != null && samples.isNotEmpty && samples.first is Map
        ? samples.first as Map
        : null;
    final videoObj = firstSample?['video'] as Map?;
    final videoUri = videoObj?['uri'] as String?;
    final b64 = videoObj?['bytesBase64Encoded'] as String?;

    onProgress?.call('正在下载视频');
    if (videoUri != null && videoUri.isNotEmpty) {
      await downloadMediaToFile(
        url: videoUri,
        destination: destination,
        scope: scope,
        proxy: proxy,
        maxBytes: _maxVideoBytes,
        authOrigin: googleBase,
        authHeaders: {
          if (apiKey != null && apiKey.isNotEmpty) 'x-goog-api-key': apiKey,
        },
      );
    } else if (b64 != null && b64.isNotEmpty) {
      await destination.writeAsBytes(base64Decode(b64), flush: true);
    } else {
      final filtered = genResp?['raiMediaFilteredReasons'];
      final reason = filtered is List && filtered.isNotEmpty
          ? filtered.join('；')
          : null;
      throw MediaApiFailure(
        reason != null ? 'Veo 未返回视频：$reason' : 'Veo 未返回视频下载地址（$opName）',
        providerMessage: reason,
        taskId: opName,
      );
    }
    await verifyVideoFileHeader(destination);
    scope.check();
    return VideoGenerationResult(taskId: opName);
  }

  Future<VideoGenerationResult> _runDashScope({
    required Dio dio,
    required WebRequestScope scope,
    required Uri baseUri,
    required String modelId,
    required VideoGenerationRequest request,
    required File destination,
    required ResolvedProxyConfig proxy,
    required void Function(String)? onProgress,
    required Duration pollInterval,
    required void Function(String id) onJobId,
  }) async {
    final dashBase = resolveDashScopeApiBaseUri(baseUri);
    Map<String, dynamic> json;
    String taskId;

    if (request.isResume) {
      taskId = request.resumeTaskId!.trim();
      _validateJobId(taskId);
      onJobId(taskId);
      onProgress?.call('正在查询通义万相视频任务');
      json = await _getJson(
        dio,
        scope,
        dashBase.resolve('tasks/${Uri.encodeComponent(taskId)}'),
        actionLabel: '查询通义万相任务',
      );
    } else {
      onProgress?.call('正在提交通义万相视频任务');
      final endpoint = dashBase.resolve(
        'services/aigc/video-generation/video-synthesis',
      );
      final input = <String, Object?>{'prompt': request.prompt};
      final params = Map<String, Object?>.of(request.parameters);
      if (params.remove('negative_prompt') case final String neg
          when neg.isNotEmpty) {
        input['negative_prompt'] = neg;
      }
      if (request.firstFrame != null && request.lastFrame != null) {
        input['first_frame_url'] = request.firstFrame!.toDataUrl();
        input['last_frame_url'] = request.lastFrame!.toDataUrl();
      } else if (request.firstFrame case final first?) {
        final key = modelId.toLowerCase().contains('kf2v')
            ? 'first_frame_url'
            : 'img_url';
        input[key] = first.toDataUrl();
      }
      final response = await scope.guard(
        dio.postUri<ResponseBody>(
          endpoint,
          data: {
            'model': modelId,
            'input': input,
            if (params.isNotEmpty) 'parameters': params,
          },
          cancelToken: scope.cancelToken,
          options: Options(
            contentType: Headers.jsonContentType,
            responseType: ResponseType.stream,
            headers: const {'X-DashScope-Async': 'enable'},
          ),
        ),
      );
      json = await readMediaJsonResponse(
        response,
        scope,
        actionLabel: '通义万相视频生成',
        maxBytes: 1024 * 1024,
      );
      final output = json['output'] as Map<String, dynamic>?;
      final rawId = output?['task_id'];
      if (rawId is! String || rawId.isEmpty) {
        throw const OperationFailure('阿里云百炼未返回有效的任务编号');
      }
      taskId = rawId;
      onJobId(taskId);
    }

    final pollUri = dashBase.resolve('tasks/${Uri.encodeComponent(taskId)}');
    var output = json['output'] as Map<String, dynamic>?;
    var status = (output?['task_status'] as String? ?? 'PENDING').toUpperCase();
    while (const {'PENDING', 'RUNNING', 'SUSPENDED'}.contains(status)) {
      onProgress?.call(status == 'PENDING' ? '视频排队中' : '视频生成中');
      await scope.guard(Future<void>.delayed(pollInterval));
      try {
        json = await _getJson(dio, scope, pollUri, actionLabel: '查询通义万相任务');
        output = json['output'] as Map<String, dynamic>?;
        status = (output?['task_status'] as String? ?? '').toUpperCase();
      } on RateLimitFailure {
        onProgress?.call('视频服务限流，稍后自动重试查询');
      } on ServerFailure {
        onProgress?.call('视频服务繁忙，等待恢复查询');
      }
    }

    if (status == 'CANCELED' || status == 'CANCELLED') {
      throw const CancelledFailure('服务商取消了视频任务');
    }
    if (status != 'SUCCEEDED') {
      final detail = extractErrorMessageFromObject(output ?? json);
      throw MediaApiFailure(
        detail != null ? '通义万相视频生成失败（$taskId）：$detail' : '通义万相视频生成失败（$taskId）',
        providerMessage: detail,
        taskId: taskId,
      );
    }

    final videoUrl = output?['video_url'] as String?;
    if (videoUrl == null || videoUrl.isEmpty) {
      throw MediaApiFailure('通义万相未返回视频下载地址（$taskId）', taskId: taskId);
    }
    onProgress?.call('正在下载视频');
    await downloadMediaToFile(
      url: videoUrl,
      destination: destination,
      scope: scope,
      proxy: proxy,
      maxBytes: _maxVideoBytes,
    );
    await verifyVideoFileHeader(destination);
    scope.check();
    final usage = json['usage'] as Map?;
    return VideoGenerationResult(
      taskId: taskId,
      remoteDurationSeconds: (usage?['video_duration'] as num?)?.toDouble(),
    );
  }

  Future<Map<String, dynamic>> _getJson(
    Dio dio,
    WebRequestScope scope,
    Uri uri, {
    required String actionLabel,
  }) async {
    final response = await scope.guard(
      dio.getUri<ResponseBody>(
        uri,
        cancelToken: scope.cancelToken,
        options: Options(responseType: ResponseType.stream),
      ),
    );
    return readMediaJsonResponse(
      response,
      scope,
      actionLabel: actionLabel,
      maxBytes: 1024 * 1024,
    );
  }

  Future<void> _bestEffortRemoteCancel(
    Uri cancelUri,
    String? apiKey,
    Map<String, String> customHeaders,
    ResolvedProxyConfig proxy,
  ) async {
    final dio = createMediaDio(
      apiKey: apiKey,
      customHeaders: customHeaders,
      proxy: proxy,
      connectTimeout: const Duration(seconds: 5),
      receiveTimeout: const Duration(seconds: 5),
    );
    try {
      await dio.deleteUri<void>(cancelUri);
    } on Object {
      // 取消远端任务属于尽力而为清理，忽略网络异常。
    } finally {
      dio.close(force: true);
    }
  }

  static void _validateJobId(String id) {
    if (!_jobIdPattern.hasMatch(id) || id.contains('..')) {
      throw const OperationFailure('视频任务编号格式无效');
    }
  }

  static Uri _appendSegment(Uri base, String segment) => base.replace(
    pathSegments: [
      ...base.pathSegments.where((s) => s.isNotEmpty),
      ...segment.split('/').where((s) => s.isNotEmpty),
    ],
  );

  static String _normalizeStatus(Object? raw) =>
      (raw is String ? raw.trim().toLowerCase() : 'pending');

  static bool _isPendingStatus(String status) => const {
    'pending',
    'queued',
    'submitted',
    'running',
    'in_progress',
    'processing',
  }.contains(status);

  static bool _isSucceededStatus(String status) =>
      const {'completed', 'succeeded', 'success', 'done'}.contains(status);

  static String _extractDownloadUrl(
    Map<String, dynamic> job, {
    required VideoGenerationProtocol protocol,
    required Uri statusBase,
    required String id,
  }) {
    // 1. Seedance: content.video_url
    final content = job['content'];
    if (content is Map && content['video_url'] is String) {
      final url = (content['video_url'] as String).trim();
      if (url.isNotEmpty) return url;
    }
    // 2. OpenRouter: unsigned_urls / urls
    for (final listKey in const ['unsigned_urls', 'urls']) {
      final list = job[listKey];
      if (list is List && list.isNotEmpty && list.first is String) {
        final url = (list.first as String).trim();
        if (url.isNotEmpty) return url;
      }
    }
    // 3. xAI / Compatible: data.url / video.url / video_url / url
    for (final nestedKey in const ['data', 'video', 'output']) {
      final nested = job[nestedKey];
      if (nested is Map) {
        for (final key in const ['video_url', 'url']) {
          if (nested[key] case final String u when u.trim().isNotEmpty) {
            return u.trim();
          }
        }
      }
    }
    for (final key in const ['video_url', 'url']) {
      if (job[key] case final String u when u.trim().isNotEmpty) {
        return u.trim();
      }
    }
    if (protocol == VideoGenerationProtocol.seedance) {
      throw MediaApiFailure('视频服务未返回下载地址（$id）', taskId: id);
    }
    return _appendSegment(_appendSegment(statusBase, id), 'content').toString();
  }

  static double? _extractRemoteDuration(Map<String, dynamic> job) {
    final direct = job['duration'] ?? job['seconds'];
    if (direct is num && direct > 0) return direct.toDouble();
    if (direct is String) return double.tryParse(direct);
    final data = job['data'];
    if (data is Map && data['duration'] is num) {
      return (data['duration'] as num).toDouble();
    }
    return null;
  }

  static String? _extractRemoteResolution(Map<String, dynamic> job) {
    if (job['resolution'] case final String r when r.isNotEmpty) return r;
    if (job['size'] case final String s when s.isNotEmpty) return s;
    final data = job['data'];
    if (data is Map && data['resolution'] is String) {
      return data['resolution'] as String;
    }
    return null;
  }
}
