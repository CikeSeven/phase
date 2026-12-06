// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'app_router.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 应用路由表。页面转场与预测性返回统一由主题提供，设置页保持底层页面静止。
///
/// 每条路由必须显式给出 pageBuilder：go_router 18 靠检测 material_ui 包的
/// MaterialApp 决定页面类型，而本应用用的是 Flutter SDK 内置的 MaterialApp，
/// 检测失败会让所有路由退化为无动画的 NoTransitionPage（且失去预测性返回）。

@ProviderFor(appRouter)
final appRouterProvider = AppRouterProvider._();

/// 应用路由表。页面转场与预测性返回统一由主题提供，设置页保持底层页面静止。
///
/// 每条路由必须显式给出 pageBuilder：go_router 18 靠检测 material_ui 包的
/// MaterialApp 决定页面类型，而本应用用的是 Flutter SDK 内置的 MaterialApp，
/// 检测失败会让所有路由退化为无动画的 NoTransitionPage（且失去预测性返回）。

final class AppRouterProvider
    extends $FunctionalProvider<GoRouter, GoRouter, GoRouter>
    with $Provider<GoRouter> {
  /// 应用路由表。页面转场与预测性返回统一由主题提供，设置页保持底层页面静止。
  ///
  /// 每条路由必须显式给出 pageBuilder：go_router 18 靠检测 material_ui 包的
  /// MaterialApp 决定页面类型，而本应用用的是 Flutter SDK 内置的 MaterialApp，
  /// 检测失败会让所有路由退化为无动画的 NoTransitionPage（且失去预测性返回）。
  AppRouterProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'appRouterProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$appRouterHash();

  @$internal
  @override
  $ProviderElement<GoRouter> $createElement($ProviderPointer pointer) =>
      $ProviderElement(pointer);

  @override
  GoRouter create(Ref ref) {
    return appRouter(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(GoRouter value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<GoRouter>(value),
    );
  }
}

String _$appRouterHash() => r'cb140bbb1cfd0941e30c18f39b0d9dcb968b9d90';
