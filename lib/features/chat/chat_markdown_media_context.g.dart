// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'chat_markdown_media_context.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// 读取当前会话的 Markdown 媒体宿主机路径上下文；工作区服务不可用时自动优雅降级。

@ProviderFor(conversationMediaContext)
final conversationMediaContextProvider = ConversationMediaContextFamily._();

/// 读取当前会话的 Markdown 媒体宿主机路径上下文；工作区服务不可用时自动优雅降级。

final class ConversationMediaContextProvider
    extends
        $FunctionalProvider<
          AsyncValue<ConversationMediaContext>,
          ConversationMediaContext,
          FutureOr<ConversationMediaContext>
        >
    with
        $FutureModifier<ConversationMediaContext>,
        $FutureProvider<ConversationMediaContext> {
  /// 读取当前会话的 Markdown 媒体宿主机路径上下文；工作区服务不可用时自动优雅降级。
  ConversationMediaContextProvider._({
    required ConversationMediaContextFamily super.from,
    required ({String? workspaceId, String? rawWorkingDirectory})
    super.argument,
  }) : super(
         retry: null,
         name: r'conversationMediaContextProvider',
         isAutoDispose: true,
         dependencies: null,
         $allTransitiveDependencies: null,
       );

  @override
  String debugGetCreateSourceHash() => _$conversationMediaContextHash();

  @override
  String toString() {
    return r'conversationMediaContextProvider'
        ''
        '$argument';
  }

  @$internal
  @override
  $FutureProviderElement<ConversationMediaContext> $createElement(
    $ProviderPointer pointer,
  ) => $FutureProviderElement(pointer);

  @override
  FutureOr<ConversationMediaContext> create(Ref ref) {
    final argument =
        this.argument as ({String? workspaceId, String? rawWorkingDirectory});
    return conversationMediaContext(
      ref,
      workspaceId: argument.workspaceId,
      rawWorkingDirectory: argument.rawWorkingDirectory,
    );
  }

  @override
  bool operator ==(Object other) {
    return other is ConversationMediaContextProvider &&
        other.argument == argument;
  }

  @override
  int get hashCode {
    return argument.hashCode;
  }
}

String _$conversationMediaContextHash() =>
    r'c94243ff7fe7b76917618c1341403c0bfb268abc';

/// 读取当前会话的 Markdown 媒体宿主机路径上下文；工作区服务不可用时自动优雅降级。

final class ConversationMediaContextFamily extends $Family
    with
        $FunctionalFamilyOverride<
          FutureOr<ConversationMediaContext>,
          ({String? workspaceId, String? rawWorkingDirectory})
        > {
  ConversationMediaContextFamily._()
    : super(
        retry: null,
        name: r'conversationMediaContextProvider',
        dependencies: null,
        $allTransitiveDependencies: null,
        isAutoDispose: true,
      );

  /// 读取当前会话的 Markdown 媒体宿主机路径上下文；工作区服务不可用时自动优雅降级。

  ConversationMediaContextProvider call({
    String? workspaceId,
    String? rawWorkingDirectory,
  }) => ConversationMediaContextProvider._(
    argument: (
      workspaceId: workspaceId,
      rawWorkingDirectory: rawWorkingDirectory,
    ),
    from: this,
  );

  @override
  String toString() => r'conversationMediaContextProvider';
}
