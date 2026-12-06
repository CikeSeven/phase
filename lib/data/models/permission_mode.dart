/// 会话选择的工具授权模式，与助手的扩展启用范围独立。
enum PermissionMode { basic, fullAccess }

/// 解码持久化的权限模式；历史上已移除的 `plan` 或未知值回退为审批模式。
PermissionMode permissionModeFromName(String? name) => switch (name) {
  'fullAccess' => PermissionMode.fullAccess,
  _ => PermissionMode.basic,
};

extension PermissionModeLabel on PermissionMode {
  String get label => switch (this) {
    PermissionMode.basic => '审批',
    PermissionMode.fullAccess => '放行',
  };

  String get description => switch (this) {
    PermissionMode.basic => '仅放行只读操作',
    PermissionMode.fullAccess => '无限制运行所有命令',
  };
}

/// 当前会话的授权模式；新聊天在首次发送前只保存此草稿。
class PermissionSelection {
  const PermissionSelection({this.mode = PermissionMode.basic});

  final PermissionMode mode;

  PermissionSelection select(PermissionMode next) =>
      PermissionSelection(mode: next);

  @override
  bool operator ==(Object other) =>
      other is PermissionSelection && mode == other.mode;

  @override
  int get hashCode => mode.hashCode;
}
