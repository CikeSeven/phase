import '../data/models/api_protocol.dart';

/// 四协议 Provider 完成最终网络体组装（含 `routePromptCache` 与 `mergeExtraBody`）后、
/// 交由底层网络客户端发出之前的观测事件。
///
/// 载荷引用与实际发包完全一致；消费者不得原地修改 [payload] 或 [headers]。
class DispatchedRequestEvent {
  const DispatchedRequestEvent({
    required this.protocol,
    required this.uri,
    required this.headers,
    required this.payload,
    required this.dispatchedAt,
    this.cacheScope,
  });

  final ApiProtocol protocol;
  final Uri uri;
  final Map<String, String> headers;
  final Map<String, dynamic> payload;
  final DateTime dispatchedAt;
  final String? cacheScope;
}

typedef RequestDispatchObserver = void Function(DispatchedRequestEvent event);
