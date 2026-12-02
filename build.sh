#!/usr/bin/env bash
# 编译 RP2350 (PICO_BOARD=pico2) 工程并生成 UF2。
# 在 Git Bash / MSYS2 / WSL 中运行： ./build.sh [目标] [选项]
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
用法: ./build.sh [目标] [选项]

目标（默认 usb_device）:
  usb_device              微雪 PIO-USB 示例：模拟鼠标每 0.5s 移动
  host_hid_to_device_cdc  微雪 PIO-USB 示例：USB Host HID -> CDC
  pio-usb / all           同时编译上面两个 PIO-USB 示例
  rgb / ws2812            微雪 RGB (WS2812B) C 示例
  blink / hello_world     官方 pico-examples 示例
  <其他名称>               自动在 pico-examples 下查找同名目录
  <目录路径>               编译任意自定义工程目录（可配合 --target）

选项:
  --src DIR         自定义工程源码目录
  --target NAME     自定义工程中的 CMake target
  --board NAME      指定板型，默认 pico2 (RP2350)
  --toolchain DIR   指定 ARM GCC 工具链根目录（含 bin/arm-none-eabi-gcc）
  --build-dir NAME  指定 build 子目录名（默认用目标名）
  --jobs N          并行编译线程数，默认 4
  --clean           编译前删除该目标的 build 目录
  --list            列出可用目标后退出
  -h, --help        显示帮助

示例:
  ./build.sh usb_device
  ./build.sh rgb --clean
  ./build.sh blink --board pico2 --jobs 8
  ./build.sh --src ./my_project --target my_project
EOF
}

list_targets() {
  cat <<'EOF'
可用目标:
  usb_device              (微雪 PIO-USB)
  host_hid_to_device_cdc  (微雪 PIO-USB)
  pio-usb / all           (微雪 PIO-USB 两个示例)
  rgb / ws2812            (微雪 RGB)
  blink / hello_world     (官方示例)
  以及 pico-examples 下的任意示例目录，例如:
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
    -*) echo "未知选项: $1" >&2; usage >&2; exit 2 ;;
    *) TARGET="$1"; shift ;;
  esac
done

# ---- 解析目标 ----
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
    if [ -n "$CUSTOM_SRC" ]; then
      SRC="$CUSTOM_SRC"
      BUILD_TARGET="${CUSTOM_TARGET:-$TARGET}"
    elif [ -d "$ROOT/pico-examples/$TARGET" ]; then
      SRC="$ROOT/pico-examples/$TARGET"
      BUILD_TARGET="$TARGET"
    elif [ -d "$TARGET" ]; then
      SRC="$TARGET"
      BUILD_TARGET="${CUSTOM_TARGET:-$(basename "$TARGET")}"
    else
      echo "错误: 未知目标 '$TARGET'，用 ./build.sh --list 查看可用目标" >&2
      exit 2
    fi
    ;;
esac

[ -f "$SRC/CMakeLists.txt" ] || { echo "错误: $SRC 下没有 CMakeLists.txt" >&2; exit 1; }
[ -f "$SDK/pico_sdk_init.cmake" ] || { echo "错误: 未找到 $SDK，请确认 pico-sdk 已下载" >&2; exit 1; }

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
错误: 未找到 arm-none-eabi-gcc。
请先安装 ARM GNU Toolchain 13.2.Rel1（Windows 版），然后任选一种方式：
  1) ./build.sh --toolchain /d/tools/arm-gnu-toolchain-13.2.rel1-mingw-w64-i686-arm-none-eabi
  2) export ARM_TOOLCHAIN_PATH=/d/tools/arm-gnu-toolchain-13.2.rel1-mingw-w64-i686-arm-none-eabi
  3) 把工具链放到 ~/.pico-sdk/toolchain/ 或本目录下（arm-gnu-toolchain-*）
  4) 使用微雪 wiki 的 pico-vscode 离线包:
     https://pan.baidu.com/s/1UOjLA5Mw-wk9_5YyACxHnw?pwd=wxdz
官方下载地址:
  https://armkeil.blob.core.windows.net/developer/Files/downloads/gnu/13.2.rel1/binrel/arm-gnu-toolchain-13.2.rel1-mingw-w64-i686-arm-none-eabi.zip
EOF
  exit 1
fi

export PATH="$TC/bin:$PATH"
export PICO_SDK_PATH="$(to_win "$SDK")"

# ---- 配置并编译 ----
SAFE_NAME="${BUILD_NAME:-$(echo "$TARGET" | tr '/ ' '__')}"
BUILD="$ROOT/build/$SAFE_NAME"

# 工具链变化时备份旧构建目录，避免 CMake 缓存复用不兼容的编译器
if [ -f "$BUILD/CMakeCache.txt" ] && [ "$CLEAN" -eq 0 ]; then
  CACHED_CC="$(grep -m1 '^CMAKE_C_COMPILER:' "$BUILD/CMakeCache.txt" || true)"
  EXPECTED_CC="$(to_mixed "$TC/bin/arm-none-eabi-gcc.exe")"
  case "$CACHED_CC" in
    *"$EXPECTED_CC"*) ;;
    *)
      if [ -n "$CACHED_CC" ]; then
        BACKUP="${BUILD}.old-$(date +%s)"
        echo "==> 工具链已变化，旧构建目录备份至: $BACKUP"
        mv "$BUILD" "$BACKUP"
      fi
      ;;
  esac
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
)
[ -d "$PIOASM" ] && CMAKE_ARGS+=("-Dpioasm_DIR=$(to_win "$PIOASM")")

echo "==> 配置: $SRC"
echo "==> 编译目标: $BUILD_TARGET  板型: $BOARD  工具链: $TC"
cmake "${CMAKE_ARGS[@]}"
cmake --build "$(to_win "$BUILD")" --target "$BUILD_TARGET" --parallel "$JOBS"

echo "==> 输出 UF2:"
FOUND=0
while IFS= read -r -d '' f; do
  name="$(basename "$f" .uf2)"
  cp -f "$f" "$OUT/${name}-${BOARD}.uf2"
  echo "    $OUT/${name}-${BOARD}.uf2  ($(wc -c < "$f") bytes)"
  FOUND=1
done < <(find "$BUILD" -type f -name '*.uf2' -print0)

if [ "$FOUND" -eq 0 ]; then
  echo "    未生成 UF2（该目标可能只生成 .elf/.hex）" >&2
else
  echo "==> 烧录: 按住 BOOT + RESET，先松 RESET 再松 BOOT，进入 UF2 磁盘后拷贝对应 .uf2 文件。"
fi
