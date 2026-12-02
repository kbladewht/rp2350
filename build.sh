#!/usr/bin/env bash
# 编译 RP2350 (PICO_BOARD=pico2) 工程并生成 UF2。
# 在 Git Bash / MSYS2 / WSL 中运行： ./build.sh [target] [options]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
SDK="$ROOT/pico-sdk"
PIOASM="$ROOT/pico-sdk-tools/pioasm"
OUT="$ROOT/out"

BOARD="pico2"
JOBS=4
CLEAN=0
TOOLCHAIN_ROOT="${TOOLCHAIN_ROOT:-}"
CUSTOM_SRC=""
CUSTOM_TARGET=""
BUILD_NAME=""
TARGET="usb_device"

usage() {
  cat <<'EOF'
Usage: ./build.sh [target] [options]

Targets (default: usb_device):
  usb_device              Waveshare PIO-USB example, emulates a mouse
  host_hid_to_device_cdc  Waveshare PIO-USB example, HID host -> CDC device
  pio-usb / all           build both PIO-USB examples
  rgb / ws2812            Waveshare RGB (WS2812B) C example
  blink / hello_world     official pico-examples
  <name>                  look up a directory with this name under pico-examples
  <dir path>              build any custom project directory (with --target)

Options:
  --src DIR          custom project source directory
  --target NAME      CMake target name for a custom project
  --board NAME       board type, default pico2 (RP2350)
  --toolchain DIR    ARM GCC toolchain root (containing bin/arm-none-eabi-gcc)
  --build-dir NAME   build subdirectory name (default: target name)
  --jobs N           parallel build jobs, default 4
  --clean            remove the build directory before configuring
  --list             list available targets and exit
  -h, --help         show this help

Examples:
  ./build.sh usb_device
  ./build.sh rgb --clean
  ./build.sh blink --board pico2 --jobs 8
  ./build.sh --src ./my_project --target my_project
EOF
}

list_targets() {
  cat <<'EOF'
Available targets:
  usb_device              (Waveshare PIO-USB)
  host_hid_to_device_cdc  (Waveshare PIO-USB)
  pio-usb / all           (both Waveshare PIO-USB examples)
  rgb / ws2812            (Waveshare RGB)
  blink / hello_world     (official examples)
  or any example directory under pico-examples, for example:
  ./build.sh pwm
  ./build.sh usb/cdc_msc_hid
EOF
}

# CMake 是 Windows 原生程序，在 Git Bash 中需要把 /d/... 转成 D:\...
to_win() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}
to_unix() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -u "$1"; else printf '%s' "$1"; fi
}
to_mixed() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -m "$1"; else printf '%s' "$1"; fi
}

while [ $# -gt 0 ]; do
  case "$1" in
    -h|--help) usage; exit 0 ;;
    --list) list_targets; exit 0 ;;
    --board) BOARD="$2"; shift 2 ;;
    --jobs) JOBS="$2"; shift 2 ;;
    --clean) CLEAN=1; shift ;;
    --src) CUSTOM_SRC="$2"; shift 2 ;;
    --target) CUSTOM_TARGET="$2"; shift 2 ;;
    --toolchain) TOOLCHAIN_ROOT="$2"; shift 2 ;;
    --build-dir) BUILD_NAME="$2"; shift 2 ;;
    -*) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done

# ---- 解析目标 ----
if [ -n "$CUSTOM_SRC" ]; then
  SRC="$CUSTOM_SRC"
  BUILD_TARGET="${CUSTOM_TARGET:-$(basename "$TARGET")}"
else
  case "$TARGET" in
    usb_device|host_hid_to_device_cdc)
      SRC="$ROOT/waveshare/RP2350-USB-A/RP2350-USB-A/examples"
      BUILD_TARGET="$TARGET"
      ;;
    pio-usb|all)
      SRC="$ROOT/waveshare/RP2350-USB-A/RP2350-USB-A/examples"
      BUILD_TARGET="all"
      ;;
    rgb|ws2812)
      SRC="$ROOT/waveshare/RP2350-USB-A-RGB/RP2350-USB-A-RGB/C"
      BUILD_TARGET="RP2350_WS2812B_Test"
      ;;
    *)
      if [ -d "$ROOT/pico-examples/$TARGET" ]; then
        SRC="$ROOT/pico-examples/$TARGET"
        BUILD_TARGET="$TARGET"
      elif [ -d "$TARGET" ]; then
        SRC="$TARGET"
        BUILD_TARGET="${CUSTOM_TARGET:-$(basename "$TARGET")}"
      else
        echo "ERROR: unknown target '$TARGET', run ./build.sh --list" >&2
        exit 2
      fi
      ;;
  esac
fi

[ -f "$SRC/CMakeLists.txt" ] || { echo "ERROR: no CMakeLists.txt in $SRC" >&2; exit 1; }
[ -f "$SDK/pico_sdk_init.cmake" ] || { echo "ERROR: pico-sdk not found at $SDK" >&2; exit 1; }

# ---- 查找 ARM GCC ----
find_toolchain() {
  if [ -n "$TOOLCHAIN_ROOT" ] && [ -x "$(to_unix "$TOOLCHAIN_ROOT")/bin/arm-none-eabi-gcc" ]; then
    to_unix "$TOOLCHAIN_ROOT"; return 0
  fi
  if [ -n "${ARM_TOOLCHAIN_PATH:-}" ] && [ -x "$(to_unix "$ARM_TOOLCHAIN_PATH")/bin/arm-none-eabi-gcc" ]; then
    to_unix "$ARM_TOOLCHAIN_PATH"; return 0
  fi
  local d
  for d in "$HOME"/.pico-sdk/toolchain/*; do
    [ -x "$d/bin/arm-none-eabi-gcc" ] && { echo "$d"; return 0; }
  done
  for d in "$ROOT"/arm-gnu-toolchain-*; do
    [ -x "$d/bin/arm-none-eabi-gcc" ] && { echo "$d"; return 0; }
  done
  # MSYS2 UCRT64 自带的 GCC 16 与 SDK 2.1.0 的链接脚本不兼容，优先用已验证的 GCC 15
  if [ -x /opt/qmk/bin/arm-none-eabi-gcc ]; then
    echo /opt/qmk; return 0
  fi
  if command -v arm-none-eabi-gcc >/dev/null 2>&1; then
    dirname "$(dirname "$(command -v arm-none-eabi-gcc)")"
    return 0
  fi
  return 1
}

if ! TC="$(find_toolchain)"; then
  cat >&2 <<'EOF'
ERROR: arm-none-eabi-gcc not found.
Install ARM GNU Toolchain 13.2.Rel1 for Windows, then use one of:
  1) ./build.sh --toolchain /d/tools/arm-gnu-toolchain-13.2.rel1-mingw-w64-i686-arm-none-eabi
  2) export ARM_TOOLCHAIN_PATH=/d/tools/arm-gnu-toolchain-13.2.rel1-mingw-w64-i686-arm-none-eabi
  3) put the toolchain in ~/.pico-sdk/toolchain/ or in this directory (arm-gnu-toolchain-*)
  4) use the Waveshare wiki pico-vscode offline package:
     https://pan.baidu.com/s/1UOjLA5Mw-wk9_5YyACxHnw?pwd=wxdz
Official download:
  https://armkeil.blob.core.windows.net/developer/Files/downloads/gnu/13.2.rel1/binrel/arm-gnu-toolchain-13.2.rel1-mingw-w64-i686-arm-none-eabi.zip
EOF
  exit 1
fi

export PATH="$TC/bin:$PATH"
export PICO_SDK_PATH="$(to_win "$SDK")"

# ---- 配置并编译 ----
SAFE_NAME="${BUILD_NAME:-$(echo "$TARGET" | tr '/ ' '__')}"
BUILD="$ROOT/build/$SAFE_NAME"

# 工具链或源码变化时备份旧构建目录，避免 CMake 缓存复用错误配置
if [ -f "$BUILD/CMakeCache.txt" ] && [ "$CLEAN" -eq 0 ]; then
  CACHED_CC="$(grep -m1 '^CMAKE_C_COMPILER:' "$BUILD/CMakeCache.txt" || true)"
  EXPECTED_CC="$(to_mixed "$TC/bin/arm-none-eabi-gcc.exe")"
  CACHED_HOME="$(grep -m1 '^CMAKE_HOME_DIRECTORY:' "$BUILD/CMakeCache.txt" || true)"
  EXPECTED_HOME="$(to_mixed "$SRC")"
  NEED_BACKUP=0
  case "$CACHED_CC" in
    *"$EXPECTED_CC"*) ;;
    *) if [ -n "$CACHED_CC" ]; then NEED_BACKUP=1; fi ;;
  esac
  case "$CACHED_HOME" in
    *"$EXPECTED_HOME"*) ;;
    *) if [ -n "$CACHED_HOME" ]; then NEED_BACKUP=1; fi ;;
  esac
  if [ "$NEED_BACKUP" -eq 1 ]; then
    BACKUP="${BUILD}.old-$(date +%s)"
    echo "==> Build configuration changed, previous build moved to: $BACKUP"
    mv "$BUILD" "$BACKUP"
  fi
fi

[ "$CLEAN" -eq 1 ] && rm -rf "$BUILD"
mkdir -p "$BUILD" "$OUT"

CMAKE_ARGS=(
  -S "$(to_win "$SRC")"
  -B "$(to_win "$BUILD")"
  -G Ninja
  "-DPICO_SDK_PATH=$(to_win "$SDK")"
  "-DPICO_TOOLCHAIN_PATH=$(to_win "$TC")"
  "-DPICO_BOARD=$BOARD"
  "-DFETCHCONTENT_UPDATES_DISCONNECTED=ON"
)
[ -d "$PIOASM" ] && CMAKE_ARGS+=("-Dpioasm_DIR=$(to_win "$PIOASM")")
# 复用已下载的 picotool，避免每次都联网 fetch
PICOTOOL_DEPS="$ROOT/build/usb_device/_deps"
[ -d "$PICOTOOL_DEPS/picotool" ] && CMAKE_ARGS+=("-DPICOTOOL_FETCH_FROM_GIT_PATH=$(to_win "$PICOTOOL_DEPS")")

echo "==> Source: $SRC"
echo "==> Target: $BUILD_TARGET  Board: $BOARD  Toolchain: $TC"
cmake "${CMAKE_ARGS[@]}"
cmake --build "$(to_win "$BUILD")" --target "$BUILD_TARGET" --parallel "$JOBS"

echo "==> UF2 output:"
FOUND=0
while IFS= read -r -d '' f; do
  name="$(basename "$f" .uf2)"
  cp -f "$f" "$OUT/${name}-${BOARD}.uf2"
  echo "    $OUT/${name}-${BOARD}.uf2  ($(wc -c < "$f") bytes)"
  FOUND=1
done < <(find "$BUILD" -type f -name '*.uf2' -print0)

if [ "$FOUND" -eq 0 ]; then
  echo "    No UF2 generated (this target may only produce .elf/.hex)" >&2
else
  echo "==> Flash: hold BOOT + RESET, release RESET first, then BOOT, and copy the .uf2 file."
fi
