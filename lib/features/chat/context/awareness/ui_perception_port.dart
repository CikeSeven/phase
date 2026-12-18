import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'ui_perception_port.g.dart';

/// 面向 #43 生成式 UI 的可感知字段快照契约（单向端口，避免功能模块间循环依赖）。
///
/// 职责边界：
/// - 输入：当前会话 ID 与当轮查询文本；
/// - 输出：当前会话中可被模型感知的生成式 UI 状态字段快照列表；
/// - 副作用：无。
class UiPerceptionSnapshotField {
  const UiPerceptionSnapshotField({
    required this.id,
    required this.widgetType,
    required this.label,
    required this.summaryText,
    required this.version,
    this.relevance = 0.72,
    this.updatedAt,
  });

  final String id;
  final String widgetType;
  final String label;
  final String summaryText;
  final String version;
  final double relevance;
  final DateTime? updatedAt;
}

/// 生成式 UI 状态感知提供者抽象端口；#43 可直接通过 Riverpod override 接入实现。
abstract interface class UiPerceptionContextProvider {
  Future<List<UiPerceptionSnapshotField>> snapshotFor({
    required String conversationId,
    required String query,
  });
}

/// 默认空实现（未启用或当前会话无生成式 UI 组件时零开销返回空列表）。
class EmptyUiPerceptionContextProvider implements UiPerceptionContextProvider {
  const EmptyUiPerceptionContextProvider();

  @override
  Future<List<UiPerceptionSnapshotField>> snapshotFor({
    required String conversationId,
    required String query,
  }) async => const [];
}

@Riverpod(keepAlive: true)
UiPerceptionContextProvider uiPerceptionContextProvider(Ref ref) =>
    const EmptyUiPerceptionContextProvider();
