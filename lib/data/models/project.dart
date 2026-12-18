class Project {
  const Project({
    required this.id,
    required this.name,
    required this.workspaceId,
    required this.createdAt,
    this.description = '',
    this.instructions = '',
  });

  final String id;
  final String name;
  final String workspaceId;
  final String description;

  /// 项目专属上下文指令与约定；仅在当前项目会话内生效。
  final String instructions;
  final DateTime createdAt;

  Project copyWith({String? name, String? description, String? instructions}) =>
      Project(
        id: id,
        name: name ?? this.name,
        workspaceId: workspaceId,
        description: description ?? this.description,
        instructions: instructions ?? this.instructions,
        createdAt: createdAt,
      );
}
