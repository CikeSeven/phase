import 'package:path/path.dart' as p;

/// Skill 目录内的单个文件元信息（仅记录大小，不做 SHA-256 校验）。
class SkillResource {
  const SkillResource({required this.size});

  final int size;

  Map<String, dynamic> toJson() => {'size': size};

  factory SkillResource.fromJson(Map<String, dynamic> json) =>
      SkillResource(size: (json['size'] as num?)?.toInt() ?? 0);
}

/// 已安装 Skill 的目录元数据；磁盘目录 `/skills/<slug>/` 为唯一真源。
class SkillSnapshot {
  SkillSnapshot({
    required this.id,
    required this.slug,
    required this.name,
    required this.description,
    required this.source,
    required this.installedPath,
    Map<String, SkillResource> resources = const {},
    this.builtin = false,
  }) : resources = Map.unmodifiable(resources);

  final String id;
  final String slug;
  final String name;
  final String description;
  final String source;
  final String installedPath;
  final Map<String, SkillResource> resources;
  final bool builtin;

  String get guestPath => '/skills/$slug';

  int get size => resources.values.fold(0, (total, file) => total + file.size);

  SkillSnapshot copyWith({
    String? id,
    String? slug,
    String? name,
    String? description,
    String? source,
    String? installedPath,
    Map<String, SkillResource>? resources,
    bool? builtin,
  }) => SkillSnapshot(
    id: id ?? this.id,
    slug: slug ?? this.slug,
    name: name ?? this.name,
    description: description ?? this.description,
    source: source ?? this.source,
    installedPath: installedPath ?? this.installedPath,
    resources: resources ?? this.resources,
    builtin: builtin ?? this.builtin,
  );

  Map<String, dynamic> toJson() => {
    'id': id,
    'slug': slug,
    'name': name,
    'description': description,
    'source': source,
    'installedPath': installedPath,
    'resources': {for (final e in resources.entries) e.key: e.value.toJson()},
    if (builtin) 'builtin': true,
  };

  factory SkillSnapshot.fromJson(Map<String, dynamic> json) {
    final installedPath = json['installedPath'] as String? ?? '';
    final id = json['id'] as String;
    final name = json['name'] as String;
    final rawSlug = json['slug'] as String?;
    final fallbackSlug = installedPath.isNotEmpty
        ? p.basename(installedPath)
        : id;
    final rawResources = json['resources'] as Map<String, dynamic>? ?? const {};
    return SkillSnapshot(
      id: id,
      slug: (rawSlug != null && rawSlug.isNotEmpty) ? rawSlug : fallbackSlug,
      name: name,
      description: json['description'] as String? ?? '',
      source: json['source'] as String? ?? '本地目录',
      installedPath: installedPath,
      resources: {
        for (final e in rawResources.entries)
          e.key: SkillResource.fromJson(e.value as Map<String, dynamic>),
      },
      builtin: json['builtin'] as bool? ?? false,
    );
  }
}

class SkillInstallation {
  const SkillInstallation({
    required this.snapshot,
    required this.installedAt,
    this.enabled = true,
  });

  final SkillSnapshot snapshot;
  final DateTime installedAt;
  final bool enabled;

  String get id => snapshot.id;
  String get slug => snapshot.slug;

  SkillInstallation copyWith({
    SkillSnapshot? snapshot,
    DateTime? installedAt,
    bool? enabled,
  }) => SkillInstallation(
    snapshot: snapshot ?? this.snapshot,
    installedAt: installedAt ?? this.installedAt,
    enabled: enabled ?? this.enabled,
  );
}
