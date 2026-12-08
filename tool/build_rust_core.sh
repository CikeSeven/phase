#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
repo_root="$PWD"
rust_root="$repo_root/native/phase_core"
output="$repo_root/build/rust-core"
host_dir="$output/host"
jni_dir="$output/jniLibs/arm64-v8a"

mode="android"
ndk_arg=""
for arg in "$@"; do
  case "$arg" in
    --host-only) mode="host" ;;
    --android-only) mode="android" ;;
    --all) mode="all" ;;
    --*) echo "Unknown flag: $arg" >&2; exit 2 ;;
    *) ndk_arg="$arg" ;;
  esac
done

ndk_dir="${ndk_arg:-${ANDROID_NDK_HOME:-${ANDROID_NDK_ROOT:-$HOME/android-sdk/ndk/28.2.13676358}}}"
ndk_host="linux-x86_64"
case "$(uname -s)" in
  MINGW*|MSYS*)
    ndk_host="windows-x86_64"
    ndk_dir="$(cygpath -m "$ndk_dir")"
    ;;
esac

# Share Cargo target cache across git worktrees when CARGO_TARGET_DIR is unset.
if [[ -z "${CARGO_TARGET_DIR:-}" ]]; then
  common_git_dir="$(git rev-parse --git-common-dir 2>/dev/null || true)"
  if [[ -n "$common_git_dir" ]]; then
    main_root="$(cd "$common_git_dir/.." && pwd)"
    export CARGO_TARGET_DIR="$main_root/build/rust-core/target"
  else
    export CARGO_TARGET_DIR="$output/target"
  fi
fi

compute_fingerprint() {
  local extra="$1"
  {
    cat "$repo_root/tool/build_rust_core.sh"
    cat "$rust_root/Cargo.toml"
    if [[ -f "$rust_root/Cargo.lock" ]]; then
      cat "$rust_root/Cargo.lock"
    fi
    find "$rust_root/crates" -type f \( -name '*.rs' -o -name 'Cargo.toml' \) | LC_ALL=C sort | xargs cat
    if [[ -n "$extra" && -f "$extra" ]]; then
      cat "$extra"
    fi
  } | sha256sum | cut -d ' ' -f1
}

build_host() {
  local fp
  fp="$(compute_fingerprint "")"
  if [[ -f "$output/host.stamp" && "$(cat "$output/host.stamp")" == "$fp" && -f "$host_dir/libphase_core.so" ]]; then
    return 0
  fi
  mkdir -p "$host_dir"
  local profile="${PHASE_RUST_HOST_PROFILE:-release}"
  local cargo_flag="--release"
  if [[ "$profile" == "debug" ]]; then
    cargo_flag=""
  fi
  (
    cd "$rust_root"
    cargo build -p phase-ffi $cargo_flag
  )
  cp "$CARGO_TARGET_DIR/$profile/libphase_core.so" "$host_dir/libphase_core.so"
  printf '%s' "$fp" > "$output/host.stamp"
}

build_android() {
  local fp
  fp="$(compute_fingerprint "$ndk_dir/source.properties")"
  if [[ -f "$output/android.stamp" && "$(cat "$output/android.stamp")" == "$fp" && -f "$jni_dir/libphase_core.so" ]]; then
    return 0
  fi
  local llvm="$ndk_dir/toolchains/llvm/prebuilt/$ndk_host/bin"
  if [[ ! -x "$llvm/aarch64-linux-android24-clang" ]]; then
    echo "Android NDK clang not found under $llvm" >&2
    exit 1
  fi
  mkdir -p "$jni_dir"
  (
    cd "$rust_root"
    export CC_aarch64_linux_android="$llvm/aarch64-linux-android24-clang"
    export CXX_aarch64_linux_android="$llvm/aarch64-linux-android24-clang++"
    export AR_aarch64_linux_android="$llvm/llvm-ar"
    export RANLIB_aarch64_linux_android="$llvm/llvm-ranlib"
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_LINKER="$llvm/aarch64-linux-android24-clang"
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_AR="$llvm/llvm-ar"
    export CARGO_TARGET_AARCH64_LINUX_ANDROID_RUSTFLAGS="-C link-arg=-Wl,-z,max-page-size=16384 -C link-arg=-Wl,-z,noexecstack -C link-arg=-Wl,--gc-sections"
    export CFLAGS_aarch64_linux_android="-fPIC -Os -ffunction-sections -fdata-sections"
    export CXXFLAGS_aarch64_linux_android="-fPIC -Os -ffunction-sections -fdata-sections"
    cargo build -p phase-ffi --target aarch64-linux-android --release
  )
  cp "$CARGO_TARGET_DIR/aarch64-linux-android/release/libphase_core.so" "$jni_dir/libphase_core.so"
  "$llvm/llvm-strip" --strip-unneeded "$jni_dir/libphase_core.so"
  # Verify 16KB ELF PT_LOAD alignment required for Android 15+ devices.
  if "$llvm/llvm-readelf" -l "$jni_dir/libphase_core.so" | grep -E '^\s*LOAD' | grep -qvE '0x(4000|8000|10000)$'; then
    echo "ERROR: libphase_core.so LOAD segment is not 16KB aligned!" >&2
    "$llvm/llvm-readelf" -l "$jni_dir/libphase_core.so" >&2
    exit 1
  fi
  printf '%s' "$fp" > "$output/android.stamp"
}

case "$mode" in
  host) build_host ;;
  android) build_android ;;
  all)
    build_host
    build_android
    ;;
esac
