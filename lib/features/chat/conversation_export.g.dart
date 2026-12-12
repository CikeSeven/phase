// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'conversation_export.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 非 Android 平台的默认导出目录：优先系统下载目录，不可用时回退到应用文档目录下的 `exports/`。

@ProviderFor(exportDirectory)
final exportDirectoryProvider = ExportDirectoryProvider._();

/// 非 Android 平台的默认导出目录：优先系统下载目录，不可用时回退到应用文档目录下的 `exports/`。

final class ExportDirectoryProvider
    extends
        $FunctionalProvider<
          AsyncValue<Directory>,
          Directory,
          FutureOr<Directory>
        >
    with $FutureModifier<Directory>, $FutureProvider<Directory> {
  /// 非 Android 平台的默认导出目录：优先系统下载目录，不可用时回退到应用文档目录下的 `exports/`。
  ExportDirectoryProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'exportDirectoryProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$exportDirectoryHash();

  @$internal
  @override
  $FutureProviderElement<Directory> $createElement($ProviderPointer pointer) =>
      $FutureProviderElement(pointer);

  @override
  FutureOr<Directory> create(Ref ref) {
    return exportDirectory(ref);
  }
}

String _$exportDirectoryHash() => r'0fc7e76f06a90df7bd89671b6eb2dedd7f02fbad';

/// 会话导出器：Android 写入系统公共下载文件夹（`Download`），其他平台写入下载目录。

@ProviderFor(conversationExporter)
final conversationExporterProvider = ConversationExporterProvider._();

/// 会话导出器：Android 写入系统公共下载文件夹（`Download`），其他平台写入下载目录。

final class ConversationExporterProvider
    extends
        $FunctionalProvider<
          AsyncValue<ConversationExporter>,
          ConversationExporter,
          FutureOr<ConversationExporter>
        >
    with
        $FutureModifier<ConversationExporter>,
        $FutureProvider<ConversationExporter> {
  /// 会话导出器：Android 写入系统公共下载文件夹（`Download`），其他平台写入下载目录。
  ConversationExporterProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'conversationExporterProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$conversationExporterHash();

  @$internal
  @override
  $FutureProviderElement<ConversationExporter> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<ConversationExporter> create(Ref ref) {
    return conversationExporter(ref);
  }
}

String _$conversationExporterHash() =>
    r'fb1d16ffb08bc2545cd22aa93556c3cde3d0ef53';
