import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import '../../../core/error/failure.dart';
import '../../../core/utils/logger.dart';
import '../../../data/models/tool_call_record.dart';
import '../../../data/models/tool_policy.dart';
import '../tools/tool.dart';
import 'channel_driver.dart';
import 'execution_api.g.dart';

/// Window screenshot + a bounded, serial gesture batch in the application-operations category.
class VisualTool extends Tool {
  const VisualTool(this.action, this.driver);
  final ExecutionAction action;
  final ChannelDriver Function() driver;
  bool get _capture => action == ExecutionAction.captureScreen;

  @override
  String get name => _capture ? 'capture_screen' : 'perform_gestures';
  @override
  ExecutionChannel get channel => ExecutionChannel.accessibility;
  @override
  String get policyKey => applicationOperationsPolicyKey;
  @override
  ToolPolicy get defaultPolicy => ToolPolicy.ask;
  @override
  Set<String> get requiredCapabilities => {
    'applications',
    'accessibility',
    if (_capture) 'vision',
  };
  @override
  String get description => _capture
      ? '读取当前前台页面截图，返回图片及 packageName、screenshotId、imageWidth/imageHeight、screenBounds、rotation。'
            '坐标以左上角为 (0,0)，单位为图片像素。历史截图仅保留近期若干轮，较早截图会在后续轮次省略。'
      : '对当前前台应用串行执行手势动作组合，返回每步执行结果及操作后的最新前台截图。'
            '历史截图仅保留近期若干轮，跨多屏汇总信息时可边浏览边记录要点。';

  @override
  Map<String, dynamic> get inputSchema => {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      if (!_capture) ...{
        'packageName': {'type': 'string', 'description': '当前前台的目标应用包名'},
        'description': toolDescriptionSchemaProperty,
        'coordinateSpace': {
          'type': 'string',
          'enum': ['screen_pixels', 'image_pixels'],
          'description': '默认 screen_pixels（设备屏幕像素）；image_pixels 按 imageWidth/imageHeight 换算到当前应用窗口',
        },
        'imageWidth': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 16384,
          'description': '仅 image_pixels 必填，参照图片宽度',
        },
        'imageHeight': {
          'type': 'integer',
          'minimum': 1,
          'maximum': 16384,
          'description': '仅 image_pixels 必填，参照图片高度',
        },
        'actions': {
          'type': 'array',
          'description': '按顺序执行 1–10 步，总时长至多 15000ms；每步只填写对应类型声明的字段。',
          'minItems': 1,
          'maxItems': 10,
          'items': {
            'anyOf': [
              for (final type in [
                'tap',
                'double_tap',
                'long_press',
                'swipe',
                'wait',
              ])
                _gestureSchema(type),
            ],
          },
        },
      },
    },
    'required': [
      if (!_capture) ...['packageName', 'actions'],
    ],
  };

  @override
  String describeAction(Map<String, dynamic> arguments) => _capture
      ? '读取手机当前前台页面的截图并发送给所选模型'
      : '在 ${arguments['packageName']} 执行 ${(arguments['actions'] as List?)?.length ?? 0} 步手势（${arguments['coordinateSpace'] == 'image_pixels' ? '图片' : '屏幕'}像素坐标）';

  @override
  String? validateArguments(Map<String, dynamic> arguments) {
    if (_capture) return arguments.isEmpty ? null : '截图观察无参数，请直接读取当前页面';
    final space = arguments['coordinateSpace'] ?? 'screen_pixels';
    if (space == 'screen_pixels') {
      if (arguments.containsKey('imageWidth') ||
          arguments.containsKey('imageHeight')) {
        return '屏幕像素坐标不需要图片宽高';
      }
    } else if (space == 'image_pixels') {
      for (final key in ['imageWidth', 'imageHeight']) {
        final value = arguments[key];
        if (value is! int || value < 1 || value > 16384) {
          return '图片像素坐标需提供 1–16384 的整数宽高';
        }
      }
    } else {
      return '坐标空间必须是 screen_pixels 或 image_pixels';
    }
    return validateGestureActions(arguments['actions']);
  }

  @override
  Future<ToolOutcome> execute(
    Map<String, dynamic> arguments,
    ToolContext context,
    RunCancellation cancellation, {
    ToolProgress? onProgress,
  }) async {
    final validation = validateArguments(arguments);
    if (validation != null) {
      return ToolOutcome.failure(validation, errorCode: 'invalidArguments');
    }
    final result = await driver().execute(
      ExecutionRequest(
        runId: context.runId,
        toolCallId: context.toolCallId,
        action: action,
        arguments: stripToolDescription(arguments),
        target: _capture
            ? ExecutionTarget()
            : ExecutionTarget(packageName: arguments['packageName'] as String?),
        timeoutMs: _capture ? 20000 : 30000,
      ),
      cancellation,
      onProgress: (event) => onProgress?.call(event.payload),
    );
    return visualResultOutcome(
      result,
      context,
      cancellation,
      captureRequired: _capture,
    );
  }
}

/// Both device backends use the same bounded image validation (JPEG/PNG) and attachment lifecycle.
Future<ToolOutcome> visualResultOutcome(
  ExecutionResult result,
  ToolContext context,
  RunCancellation cancellation, {
  required bool captureRequired,
}) async {
  final details = Map<String, Object?>.from(result.result);
  final ids = <String>[];
  try {
    if (result.status == ExecutionStatus.succeeded &&
        !cancellation.isCancelled &&
        (captureRequired ||
            result.artifacts.isNotEmpty ||
            details.containsKey('screenshot'))) {
      if (result.artifacts.length != 1 || details['screenshot'] is! Map) {
        return _observationFailure(
          captureRequired,
          details,
          '截图数据未完整返回，请重新观察',
          'screenshotMissing',
        );
      }
      final artifact = result.artifacts.single;
      final path = artifact.localPath;
      if (path == null ||
          artifact.size <= 0 ||
          artifact.size > 4 * 1024 * 1024) {
        throw const OperationFailure('截图文件缺失或超出大小限制');
      }
      final file = File(path);
      if (await file.length() != artifact.size) {
        throw const OperationFailure('截图文件大小不匹配');
      }
      final bytes = await file.readAsBytes();
      final metadata = details['screenshot'] as Map;
      final image = _matchScreenshotImage(bytes, metadata);
      if (image == null) {
        throw const OperationFailure('截图图像与返回尺寸不一致');
      }
      cancellation.throwIfCancelled();
      final saved = await context.storage.registerBytes(
        conversationId: context.conversationId,
        name: 'screen-${context.toolCallId}.${image.extension}',
        mimeType: image.mimeType,
        bytes: bytes,
      );
      ids.add(saved.id);
    }
    final reason = details['reason'];
    if (reason is String && reason.isNotEmpty) {
      details['reason'] = visualReason(reason);
    } else if (result.status == ExecutionStatus.failed &&
        !cancellation.isCancelled) {
      final errorCode = result.error;
      details['reason'] = errorCode == null
          ? '未能完成视觉操作，请重试'
          : switch (errorCode) {
              ChannelError.timeout => visualReason('timeout'),
              ChannelError.permissionRequired => ExecutionFailure(
                ExecutionFailureCode.permissionRequired,
              ).userMessage,
              ChannelError.targetChanged => visualReason('targetChanged'),
              ChannelError.invalidArguments => visualReason('invalidArguments'),
              ChannelError.unavailable => ExecutionFailure(
                ExecutionFailureCode.unavailable,
              ).userMessage,
              ChannelError.cancelled => visualReason('cancelled'),
              ChannelError.executionFailed => ExecutionFailure(
                ExecutionFailureCode.executionFailed,
              ).userMessage,
            };
    }
    final observationError = details['observationError'];
    if (observationError is String) {
      details['observationError'] = visualReason(observationError);
    }
    return ToolOutcome(
      ok:
          result.status == ExecutionStatus.succeeded &&
          !cancellation.isCancelled,
      cancelled:
          result.status == ExecutionStatus.cancelled ||
          cancellation.isCancelled,
      content: jsonEncode(details),
      artifacts: ids,
      errorCode: result.error?.name,
    );
  } on ToolCancelled {
    return ToolOutcome.cancelled(jsonEncode({...details, 'reason': '任务已停止'}));
  } on FileSystemException {
    return _observationFailure(
      captureRequired,
      details,
      '无法读取截图文件',
      'screenshotReadFailed',
    );
  } on OperationFailure catch (error) {
    return _observationFailure(
      captureRequired,
      details,
      error.userMessage,
      'screenshotReadFailed',
    );
  } finally {
    for (final artifact in result.artifacts) {
      final path = artifact.localPath;
      if (path == null) continue;
      try {
        await File(path).delete();
      } on FileSystemException {
        AppLogger.warning('截图临时文件清理失败');
      }
    }
  }
}

ToolOutcome _observationFailure(
  bool captureRequired,
  Map<String, Object?> details,
  String message,
  String code,
) {
  final observation = {...details}..remove('screenshot');
  return captureRequired
      ? ToolOutcome.failure(
          jsonEncode({...observation, 'reason': message}),
          errorCode: code,
        )
      : ToolOutcome.success(
          jsonEncode({...observation, 'observationError': message}),
        );
}

Map<String, dynamic> _gestureSchema(String type) {
  final timed = const {'long_press', 'swipe', 'wait'}.contains(type);
  final coordinates = [
    if (type != 'wait') ...['x', 'y'],
    if (type == 'swipe') ...['endX', 'endY'],
  ];
  return {
    'type': 'object',
    'additionalProperties': false,
    'properties': {
      'type': {
        'type': 'string',
        'enum': [type],
      },
      for (final coordinate in coordinates)
        coordinate: {'type': 'number', 'minimum': 0},
      if (timed)
        'durationMs': {
          'type': 'integer',
          'minimum': type == 'long_press' ? 500 : 1,
          'maximum': 2000,
          'description': type == 'long_press' ? '长按毫秒数，默认 700' : '持续毫秒数，默认 400',
        },
    },
    'required': ['type', ...coordinates],
  };
}

typedef _ScreenshotImageInfo = ({
  String mimeType,
  String extension,
  int width,
  int height,
});

_ScreenshotImageInfo? _matchScreenshotImage(Uint8List bytes, Map metadata) {
  final info = _inspectScreenshotImage(bytes);
  if (info == null) return null;
  final matches =
      info.width > 0 &&
      info.height > 0 &&
      info.width <= 1568 &&
      info.height <= 1568 &&
      info.width == metadata['imageWidth'] &&
      info.height == metadata['imageHeight'] &&
      metadata['screenshotId'] is String &&
      metadata['coordinateSpace'] == 'image_pixels';
  return matches ? info : null;
}

/// 仅解析 PNG IHDR 或 JPEG SOF 帧头，避免为校验尺寸解码整张位图。
_ScreenshotImageInfo? _inspectScreenshotImage(Uint8List bytes) {
  const pngSignature = [137, 80, 78, 71, 13, 10, 26, 10];
  if (bytes.length >= 24) {
    var isPng = true;
    for (var i = 0; i < pngSignature.length; i++) {
      if (bytes[i] != pngSignature[i]) {
        isPng = false;
        break;
      }
    }
    if (isPng) {
      final header = ByteData.sublistView(bytes);
      return (
        mimeType: 'image/png',
        extension: 'png',
        width: header.getUint32(16),
        height: header.getUint32(20),
      );
    }
  }
  if (bytes.length >= 4 && bytes[0] == 0xFF && bytes[1] == 0xD8) {
    var offset = 2;
    while (offset < bytes.length) {
      if (bytes[offset] != 0xFF) return null;
      while (offset < bytes.length && bytes[offset] == 0xFF) {
        offset++;
      }
      if (offset >= bytes.length) return null;
      final marker = bytes[offset++];
      if (marker == 0xD9 || marker == 0xDA) return null;
      if (marker == 0x01 ||
          marker == 0xD8 ||
          (marker >= 0xD0 && marker <= 0xD7)) {
        continue;
      }
      if (offset + 2 > bytes.length) return null;
      final segmentLength = (bytes[offset] << 8) | bytes[offset + 1];
      if (segmentLength < 2 || offset + segmentLength > bytes.length) {
        return null;
      }
      final isSof =
          marker >= 0xC0 &&
          marker <= 0xCF &&
          marker != 0xC4 &&
          marker != 0xC8 &&
          marker != 0xCC;
      if (isSof) {
        if (segmentLength < 7) return null;
        final height = (bytes[offset + 3] << 8) | bytes[offset + 4];
        final width = (bytes[offset + 5] << 8) | bytes[offset + 6];
        return (
          mimeType: 'image/jpeg',
          extension: 'jpg',
          width: width,
          height: height,
        );
      }
      offset += segmentLength;
    }
  }
  return null;
}

String visualReason(String reason) => switch (reason) {
  'requiresAndroid14' => '窗口截图需要 Android 14 或更高版本；可以使用控件树操作',
  'screenshotPermissionRequired' => '无障碍服务尚未具备截图能力，请在系统设置中重新启用相月无障碍服务',
  'secureWindow' => '目标窗口禁止截图',
  'targetChanged' => '前台应用、窗口或尺寸已变化',
  'applicationUnavailable' => '目标应用不存在或已不可用',
  'manualIntervention' => '界面包含密码、验证码或支付操作，请手动处理',
  'locked' => '设备已锁定',
  'gestureRejected' => '系统未完成本步手势，后续步骤未执行',
  'screenshotGeometryMismatch' => '截图尺寸与窗口不一致，无法可靠映射坐标',
  'screenshotTooLarge' => '截图超过 4MB，未发送图片',
  'screenshotFailed' => '未能取得窗口截图，请重新观察',
  'screenshotStorage' => '无法创建或读取截图临时文件',
  'uiAutomationOccupied' => '系统界面树服务已被其他自动化应用占用；可改用截图与手势、虚拟屏，或在「执行与权限」中开启无障碍服务',
  'uiAutomationUnavailable' => '无法连接系统界面观察服务，请检查是否有其他自动化工具占用',
  'deviceUnavailable' => '特权执行服务暂不可用，请检查 Root / Shizuku 服务与授权状态',
  'systemOperationDenied' => 'Android 系统拒绝了该操作',
  'permissionRequired' => '缺少所需执行权限，请在「执行与权限」中检查 Root、Shizuku 或无障碍状态',
  'launchDenied' => 'Android 系统拒绝启动目标应用',
  'unavailable' => '当前没有可观察的目标窗口',
  'invalidArguments' => '手势参数或坐标无效，未继续执行',
  'cancelled' => '任务已停止',
  'timeout' => '手势组合或截图超时',
  _ => reason,
};

/// Validate the entire batch before confirmation or any platform dispatch.
String? validateGestureActions(Object? value) {
  if (value is! List || value.isEmpty || value.length > 10) {
    return '手势组合必须包含 1–10 步';
  }
  var total = 0;
  for (final (index, raw) in value.indexed) {
    if (raw is! Map) return '每步手势必须是对象';
    final type = raw['type'];
    if (!const {
      'tap',
      'double_tap',
      'long_press',
      'swipe',
      'wait',
    }.contains(type)) {
      return '不支持的手势类型';
    }
    final coordinates = {
      if (type != 'wait') ...['x', 'y'],
      if (type == 'swipe') ...['endX', 'endY'],
    };
    final timed = const {'long_press', 'swipe', 'wait'}.contains(type);
    final keys = {'type', ...coordinates, if (timed) 'durationMs'};
    if (raw.keys.any((key) => !keys.contains(key))) {
      return '第 ${index + 1} 步 $type 只接受 ${keys.join('、')}；请省略其余字段。';
    }
    for (final key in coordinates) {
      final number = raw[key];
      if (number is! num || !number.isFinite || number < 0) {
        return '手势坐标必须是非负有限数值';
      }
    }
    final duration = raw['durationMs'] ?? (type == 'long_press' ? 700 : 400);
    if (timed &&
        (duration is! int ||
            duration < (type == 'long_press' ? 500 : 1) ||
            duration > 2000)) {
      return '手势时长无效';
    }
    total += timed ? duration as int : (type == 'double_tap' ? 260 : 80);
  }
  return total > 15000 ? '组合总时长不能超过 15000ms' : null;
}
