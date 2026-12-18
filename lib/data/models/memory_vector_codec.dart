import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// 长期记忆稠密向量的规范化指纹、小端 Float32 BLOB 编解码与同空间有效性校验。
///
/// 职责边界：
/// - 输入：记忆正文/主题、稠密浮点向量、小端字节流与空间元数据；
/// - 输出：规范化输入文本、SHA-256 指纹、紧凑 Float32 BLOB 及经过数值与维度核验的浮点列表；
/// - 副作用：无。

/// 构造用于向量化与指纹校验的规范化文本输入。
String normalizeMemoryEmbeddingInput({
  required String content,
  String topic = '',
}) {
  final cleanTopic = topic.trim().replaceAll(RegExp(r'\s+'), ' ');
  final cleanContent = content.trim().replaceAll(RegExp(r'\s+'), ' ');
  if (cleanTopic.isEmpty) return cleanContent;
  if (cleanContent.startsWith('$cleanTopic：') ||
      cleanContent.startsWith('$cleanTopic:')) {
    return cleanContent;
  }
  return '$cleanTopic：$cleanContent';
}

/// 计算向量输入规范化文本的稳定内容指纹（SHA-256 前 24 位 hex）。
String computeMemoryEmbeddingContentHash({
  required String content,
  String topic = '',
}) {
  final normalized = normalizeMemoryEmbeddingInput(
    content: content,
    topic: topic,
  );
  return sha256.convert(utf8.encode(normalized)).toString().substring(0, 24);
}

/// 校验稠密向量：非空、所有分量有限、L2 范数大于 0，可选校验目标维度。
bool isValidDenseVector(List<double>? vector, {int? expectedDim}) {
  if (vector == null || vector.isEmpty) return false;
  if (expectedDim != null && vector.length != expectedDim) return false;
  var normSq = 0.0;
  for (final v in vector) {
    if (!v.isFinite) return false;
    normSq += v * v;
  }
  return normSq > 0.0 && normSq.isFinite;
}

/// 将有效向量编码为小端 IEEE-754 Float32 字节流（字节数严格等于 `vector.length * 4`）。
Uint8List? encodeFloat32VectorBlob(List<double>? vector) {
  if (!isValidDenseVector(vector)) return null;
  final data = ByteData(vector!.length * 4);
  for (var i = 0; i < vector.length; i++) {
    final f32 = vector[i].toDouble();
    data.setFloat32(i * 4, f32, Endian.little);
  }
  final bytes = data.buffer.asUint8List();
  // 复核转 Float32 后未溢出成非有限数或下溢为零向量。
  final roundTrip = decodeFloat32VectorBlob(bytes, expectedDim: vector.length);
  if (roundTrip == null) return null;
  return bytes;
}

/// 解码小端 Float32 字节流并验证字节长度、有限值与非零范数。
List<double>? decodeFloat32VectorBlob(Uint8List? bytes, {int? expectedDim}) {
  if (bytes == null || bytes.isEmpty || bytes.lengthInBytes % 4 != 0) {
    return null;
  }
  final dim = bytes.lengthInBytes ~/ 4;
  if (expectedDim != null && dim != expectedDim) return null;
  final data = ByteData.sublistView(bytes);
  final out = List<double>.filled(dim, 0.0, growable: false);
  var normSq = 0.0;
  for (var i = 0; i < dim; i++) {
    final v = data.getFloat32(i * 4, Endian.little);
    if (!v.isFinite) return null;
    out[i] = v;
    normSq += v * v;
  }
  if (normSq <= 0.0 || !normSq.isFinite) return null;
  return out;
}

/// 解码旧版 `embedding_json` 文本并执行有限值与非零范数校验。
List<double>? decodeLegacyEmbeddingJson(String? raw, {int? expectedDim}) {
  if (raw == null || raw.isEmpty) return null;
  try {
    final decoded = jsonDecode(raw);
    if (decoded is! List || decoded.isEmpty) return null;
    final vector = <double>[];
    for (final item in decoded) {
      if (item is! num) return null;
      final v = item.toDouble();
      if (!v.isFinite) return null;
      vector.add(v);
    }
    return isValidDenseVector(vector, expectedDim: expectedDim) ? vector : null;
  } on Object {
    return null;
  }
}

/// 构造不包含密钥的稳定向量模型空间键。
///
/// 相同维度的不同模型、端点或配对编码配置产生不同的键，防止跨空间混算余弦。
String buildEmbeddingModelKey({
  required String profileId,
  required String endpointFingerprint,
  required String modelId,
  int? outputDimension,
  String encodingProfile = 'default',
}) {
  final payload = jsonEncode({
    'profileId': profileId.trim(),
    'endpoint': endpointFingerprint.trim(),
    'modelId': modelId.trim(),
    if (outputDimension != null) 'dim': outputDimension,
    'encoding': encodingProfile.trim(),
  });
  final digest = sha256
      .convert(utf8.encode(payload))
      .toString()
      .substring(0, 16);
  final dimTag = outputDimension == null ? 'auto' : 'd$outputDimension';
  return 'emb:$digest:$dimTag';
}

/// 对服务商端点 URL 剥离凭据/查询参数后生成稳定指纹（不含密钥）。
String computeEndpointFingerprint(String baseUrl) {
  final trimmed = baseUrl.trim();
  if (trimmed.isEmpty) return 'empty';
  final uri = Uri.tryParse(trimmed);
  final canonical = uri == null
      ? trimmed.toLowerCase()
      : Uri(
          scheme: uri.scheme.toLowerCase(),
          host: uri.host.toLowerCase(),
          port: uri.hasPort ? uri.port : null,
          path: uri.path.replaceAll(RegExp(r'/+$'), ''),
        ).toString();
  return sha256.convert(utf8.encode(canonical)).toString().substring(0, 16);
}

/// 严格校验单条记忆的向量是否与当前查询处于同一有效向量空间。
bool isMemoryVectorUsableInSpace({
  required List<double>? vector,
  required String? entryModelKey,
  required int? entryDim,
  required String? entryContentHash,
  required String expectedContentHash,
  required String expectedModelKey,
  required int expectedDim,
}) {
  if (vector == null || expectedModelKey.isEmpty || expectedDim <= 0) {
    return false;
  }
  if (entryModelKey != expectedModelKey) return false;
  if (entryDim != expectedDim) return false;
  if (entryContentHash != expectedContentHash) return false;
  return isValidDenseVector(vector, expectedDim: expectedDim);
}

/// 高精度余弦相似度（仅当双方均有效且同维时返回 `[-1, 1]`，否则 null）。
double? validatedCosineSimilarity(List<double>? a, List<double>? b) {
  if (a == null || b == null || a.isEmpty || a.length != b.length) return null;
  var dot = 0.0;
  var normA = 0.0;
  var normB = 0.0;
  for (var i = 0; i < a.length; i++) {
    final va = a[i];
    final vb = b[i];
    if (!va.isFinite || !vb.isFinite) return null;
    dot += va * vb;
    normA += va * va;
    normB += vb * vb;
  }
  if (normA <= 0.0 || normB <= 0.0 || !normA.isFinite || !normB.isFinite) {
    return null;
  }
  final denom = math.sqrt(normA) * math.sqrt(normB);
  if (denom <= 0.0 || !denom.isFinite) return null;
  return (dot / denom).clamp(-1.0, 1.0);
}
