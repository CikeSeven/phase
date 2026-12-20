import 'package:mime/mime.dart';
import 'package:path/path.dart' as p;

/// 跨模块复用的本地文件类型判断与 MIME 补齐工具。
///
/// 统一处理图片、SVG、视频、网页（HTML）、Markdown、Mermaid、CSV/TSV 表格
/// 与常见源码/配置文本的扩展名与 MIME 映射，供 Markdown 媒体渲染、
/// 应用内预览查看器、本地回环静态服务与外部应用打开共用。

const Map<String, String> _extensionMimeOverrides = {
  // 视频
  '.mp4': 'video/mp4',
  '.m4v': 'video/mp4',
  '.mov': 'video/quicktime',
  '.webm': 'video/webm',
  '.mkv': 'video/x-matroska',
  '.avi': 'video/x-msvideo',
  '.3gp': 'video/3gpp',
  '.ts': 'video/mp2t',
  '.m2ts': 'video/mp2t',
  '.flv': 'video/x-flv',
  '.wmv': 'video/x-ms-wmv',
  '.mpeg': 'video/mpeg',
  '.mpg': 'video/mpeg',
  // 音频
  '.mp3': 'audio/mpeg',
  '.wav': 'audio/wav',
  '.ogg': 'audio/ogg',
  '.opus': 'audio/ogg',
  '.m4a': 'audio/mp4',
  '.flac': 'audio/flac',
  '.aac': 'audio/aac',
  // 图片与字体
  '.png': 'image/png',
  '.jpg': 'image/jpeg',
  '.jpeg': 'image/jpeg',
  '.webp': 'image/webp',
  '.gif': 'image/gif',
  '.bmp': 'image/bmp',
  '.svg': 'image/svg+xml',
  '.heic': 'image/heic',
  '.heif': 'image/heif',
  '.avif': 'image/avif',
  '.ico': 'image/x-icon',
  '.woff': 'font/woff',
  '.woff2': 'font/woff2',
  '.ttf': 'font/ttf',
  '.otf': 'font/otf',
  '.eot': 'application/vnd.ms-fontobject',
  // 网页与可渲染文档
  '.html': 'text/html',
  '.htm': 'text/html',
  '.xhtml': 'application/xhtml+xml',
  '.css': 'text/css',
  '.js': 'application/javascript',
  '.mjs': 'application/javascript',
  '.cjs': 'application/javascript',
  '.wasm': 'application/wasm',
  '.map': 'application/json',
  '.json': 'application/json',
  '.jsonc': 'application/json',
  '.md': 'text/markdown',
  '.markdown': 'text/markdown',
  '.mdx': 'text/markdown',
  '.mmd': 'text/vnd.mermaid',
  '.mermaid': 'text/vnd.mermaid',
  '.csv': 'text/csv',
  '.tsv': 'text/tab-separated-values',
  '.xml': 'application/xml',
  '.yaml': 'text/yaml',
  '.yml': 'text/yaml',
  '.toml': 'application/toml',
  '.vtt': 'text/vtt',
  // 压缩包与二进制文档
  '.zip': 'application/zip',
  '.7z': 'application/x-7z-compressed',
  '.rar': 'application/vnd.rar',
  '.tar': 'application/x-tar',
  '.gz': 'application/gzip',
  '.pdf': 'application/pdf',
};

const Set<String> _imageExtensions = {
  '.png',
  '.jpg',
  '.jpeg',
  '.webp',
  '.gif',
  '.bmp',
  '.svg',
  '.heic',
  '.heif',
  '.avif',
  '.ico',
};

const Set<String> _videoExtensions = {
  '.mp4',
  '.m4v',
  '.mov',
  '.webm',
  '.mkv',
  '.avi',
  '.3gp',
  '.ts',
  '.m2ts',
  '.flv',
  '.wmv',
  '.mpeg',
  '.mpg',
};

const Set<String> _audioExtensions = {
  '.mp3',
  '.wav',
  '.ogg',
  '.opus',
  '.m4a',
  '.flac',
  '.aac',
};

const Set<String> _htmlExtensions = {'.html', '.htm', '.xhtml'};

const Set<String> _markdownExtensions = {'.md', '.markdown', '.mdx'};

const Set<String> _mermaidExtensions = {'.mmd', '.mermaid'};

const Set<String> _tabularTextExtensions = {'.csv', '.tsv'};

const Set<String> _structuredTextMimeTypes = {
  'application/json',
  'application/ld+json',
  'application/xml',
  'application/javascript',
  'application/ecmascript',
  'application/x-javascript',
  'application/x-sh',
  'application/x-httpd-php',
  'application/toml',
  'application/yaml',
  'application/x-yaml',
  'application/sql',
  'application/graphql',
  'application/dart',
};

const Set<String> _textOrCodeExtensions = {
  '.txt',
  '.log',
  '.json',
  '.jsonc',
  '.arb',
  '.yaml',
  '.yml',
  '.toml',
  '.ini',
  '.conf',
  '.cfg',
  '.config',
  '.properties',
  '.env',
  '.xml',
  '.plist',
  '.css',
  '.scss',
  '.sass',
  '.less',
  '.js',
  '.mjs',
  '.cjs',
  '.jsx',
  '.ts',
  '.mts',
  '.cts',
  '.tsx',
  '.vue',
  '.svelte',
  '.astro',
  '.dart',
  '.py',
  '.pyi',
  '.rs',
  '.go',
  '.java',
  '.kt',
  '.kts',
  '.swift',
  '.c',
  '.h',
  '.cc',
  '.cpp',
  '.cxx',
  '.hpp',
  '.hh',
  '.cs',
  '.csx',
  '.m',
  '.mm',
  '.rb',
  '.php',
  '.lua',
  '.pl',
  '.pm',
  '.r',
  '.jl',
  '.zig',
  '.nim',
  '.hs',
  '.ex',
  '.exs',
  '.erl',
  '.clj',
  '.scala',
  '.groovy',
  '.gradle',
  '.sh',
  '.bash',
  '.zsh',
  '.fish',
  '.ps1',
  '.bat',
  '.cmd',
  '.sql',
  '.graphql',
  '.gql',
  '.proto',
  '.tf',
  '.hcl',
  '.cmake',
  '.glsl',
  '.vert',
  '.frag',
  '.wgsl',
  '.diff',
  '.patch',
  '.lock',
  '.rst',
  '.tex',
  '.bib',
  '.org',
  '.vtt',
  '.srt',
  '.ics',
  '.vcf',
  '.gitignore',
  '.gitattributes',
  '.dockerignore',
  '.editorconfig',
  '.npmrc',
  '.prettierrc',
  '.eslintrc',
};

const Set<String> _textSpecialFileNames = {
  'dockerfile',
  'makefile',
  'gnumakefile',
  'cmakelists.txt',
  'license',
  'notice',
  'readme',
  'changelog',
  'authors',
  'gemfile',
  'podfile',
  'rakefile',
  'justfile',
  'procfile',
  '.gitignore',
  '.gitattributes',
  '.dockerignore',
  '.editorconfig',
  '.env',
  '.bashrc',
  '.zshrc',
  '.profile',
};

String _cleanExtension(String path) {
  final stripped = path.split(RegExp(r'[?#]')).first;
  return p.extension(stripped).toLowerCase();
}

String _cleanBasename(String path) {
  final stripped = path.split(RegExp(r'[?#]')).first;
  return p.basename(stripped).toLowerCase();
}

String _normalizeMime(String? rawMime) {
  final clean = rawMime?.trim().toLowerCase() ?? '';
  final semicolon = clean.indexOf(';');
  return semicolon >= 0 ? clean.substring(0, semicolon).trim() : clean;
}

/// 推断文件 MIME：优先保留明确的非兜底 MIME，其次按扩展名映射与 `mime` 库推断。
String resolveMediaMimeType(String? rawMime, String path) {
  final clean = _normalizeMime(rawMime);
  if (clean.isNotEmpty &&
      clean != 'application/octet-stream' &&
      clean != '*/*') {
    return clean;
  }
  final ext = _cleanExtension(path);
  final mapped = _extensionMimeOverrides[ext];
  if (mapped != null) return mapped;
  final stripped = path.split(RegExp(r'[?#]')).first;
  return lookupMimeType(stripped) ??
      (clean.isNotEmpty ? clean : 'application/octet-stream');
}

bool isSvgMedia(String? mimeType, String path) {
  final clean = _normalizeMime(mimeType);
  return clean == 'image/svg+xml' || _cleanExtension(path) == '.svg';
}

bool isImageMedia(String? mimeType, String path) {
  final clean = _normalizeMime(mimeType);
  if (clean.startsWith('image/')) return true;
  return _imageExtensions.contains(_cleanExtension(path));
}

bool isVideoMedia(String? mimeType, String path) {
  final clean = _normalizeMime(mimeType);
  if (clean.startsWith('video/')) return true;
  return _videoExtensions.contains(_cleanExtension(path));
}

bool isAudioMedia(String? mimeType, String path) {
  final clean = _normalizeMime(mimeType);
  if (clean.startsWith('audio/')) return true;
  return _audioExtensions.contains(_cleanExtension(path));
}

bool isHtmlMedia(String? mimeType, String path) {
  final ext = _cleanExtension(path);
  if (ext.isNotEmpty) return _htmlExtensions.contains(ext);
  final clean = _normalizeMime(mimeType);
  return clean == 'text/html' || clean == 'application/xhtml+xml';
}

bool isMarkdownMedia(String? mimeType, String path) {
  final ext = _cleanExtension(path);
  if (ext.isNotEmpty) return _markdownExtensions.contains(ext);
  final clean = _normalizeMime(mimeType);
  return clean == 'text/markdown' || clean == 'text/x-markdown';
}

bool isMermaidMedia(String? mimeType, String path) {
  final ext = _cleanExtension(path);
  if (ext.isNotEmpty) return _mermaidExtensions.contains(ext);
  final clean = _normalizeMime(mimeType);
  return clean == 'text/vnd.mermaid';
}

bool isTabularTextMedia(String? mimeType, String path) {
  final ext = _cleanExtension(path);
  if (ext.isNotEmpty) return _tabularTextExtensions.contains(ext);
  final clean = _normalizeMime(mimeType);
  return clean == 'text/csv' || clean == 'text/tab-separated-values';
}

/// 判断文件是否属于可在应用内按文本/源码阅读的格式。
bool isTextOrCodeMedia(String? mimeType, String path) {
  final clean = _normalizeMime(mimeType);
  if (clean.startsWith('text/')) return true;
  if (_structuredTextMimeTypes.contains(clean)) return true;
  if (clean.endsWith('+json') || clean.endsWith('+xml')) return true;
  final ext = _cleanExtension(path);
  if (_textOrCodeExtensions.contains(ext)) return true;
  final base = _cleanBasename(path);
  if (_textSpecialFileNames.contains(base) ||
      base.startsWith('dockerfile.') ||
      base.startsWith('.env.')) {
    return true;
  }
  return false;
}
