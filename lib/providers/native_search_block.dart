/// 协议解码器共用的服务端原生搜索块状态累加器。
///
/// 将四大协议的流式原生搜索事件与引用来源归一化为统一的 `ProviderPart.data` 结构
/// （与 Rust `phase-net/src/proto/native_search.rs` 保持 1:1 字段与去重语义）。
class NativeSearchBlockState {
  NativeSearchBlockState({
    this.callId,
    this.status = 'completed',
    this.action = 'search',
  });

  String? callId;
  String status;
  String action;
  String? url;
  String? pattern;
  String? error;
  final List<String> queries = [];
  final List<NativeSearchSourceEntry> sources = [];
  var _emitted = false;
  var _dirty = false;

  bool get hasContent =>
      queries.isNotEmpty ||
      sources.isNotEmpty ||
      (url != null && url!.isNotEmpty) ||
      (pattern != null && pattern!.isNotEmpty) ||
      (error != null && error!.isNotEmpty);

  bool get shouldEmit => !_emitted || _dirty;

  void setCallId(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty || callId == trimmed) return;
    callId = trimmed;
    _dirty = true;
  }

  void setStatus(String next) {
    final normalized = switch (next) {
      'searching' || 'in_progress' => 'searching',
      'failed' => 'failed',
      _ => 'completed',
    };
    // 已完成/失败的搜索块不因乱序事件回退为 searching。
    if (normalized == 'searching' &&
        (status == 'completed' || status == 'failed') &&
        _emitted) {
      return;
    }
    if (status == normalized) return;
    status = normalized;
    _dirty = true;
  }

  void setAction(String? next) {
    final normalized = switch (next) {
      'open_page' => 'open_page',
      'find_in_page' => 'find_in_page',
      'search' => 'search',
      _ => null,
    };
    if (normalized == null || action == normalized) return;
    action = normalized;
    _dirty = true;
  }

  void setUrl(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty || url == trimmed) return;
    url = trimmed;
    _dirty = true;
  }

  void setPattern(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty || pattern == trimmed) return;
    pattern = trimmed;
    _dirty = true;
  }

  void setError(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty || error == trimmed) return;
    error = trimmed;
    _dirty = true;
  }

  void addQuery(String? value) {
    final trimmed = value?.trim();
    if (trimmed == null || trimmed.isEmpty) return;
    if (queries.contains(trimmed)) return;
    queries.add(trimmed);
    _dirty = true;
  }

  void addSource({
    required String? url,
    String? title,
    String? snippet,
    String? publishedAt,
  }) {
    final trimmedUrl = url?.trim();
    if (trimmedUrl == null || trimmedUrl.isEmpty) return;
    final cleanTitle = _cleanOptional(title);
    final cleanSnippet = _cleanOptional(snippet);
    final cleanPublishedAt = _cleanOptional(publishedAt);
    for (final existing in sources) {
      if (existing.url != trimmedUrl) continue;
      if (existing.title == null && cleanTitle != null) {
        existing.title = cleanTitle;
        _dirty = true;
      }
      if (existing.snippet == null && cleanSnippet != null) {
        existing.snippet = cleanSnippet;
        _dirty = true;
      }
      if (existing.publishedAt == null && cleanPublishedAt != null) {
        existing.publishedAt = cleanPublishedAt;
        _dirty = true;
      }
      return;
    }
    sources.add(
      NativeSearchSourceEntry(
        url: trimmedUrl,
        title: cleanTitle,
        snippet: cleanSnippet,
        publishedAt: cleanPublishedAt,
      ),
    );
    _dirty = true;
  }

  void mergeFrom(NativeSearchBlockState other) {
    setCallId(other.callId);
    if (other.status == 'failed') {
      setStatus('failed');
    } else if (other.status == 'completed') {
      setStatus('completed');
    }
    setAction(other.action);
    setUrl(other.url);
    setPattern(other.pattern);
    setError(other.error);
    for (final q in other.queries) {
      addQuery(q);
    }
    for (final s in other.sources) {
      addSource(
        url: s.url,
        title: s.title,
        snippet: s.snippet,
        publishedAt: s.publishedAt,
      );
    }
  }

  /// 生成当前归一化快照并清除脏标记。
  Map<String, dynamic> takeSnapshot() {
    _emitted = true;
    _dirty = false;
    return {
      'kind': 'native_web_search',
      'status': status,
      'action': action,
      if (callId != null && callId!.isNotEmpty) 'callId': callId,
      if (queries.isNotEmpty) 'queries': List<String>.of(queries),
      if (url != null && url!.isNotEmpty) 'url': url,
      if (pattern != null && pattern!.isNotEmpty) 'pattern': pattern,
      if (sources.isNotEmpty) 'sources': [for (final s in sources) s.toJson()],
      if (error != null && error!.isNotEmpty) 'error': error,
    };
  }

  static String? _cleanOptional(String? value) {
    final trimmed = value?.trim();
    return trimmed == null || trimmed.isEmpty ? null : trimmed;
  }
}

class NativeSearchSourceEntry {
  NativeSearchSourceEntry({
    required this.url,
    this.title,
    this.snippet,
    this.publishedAt,
  });

  final String url;
  String? title;
  String? snippet;
  String? publishedAt;

  Map<String, dynamic> toJson() => {
    'url': url,
    if (title != null) 'title': title,
    if (snippet != null) 'snippet': snippet,
    if (publishedAt != null) 'publishedAt': publishedAt,
  };
}
