import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';

typedef _MallocNative = ffi.Pointer<ffi.Uint8> Function(ffi.Size size);
typedef _MallocDart = ffi.Pointer<ffi.Uint8> Function(int size);
typedef _FreeNative = ffi.Void Function(ffi.Pointer<ffi.Uint8> ptr);
typedef _FreeDart = void Function(ffi.Pointer<ffi.Uint8> ptr);
typedef _ChmodLinuxNative = ffi.Int Function(
  ffi.Pointer<ffi.Uint8> path,
  ffi.Uint32 mode,
);
typedef _ChmodMacNative = ffi.Int Function(
  ffi.Pointer<ffi.Uint8> path,
  ffi.Uint16 mode,
);
typedef _ChmodDart = int Function(ffi.Pointer<ffi.Uint8> path, int mode);

/// 轻量 POSIX `chmod(2)` 封装：仅用于为属主持有的真实目录补齐 `0700`（rwx）权限，
/// 解决 PRoot 异常退出遗留 `0000` 占位目录或只读子树阻塞递归删除的问题。
///
/// 副作用：修改目标路径的 POSIX 权限位；调用方须先用 `followLinks: false` 确认目标
/// 不是符号链接，避免 `chmod(2)` 穿透链接修改外部目标。
abstract final class PosixDirectoryPermissions {
  static _PosixChmodBindings? _cached;
  static bool _resolved = false;

  static _PosixChmodBindings? _resolve() {
    if (_resolved) return _cached;
    _resolved = true;
    if (!Platform.isAndroid && !Platform.isLinux && !Platform.isMacOS) {
      return null;
    }
    try {
      final lib = Platform.isAndroid
          ? ffi.DynamicLibrary.open('libc.so')
          : ffi.DynamicLibrary.process();
      final malloc = lib.lookupFunction<_MallocNative, _MallocDart>('malloc');
      final free = lib.lookupFunction<_FreeNative, _FreeDart>('free');
      final chmod = Platform.isMacOS
          ? lib.lookupFunction<_ChmodMacNative, _ChmodDart>('chmod')
          : lib.lookupFunction<_ChmodLinuxNative, _ChmodDart>('chmod');
      _cached = _PosixChmodBindings(malloc, free, chmod);
    } on Object {
      _cached = null;
    }
    return _cached;
  }

  /// 将真实目录权限设为 `0700`（`rwx------`），成功返回 true。
  static bool grantOwnerRwx(String path) => setMode(path, 0x1c0);

  /// 将真实路径权限设为指定 [mode]（仅低 9 位），成功返回 true。
  static bool setMode(String path, int mode) {
    final bindings = _resolve();
    if (bindings == null) return false;
    final bytes = utf8.encode(path);
    if (bytes.contains(0)) return false;
    final ptr = bindings.malloc(bytes.length + 1);
    if (ptr == ffi.nullptr) return false;
    try {
      ptr.asTypedList(bytes.length + 1)
        ..setAll(0, bytes)
        ..[bytes.length] = 0;
      return bindings.chmod(ptr, mode & 0x1ff) == 0;
    } finally {
      bindings.free(ptr);
    }
  }
}

final class _PosixChmodBindings {
  const _PosixChmodBindings(this.malloc, this.free, this.chmod);

  final _MallocDart malloc;
  final _FreeDart free;
  final _ChmodDart chmod;
}
