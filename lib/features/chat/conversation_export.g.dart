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

/// 文本文件导出落盘存储：Android 写入系统公共下载文件夹（`Download`），其他平台写入下载目录。

@ProviderFor(conversationExportStorage)
final conversationExportStorageProvider = ConversationExportStorageProvider._();

/// 文本文件导出落盘存储：Android 写入系统公共下载文件夹（`Download`），其他平台写入下载目录。

final class ConversationExportStorageProvider
    extends
        $FunctionalProvider<
          AsyncValue<ConversationExportStorage>,
          ConversationExportStorage,
          FutureOr<ConversationExportStorage>
        >
    with
        $FutureModifier<ConversationExportStorage>,
        $FutureProvider<ConversationExportStorage> {
  /// 文本文件导出落盘存储：Android 写入系统公共下载文件夹（`Download`），其他平台写入下载目录。
  ConversationExportStorageProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'conversationExportStorageProvider',
        isAutoDispose: false,
        dependencies: null,
        $allTransitiveDependencies: null,
      );

  @override
  String debugGetCreateSourceHash() => _$conversationExportStorageHash();

  @$internal
  @override
  $FutureProviderElement<ConversationExportStorage> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<ConversationExportStorage> create(Ref ref) {
    return conversationExportStorage(ref);
  }
}

String _$conversationExportStorageHash() =>
    r'4944d01f895e39ce9bc4a656483cca04802a8e3c';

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
    r'd2661f1dee1135d1822ac4a992a3558d330ae2c9';
