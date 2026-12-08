// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'side_ask_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 侧问流式会话控制器：按 `threadId` 独立调度请求、取消与持久化，
/// 绝不打断主对话流，也不向主线 `messages` 表写入任何记录。
///
/// 职责边界：
/// - 输入：所属 `conversationId`、用户输入、当前模型选择与可选的既有 `threadId`；
/// - 输出：每个流式运行中侧问的实时 [SideAskLiveStream] 状态；
/// - 副作用：读写 [SideAskRepository]、只读提取主对话节选、调用 `AiProvider.streamChat`。

@ProviderFor(SideAskController)
final sideAskControllerProvider = SideAskControllerProvider._();

/// 侧问流式会话控制器：按 `threadId` 独立调度请求、取消与持久化，
/// 绝不打断主对话流，也不向主线 `messages` 表写入任何记录。
///
/// 职责边界：
/// - 输入：所属 `conversationId`、用户输入、当前模型选择与可选的既有 `threadId`；
/// - 输出：每个流式运行中侧问的实时 [SideAskLiveStream] 状态；
/// - 副作用：读写 [SideAskRepository]、只读提取主对话节选、调用 `AiProvider.streamChat`。
final class SideAskControllerProvider
    extends
        $NotifierProvider<SideAskController, Map<String, SideAskLiveStream>> {
  /// 侧问流式会话控制器：按 `threadId` 独立调度请求、取消与持久化，
  /// 绝不打断主对话流，也不向主线 `messages` 表写入任何记录。
  ///
  /// 职责边界：
  /// - 输入：所属 `conversationId`、用户输入、当前模型选择与可选的既有 `threadId`；
  /// - 输出：每个流式运行中侧问的实时 [SideAskLiveStream] 状态；
  /// - 副作用：读写 [SideAskRepository]、只读提取主对话节选、调用 `AiProvider.streamChat`。
  SideAskControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'sideAskControllerProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$sideAskControllerHash();

  @$internal
  @override
  SideAskController create() => SideAskController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(Map<String, SideAskLiveStream> value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<Map<String, SideAskLiveStream>>(
        value,
      ),
    );
  }
}

String _$sideAskControllerHash() => r'15c4a1bab41fac976889ccd3797a401b2f1ef6b8';

/// 侧问流式会话控制器：按 `threadId` 独立调度请求、取消与持久化，
/// 绝不打断主对话流，也不向主线 `messages` 表写入任何记录。
///
/// 职责边界：
/// - 输入：所属 `conversationId`、用户输入、当前模型选择与可选的既有 `threadId`；
/// - 输出：每个流式运行中侧问的实时 [SideAskLiveStream] 状态；
/// - 副作用：读写 [SideAskRepository]、只读提取主对话节选、调用 `AiProvider.streamChat`。

abstract class _$SideAskController
    extends $Notifier<Map<String, SideAskLiveStream>> {
  Map<String, SideAskLiveStream> build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref =
        this.ref
            as $Ref<
              Map<String, SideAskLiveStream>,
              Map<String, SideAskLiveStream>
            >;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<
                Map<String, SideAskLiveStream>,
                Map<String, SideAskLiveStream>
              >,
              Map<String, SideAskLiveStream>,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
