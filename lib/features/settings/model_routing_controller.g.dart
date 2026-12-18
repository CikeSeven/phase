// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'model_routing_controller.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 按任务用途的模型路由状态（摘要与标题、子代理、记忆整理、记忆向量及默认轮次上限）。

@ProviderFor(ModelRoutingController)
final modelRoutingControllerProvider = ModelRoutingControllerProvider._();

/// 按任务用途的模型路由状态（摘要与标题、子代理、记忆整理、记忆向量及默认轮次上限）。
final class ModelRoutingControllerProvider
    extends $NotifierProvider<ModelRoutingController, ModelRoutingConfig> {
  /// 按任务用途的模型路由状态（摘要与标题、子代理、记忆整理、记忆向量及默认轮次上限）。
  ModelRoutingControllerProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'modelRoutingControllerProvider',
        isAutoDispose: false,
        dependencies: <ProviderOrFamily>[
          settingsStorageProvider,
          memoryEmbeddingServiceProvider,
        ],
        $allTransitiveDependencies: <ProviderOrFamily>{
          ModelRoutingControllerProvider.$allTransitiveDependencies0,
          ModelRoutingControllerProvider.$allTransitiveDependencies1,
          ModelRoutingControllerProvider.$allTransitiveDependencies2,
          ModelRoutingControllerProvider.$allTransitiveDependencies3,
          ModelRoutingControllerProvider.$allTransitiveDependencies4,
        },
      );

  static final $allTransitiveDependencies0 = settingsStorageProvider;
  static final $allTransitiveDependencies1 =
      SettingsStorageProvider.$allTransitiveDependencies0;
  static final $allTransitiveDependencies2 = memoryEmbeddingServiceProvider;
  static final $allTransitiveDependencies3 =
      MemoryEmbeddingServiceProvider.$allTransitiveDependencies2;
  static final $allTransitiveDependencies4 =
      MemoryEmbeddingServiceProvider.$allTransitiveDependencies3;

  @override
  String debugGetCreateSourceHash() => _$modelRoutingControllerHash();

  @$internal
  @override
  ModelRoutingController create() => ModelRoutingController();

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ModelRoutingConfig value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ModelRoutingConfig>(value),
    );
  }
}

String _$modelRoutingControllerHash() =>
    r'cb2127f29d264442c2fd4cebf641d6f8d02414d7';

/// 按任务用途的模型路由状态（摘要与标题、子代理、记忆整理、记忆向量及默认轮次上限）。

abstract class _$ModelRoutingController extends $Notifier<ModelRoutingConfig> {
  ModelRoutingConfig build();
  @$mustCallSuper
  @override
  WhenComplete runBuild() {
    final ref = this.ref as $Ref<ModelRoutingConfig, ModelRoutingConfig>;
    final element =
        ref.element
            as $ClassProviderElement<
              AnyNotifier<ModelRoutingConfig, ModelRoutingConfig>,
              ModelRoutingConfig,
              Object?,
              Object?
            >;
    return element.handleCreate(ref, build);
  }
}
