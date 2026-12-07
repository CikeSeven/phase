import 'package:path/path.dart' as p;

/// 宿主 Linux 目录与 Ubuntu guest 路径的唯一映射；目录存在不表示环境就绪。
class UbuntuFilesystemLayout {
  const UbuntuFilesystemLayout(this.linuxRoot);

  final String linuxRoot;
  static const persistentRootNames = {
    'sessions',
    'projects',
    'services',
    'skills',
  };

  String get rootfs => p.join(linuxRoot, 'environments', 'ubuntu', 'rootfs');
  String get staging => p.join(linuxRoot, 'staging');
  String get sessions => p.join(rootfs, 'sessions');
  String get projects => p.join(rootfs, 'projects');
  String get skills => p.join(rootfs, 'skills');
  String get mcpServices => p.join(rootfs, 'services', 'mcp');
  String sessionDirectory(String id) => p.join(sessions, _id(id));
  String projectDirectory(String id) => p.join(projects, _id(id));
  String skillDirectory(String slug) => p.join(skills, _skillSlug(slug));
  String mcpDirectory(String id) => p.join(mcpServices, _id(id));

  static String sessionGuestPath(String id) => '/sessions/${_id(id)}';
  static String projectGuestPath(String id) => '/projects/${_id(id)}';
  static String skillGuestPath(String slug) => '/skills/${_skillSlug(slug)}';
  static String mcpGuestPath(String id) => '/services/mcp/${_id(id)}';

  static String _id(String value) {
    if (!RegExp(r'^[a-zA-Z0-9_-]{1,100}$').hasMatch(value)) {
      throw const FormatException('Invalid managed directory ID');
    }
    return value;
  }

  static String _skillSlug(String value) {
    if (value.isEmpty ||
        value.length > 100 ||
        value == '.' ||
        value == '..' ||
        value.startsWith('.') ||
        value.contains(RegExp(r'[/\\\x00-\x1f\x7f]'))) {
      throw const FormatException('Invalid skill directory slug');
    }
    return value;
  }
}
