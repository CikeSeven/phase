/// 服务商级请求超时配置（非敏感，随 `ProviderGatewayConfig` 持久化并冻结至运行快照）。
///
/// 各字段为 null 时沿用默认超时：首字 600 秒、流式空闲 120 秒、连接 12 秒。
class ProviderTimeoutConfig {
  const ProviderTimeoutConfig({
    this.connectTimeoutSeconds,
    this.firstByteTimeoutSeconds,
    this.chunkIdleTimeoutSeconds,
  });

  static const int defaultConnectTimeoutSeconds = 12;
  static const int defaultFirstByteTimeoutSeconds = 600;
  static const int defaultChunkIdleTimeoutSeconds = 120;

  static const int minTimeoutSeconds = 1;
  static const int maxConnectTimeoutSeconds = 300;
  static const int maxFirstByteTimeoutSeconds = 3600;
  static const int maxChunkIdleTimeoutSeconds = 3600;

  final int? connectTimeoutSeconds;
  final int? firstByteTimeoutSeconds;
  final int? chunkIdleTimeoutSeconds;

  int get effectiveConnectTimeoutSeconds =>
      connectTimeoutSeconds ?? defaultConnectTimeoutSeconds;

  int get effectiveFirstByteTimeoutSeconds =>
      firstByteTimeoutSeconds ?? defaultFirstByteTimeoutSeconds;

  int get effectiveChunkIdleTimeoutSeconds =>
      chunkIdleTimeoutSeconds ?? defaultChunkIdleTimeoutSeconds;

  Duration get connectTimeout =>
      Duration(seconds: effectiveConnectTimeoutSeconds);

  Duration get firstByteTimeout =>
      Duration(seconds: effectiveFirstByteTimeoutSeconds);

  Duration get chunkIdleTimeout =>
      Duration(seconds: effectiveChunkIdleTimeoutSeconds);

  bool get isDefault =>
      connectTimeoutSeconds == null &&
      firstByteTimeoutSeconds == null &&
      chunkIdleTimeoutSeconds == null;

  String summaryLabel() {
    if (isDefault) return '默认 · 首字 $defaultFirstByteTimeoutSeconds 秒';
    final parts = <String>[
      '首字 $effectiveFirstByteTimeoutSeconds 秒',
      if (chunkIdleTimeoutSeconds != null)
        '空闲 $effectiveChunkIdleTimeoutSeconds 秒',
      if (connectTimeoutSeconds != null) '连接 $effectiveConnectTimeoutSeconds 秒',
    ];
    return parts.join(' · ');
  }

  ProviderTimeoutConfig copyWith({
    int? connectTimeoutSeconds,
    bool clearConnectTimeout = false,
    int? firstByteTimeoutSeconds,
    bool clearFirstByteTimeout = false,
    int? chunkIdleTimeoutSeconds,
    bool clearChunkIdleTimeout = false,
  }) => ProviderTimeoutConfig(
    connectTimeoutSeconds: clearConnectTimeout
        ? null
        : connectTimeoutSeconds ?? this.connectTimeoutSeconds,
    firstByteTimeoutSeconds: clearFirstByteTimeout
        ? null
        : firstByteTimeoutSeconds ?? this.firstByteTimeoutSeconds,
    chunkIdleTimeoutSeconds: clearChunkIdleTimeout
        ? null
        : chunkIdleTimeoutSeconds ?? this.chunkIdleTimeoutSeconds,
  );

  Map<String, dynamic> toJson() => {
    if (connectTimeoutSeconds != null)
      'connectTimeoutSeconds': connectTimeoutSeconds,
    if (firstByteTimeoutSeconds != null)
      'firstByteTimeoutSeconds': firstByteTimeoutSeconds,
    if (chunkIdleTimeoutSeconds != null)
      'chunkIdleTimeoutSeconds': chunkIdleTimeoutSeconds,
  };

  factory ProviderTimeoutConfig.fromJson(Map<String, dynamic> json) =>
      ProviderTimeoutConfig(
        connectTimeoutSeconds: _parseOptionalSeconds(
          json['connectTimeoutSeconds'],
          maxConnectTimeoutSeconds,
        ),
        firstByteTimeoutSeconds: _parseOptionalSeconds(
          json['firstByteTimeoutSeconds'],
          maxFirstByteTimeoutSeconds,
        ),
        chunkIdleTimeoutSeconds: _parseOptionalSeconds(
          json['chunkIdleTimeoutSeconds'],
          maxChunkIdleTimeoutSeconds,
        ),
      );

  static int? _parseOptionalSeconds(Object? raw, int maxSeconds) {
    if (raw is! int) return null;
    if (raw < minTimeoutSeconds || raw > maxSeconds) return null;
    return raw;
  }

  @override
  bool operator ==(Object other) =>
      other is ProviderTimeoutConfig &&
      other.connectTimeoutSeconds == connectTimeoutSeconds &&
      other.firstByteTimeoutSeconds == firstByteTimeoutSeconds &&
      other.chunkIdleTimeoutSeconds == chunkIdleTimeoutSeconds;

  @override
  int get hashCode => Object.hash(
    connectTimeoutSeconds,
    firstByteTimeoutSeconds,
    chunkIdleTimeoutSeconds,
  );
}
