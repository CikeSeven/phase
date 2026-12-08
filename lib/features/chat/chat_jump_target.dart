import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'chat_jump_target.g.dart';

/// 一次性聊天消息跳转意图：供全文搜索命中后定位到指定消息并触发短暂高亮闪烁。
class ChatJumpTarget {
  const ChatJumpTarget({
    required this.conversationId,
    required this.messageId,
    required this.nonce,
    this.query,
  });

  final String conversationId;
  final String messageId;
  final String? query;
  final int nonce;
}

/// 全局一次性跳转目标状态；通过单调递增 [nonce] 确保重复点击同一条搜索结果仍能触发定位。
@Riverpod(keepAlive: true)
class ChatJumpTargetController extends _$ChatJumpTargetController {
  int _nonce = 0;

  @override
  ChatJumpTarget? build() => null;

  void request({
    required String conversationId,
    required String messageId,
    String? query,
  }) {
    _nonce++;
    state = ChatJumpTarget(
      conversationId: conversationId,
      messageId: messageId,
      query: query,
      nonce: _nonce,
    );
  }

  void consume(int nonce) {
    if (state?.nonce == nonce) {
      state = null;
    }
  }

  void clear() {
    if (state != null) state = null;
  }
}
