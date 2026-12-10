// 文件名 → 文件格式图标。映射表由数据源各图标的 `ext` 生成（见 QiaoyueIcons.fileNames /
// fileSuffixes），这里只负责匹配顺序，与设计稿「图标全集 · 文件格式」一致：
// 完整文件名 → 最长已知后缀（`.tar.gz`、`-lock.json`、`.gradle.kts`）→ 通用文件。
import 'qiaoyue_icon_data.dart';
import 'qiaoyue_icons.g.dart';

const int _dot = 0x2E;
const int _dash = 0x2D;

/// 按文件名（不含目录）取图标；目录一律用文件夹。
QiaoyueIconData qiaoyueFileIcon(String fileName, {bool isDirectory = false}) {
  if (isDirectory) return QiaoyueIcons.folder;
  final name = fileName.toLowerCase();
  final named = QiaoyueIcons.fileNames[name];
  if (named != null) return named;
  // `.env.local`、`.env.production` 等变体都是密钥文件，后缀匹配无法覆盖。
  if (name == '.env' || name.startsWith('.env.')) {
    return QiaoyueIcons.fileSecret;
  }
  // 从左往右找第一个命中的分隔符位置，即最长的已知后缀。
  for (var i = 0; i < name.length; i++) {
    final unit = name.codeUnitAt(i);
    if (unit != _dot && unit != _dash) continue;
    final hit = QiaoyueIcons.fileSuffixes[name.substring(i)];
    if (hit != null) return hit;
  }
  return QiaoyueIcons.file;
}
