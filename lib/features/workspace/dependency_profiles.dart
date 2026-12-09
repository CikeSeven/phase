import 'package:flutter/widgets.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'ubuntu_office_compatibility.dart';

/// 依赖安装的固定白名单；设置页与后续模型工具共用同一来源。
enum DependencyStep {
  repairing,
  updating,
  installing,
  verifying;

  String get label => switch (this) {
    repairing => '修复包状态',
    updating => '更新软件源',
    installing => '安装依赖',
    verifying => '验证版本',
  };

  String get description => switch (this) {
    repairing => '检查并配置上次未完成的软件包',
    updating => '更新软件源索引并解析最新运行时版本',
    installing => '下载、校验并安装所选软件包与运行时',
    verifying => '逐组配置运行兼容、检查命令可用性并记录版本',
  };
}

enum DependencyInstallSource { apt, managedNodeLts, managedUv }

class DependencyProfile {
  const DependencyProfile({
    required this.id,
    required this.label,
    required this.description,
    required this.packages,
    required this.verifyCommand,
    this.installSource = DependencyInstallSource.apt,
    this.runtimeAptPackages = const [],
    this.requiredRootfsPaths = const [],
    this.displayPackages,
    this.configureCommand,
  });
  final String id;
  final String label;
  final String description;
  final List<String> packages;
  final String verifyCommand;
  final DependencyInstallSource installSource;

  /// 托管预编译二进制在最小 Ubuntu 基础镜像中所需的系统 APT 运行时依赖（如 `libatomic1`）。
  final List<String> runtimeAptPackages;

  /// 对应 [runtimeAptPackages] 在 rootfs 中的关键文件相对路径；全部存在时托管升级可跳过 APT。
  final List<String> requiredRootfsPaths;
  final List<String>? displayPackages;

  /// 安装后、版本校验前执行的固定运行兼容配置。
  final String? configureCommand;

  bool get isManagedBinary => installSource != DependencyInstallSource.apt;

  /// 用于确认文案和界面展示的组件清单。
  List<String> get summaryItems => displayPackages ?? packages;

  static const python = DependencyProfile(
    id: 'python',
    label: 'Python',
    description: '系统 python3（3.12）、pip 与 venv，用于运行脚本与办公库',
    packages: ['python3', 'python3-pip', 'python3-venv'],
    verifyCommand: 'python3 --version && pip3 --version',
  );
  static const uv = DependencyProfile(
    id: 'uv',
    label: 'uv / uvx',
    description: '最新稳定版 uv 与 uvx，用于 Python MCP 与按需安装新版 Python',
    packages: [],
    displayPackages: ['uv', 'uvx'],
    installSource: DependencyInstallSource.managedUv,
    verifyCommand: 'uv --version && uvx --version',
  );
  static const node = DependencyProfile(
    id: 'node',
    label: 'Node.js',
    description: '最新 Active LTS 版 Node.js、npm 与 npx，用于前端与 MCP stdio 服务',
    packages: [],
    runtimeAptPackages: ['libatomic1'],
    requiredRootfsPaths: ['usr/lib/aarch64-linux-gnu/libatomic.so.1'],
    displayPackages: ['Node.js（最新 LTS）', 'npm', 'npx'],
    installSource: DependencyInstallSource.managedNodeLts,
    verifyCommand: 'node --version && npm --version',
  );
  static const gitTools = DependencyProfile(
    id: 'git-tools',
    label: 'Git 与搜索工具',
    description: 'git 与 ripgrep，供版本操作与文件检索',
    packages: ['git', 'ripgrep'],
    verifyCommand: 'git --version && rg --version',
  );
  static const base = [python, uv, node, gitTools];

  static const officeDocuments = DependencyProfile(
    id: 'office-documents',
    label: '文档与格式转换',
    description: '无界面 Office 文档处理、格式转换与中英文字体',
    packages: [
      'libreoffice-writer',
      'libreoffice-calc',
      'libreoffice-impress',
      'libreoffice-draw',
      'pandoc',
      'fonts-noto-cjk',
      'fontconfig',
      'fonts-liberation',
      'fonts-crosextra-carlito',
      'fonts-crosextra-caladea',
    ],
    configureCommand: UbuntuOfficeCompatibility.configureCommand,
    verifyCommand: 'libreoffice --headless --version && pandoc --version && fc-match :lang=zh-cn',
  );
  static const officeData = DependencyProfile(
    id: 'office-data',
    label: '表格与 Office 脚本',
    description: 'DOCX、XLS/XLSX、ODF、PDF、CSV 读写、分析与绘图',
    packages: [
      'python3-docx',
      'python3-openpyxl',
      'python3-xlsxwriter',
      'python3-xlrd',
      'python3-xlwt',
      'python3-odf',
      'python3-pandas',
      'python3-pypdf',
      'python3-matplotlib',
      'python3-pil',
      'csvkit',
    ],
    verifyCommand: 'python3 -c "import importlib.util; names=[\'docx\',\'openpyxl\',\'xlsxwriter\',\'xlrd\',\'xlwt\',\'odf\',\'pandas\',\'pypdf\',\'matplotlib\',\'PIL\']; missing=[name for name in names if importlib.util.find_spec(name) is None]; assert not missing, missing; print(\'Python office libraries available\')" && command -v csvstat >/dev/null',
  );
  static const officePdf = DependencyProfile(
    id: 'office-pdf',
    label: 'PDF 与文件元数据',
    description: 'PDF 文本提取、页面渲染、合并拆分、修复与元数据读取',
    packages: [
      'poppler-utils',
      'qpdf',
      'ghostscript',
      'libimage-exiftool-perl',
    ],
    verifyCommand: 'command -v pdftotext >/dev/null && qpdf --version && gs --version && exiftool -ver',
  );
  static const officeOcr = DependencyProfile(
    id: 'office-ocr',
    label: '扫描件与图像',
    description: '英文、简体/繁體中文 OCR、可搜索 PDF 与图像处理',
    packages: [
      'ocrmypdf',
      'tesseract-ocr',
      'tesseract-ocr-eng',
      'tesseract-ocr-chi-sim',
      'tesseract-ocr-chi-tra',
      'tesseract-ocr-osd',
      'imagemagick',
    ],
    verifyCommand: 'ocrmypdf --version && tesseract --version && for language in eng chi_sim chi_tra; do tesseract --list-langs | grep -qx "\$language" || exit 1; done && convert -version',
  );
  static const officeLegacyAndArchives = DependencyProfile(
    id: 'office-legacy-archives',
    label: '旧版格式与归档',
    description: '旧版 Word/RTF/ODF 文本提取与 ZIP、7z 归档',
    packages: [
      'antiword',
      'catdoc',
      'unrtf',
      'odt2txt',
      'zip',
      'unzip',
      '7zip',
    ],
    verifyCommand: 'for command in antiword catdoc unrtf odt2txt zip unzip 7z; do command -v "\$command" >/dev/null || { printf \'Missing command: %s\\n\' "\$command" >&2; exit 1; }; done; 7z i >/dev/null && printf \'Legacy office formats and archives available\\n\'',
  );
  static const office = [
    officeDocuments,
    officeData,
    officePdf,
    officeOcr,
    officeLegacyAndArchives,
  ];

  /// Kept for callers that use the original complete development profile set.
  static const all = base;
  static const managed = [...base, ...office];

  /// Complete package lists used in install confirmations and dependency details.
  static String get completePackages =>
      base.expand((profile) => profile.summaryItems).join('、');
  static String get officeCompletePackages =>
      office.expand((profile) => profile.summaryItems).join('、');

  static DependencyProfile? byId(String id) {
    for (final profile in managed) {
      if (profile.id == id) return profile;
    }
    return null;
  }
}

/// 组织可选依赖包组；支持页面渲染、状态统计与后续扩展。
class DependencyBundle {
  const DependencyBundle({
    required this.id,
    required this.label,
    required this.description,
    required this.profiles,
    required this.icon,
  });

  final String id;
  final String label;
  final String description;
  final List<DependencyProfile> profiles;
  final IconData icon;

  static const office = DependencyBundle(
    id: 'office',
    label: '办公与文档处理',
    description: '无界面 Office 文档转换、表格数据脚本、PDF 处理与 OCR 识别',
    profiles: DependencyProfile.office,
    icon: LucideIcons.fileText,
  );

  static const optionalBundles = [office];

  int installedCount(Map<String, dynamic> records) =>
      profiles.where((profile) => records.containsKey(profile.id)).length;

  bool isInstalled(Map<String, dynamic> records) =>
      profiles.every((profile) => records.containsKey(profile.id));

  bool isPartiallyInstalled(Map<String, dynamic> records) {
    final count = installedCount(records);
    return count > 0 && count < profiles.length;
  }

  String statusText(Map<String, dynamic> records) {
    final count = installedCount(records);
    if (count == 0) return '未安装';
    if (count == profiles.length) return '已安装';
    return '部分安装 · $count/${profiles.length} 组';
  }

  String get completePackages =>
      profiles.expand((profile) => profile.packages).join('、');
}
