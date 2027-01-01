#!/usr/bin/env bash
set -euo pipefail


# ./build_usb_device40.sh --flash
# ./build_usb_device40.sh --flash --timeout 60
#  ./build_usb_device40.sh --clean --capture --flash
# ./build_usb_device40.sh --clean
# ./build_usb_device40.sh --flash

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

SDK="$ROOT/pico-sdk"
TC="${ARM_TOOLCHAIN_PATH:-}"
SRC="$ROOT/pico_2350_qmk"
BUILD="${PICO_BUILD_DIR:-$ROOT/build/pico_rp2040}"
OUT="$ROOT/out"
UF2="$OUT/usb_device-pico.uf2"
CLEAN=0
STARTUP_SOFT_RESET=0
FLASH=0
FLASH_TIMEOUT=60
CAPTURE=0

usage() {
  cat <<'EOF'
Usage: ./build_usb_device40.sh [options]

Options:
  --clean       remove the RP2040 CMake build directory before building
  --startup-soft-reset
                run one watchdog soft reset after USB startup
  --flash       automatically request DFU and copy the UF2 to the RP2040 drive
  --timeout N   seconds to wait for the UF2 drive, default 60
  --capture     enable raw PIO-USB packet capture over CDC
  -h, --help    show this help
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --clean) CLEAN=1; shift ;;
    --startup-soft-reset) STARTUP_SOFT_RESET=1; shift ;;
    --flash) FLASH=1; shift ;;
    --timeout) FLASH_TIMEOUT="$2"; shift 2 ;;
    --capture) CAPTURE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

if [ "$CAPTURE" -eq 1 ]; then
  UF2="$OUT/usb_device-pico-capture.uf2"
fi

request_dfu() {
  command -v powershell.exe >/dev/null 2>&1 || return 0

  local ports count
  ports="$(powershell.exe -NoProfile -Command '
Get-PnpDevice -Class Ports -ErrorAction SilentlyContinue |
  Where-Object {
    $_.Status -eq "OK" -and (
      $_.InstanceId -match "VID_2E8A|VID_CAFE" -or
      $_.FriendlyName -match "Pico|RP2040|RP2350|USB Serial Device"
    )
  } |
  ForEach-Object {
    if ($_.FriendlyName -match "(COM[0-9]+)") { $Matches[1] }
  }' | tr -d '\r' | sort -u)"
  count="$(printf '%s\n' "$ports" | grep -c . || true)"

  [ "$count" -eq 0 ] && {
    echo "==> No running-device serial port found; trying UF2 drive/BOOTSEL mode."
    return 0
  }
  [ "$count" -gt 1 ] && {
    echo "==> Multiple serial ports found; skip automatic DFU request:" >&2
    printf '%s\n' "$ports" >&2
    return 0
  }

  echo "==> Sending dfu command to $ports"
  powershell.exe -NoProfile -Command "\$ErrorActionPreference='Stop'; \$s=New-Object System.IO.Ports.SerialPort('$ports',115200); \$s.DtrEnable=\$true; \$s.Open(); \$s.WriteLine('dfu'); Start-Sleep -Milliseconds 100; \$s.Close()" || {
    echo "==> Failed to send dfu command; trying UF2 drive/BOOTSEL mode." >&2
  }
}

SDK_MAJOR="$(sed -n 's/^[[:space:]]*set(PICO_SDK_VERSION_MAJOR \([0-9][0-9]*\))$/\1/p' \
  "$SDK/pico_sdk_version.cmake" | head -1)"
SDK_MINOR="$(sed -n 's/^[[:space:]]*set(PICO_SDK_VERSION_MINOR \([0-9][0-9]*\))$/\1/p' \
  "$SDK/pico_sdk_version.cmake" | head -1)"
SDK_REVISION="$(sed -n 's/^[[:space:]]*set(PICO_SDK_VERSION_REVISION \([0-9][0-9]*\))$/\1/p' \
  "$SDK/pico_sdk_version.cmake" | head -1)"
SDK_VERSION="${SDK_MAJOR}.${SDK_MINOR}.${SDK_REVISION}"
TINYUSB_VERSION=""
if [ -f "$SDK/lib/tinyusb/src/tusb_option.h" ]; then
  TINYUSB_MAJOR="$(sed -n 's/^#define[[:space:]]\+TUSB_VERSION_MAJOR[[:space:]]\+\([0-9][0-9]*\).*$/\1/p' \
    "$SDK/lib/tinyusb/src/tusb_option.h" | head -1)"
  TINYUSB_MINOR="$(sed -n 's/^#define[[:space:]]\+TUSB_VERSION_MINOR[[:space:]]\+\([0-9][0-9]*\).*$/\1/p' \
    "$SDK/lib/tinyusb/src/tusb_option.h" | head -1)"
  TINYUSB_REVISION="$(sed -n 's/^#define[[:space:]]\+TUSB_VERSION_REVISION[[:space:]]\+\([0-9][0-9]*\).*$/\1/p' \
    "$SDK/lib/tinyusb/src/tusb_option.h" | head -1)"
  TINYUSB_VERSION="${TINYUSB_MAJOR}.${TINYUSB_MINOR}.${TINYUSB_REVISION}"
fi
if [ "$SDK_VERSION" != "2.3.1" ]; then
  echo "ERROR: Pico SDK 2.3.1 is required, found '${SDK_VERSION:-unknown}'" >&2
  exit 1
fi

to_win() {
  if command -v cygpath >/dev/null 2>&1; then cygpath -w "$1"; else printf '%s' "$1"; fi
}

find_toolchain() {
  local candidate
  if [ -n "$TC" ]; then
    [ -x "$(to_win "$TC")/bin/arm-none-eabi-gcc" ] ||
      [ -x "$TC/bin/arm-none-eabi-gcc" ] || {
        echo "ERROR: ARM toolchain not found at ARM_TOOLCHAIN_PATH=$TC" >&2
        return 1
      }
    printf '%s\n' "$TC"
    return 0
  fi

  if command -v arm-none-eabi-gcc >/dev/null 2>&1; then
    dirname "$(dirname "$(command -v arm-none-eabi-gcc)")"
    return 0
  fi

  for candidate in "$HOME/.pico-sdk/toolchain/"* "$ROOT"/arm-gnu-toolchain-* /opt/qmk; do
    [ -x "$(to_win "$candidate")/bin/arm-none-eabi-gcc" ] || [ -x "$candidate/bin/arm-none-eabi-gcc" ] || continue
    printf '%s\n' "$candidate"
    return 0
  done

  return 1
}

TC="$(find_toolchain)" || {
  echo "ERROR: arm-none-eabi-gcc not found" >&2
  exit 1
}

export PICO_SDK_PATH="$(to_win "$SDK")"
mkdir -p "$OUT"

if [ "$CLEAN" -eq 1 ]; then
  echo "==> Cleaning: $BUILD"
  rm -rf "$BUILD"
fi

echo "==> Configuring RP2040 (PICO board)"
echo "==> Pico SDK: $SDK_VERSION"
echo "==> TinyUSB: ${TINYUSB_VERSION:-unknown}"
cmake \
  -S "$(to_win "$SRC")" \
  -B "$(to_win "$BUILD")" \
  -G Ninja \
  "-DPICO_SDK_PATH=$(to_win "$SDK")" \
  "-DPICO_TOOLCHAIN_PATH=$(to_win "$TC")" \
  "-DPICO_BOARD=pico" \
  "-DPICOTOOL_FETCH_FROM_GIT_PATH=$(to_win "$ROOT/build/usb_device/_deps")" \
  "-Dpioasm_DIR=$(to_win "$ROOT/pico-sdk-tools/pioasm")" \
  "-DPICO_RP2040_STARTUP_SOFT_RESET=$([ "$STARTUP_SOFT_RESET" -eq 1 ] && echo ON || echo OFF)" \
  "-DUSB_PACKET_CAPTURE_DEBUG=$([ "$CAPTURE" -eq 1 ] && echo ON || echo OFF)" \
  "-DFETCHCONTENT_UPDATES_DISCONNECTED=ON"

echo "==> Building usb_device"
cmake --build "$(to_win "$BUILD")" --target usb_device --parallel "${JOBS:-4}"

FOUND="$(find "$BUILD" -maxdepth 2 -type f -name 'usb_device.uf2' -print -quit)"
[ -n "$FOUND" ] || { echo "ERROR: RP2040 UF2 was not generated" >&2; exit 1; }
cp -f "$FOUND" "$UF2"

echo "==> UF2 ready: $UF2"
if [ "$FLASH" -eq 1 ]; then
  request_dfu
  "$ROOT/cp.sh" "$UF2" --timeout "$FLASH_TIMEOUT"
else
  echo "==> Hold BOOT + RESET, release RESET first, then BOOT, and copy the UF2 file."
  echo "==> Or rerun with --flash to request DFU and copy automatically."
fi

