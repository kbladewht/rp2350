#!/usr/bin/env bash
# 测试 waveshare usb_device.c：原生 USB CDC 输出 + PIO-USB HID 鼠标枚举。
# MSYS2 UCRT64: ./test_usb_device.sh [options]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BUILD_SH="$ROOT/build.sh"
OUT="$ROOT/out"
TEST_PROJECT="$ROOT/tests/usb_device"

TIMEOUT=30
PORT=""
NO_BUILD=0
CHECK_ONLY=0
UF2=""
MONITOR=0

usage() {
  cat <<'EOF'
Usage: ./test_usb_device.sh [options]

Builds/flashes examples/usb_device/usb_device.c, then checks:
  1) native USB CDC prints "hello!"
  2) PIO-USB port enumerates as a HID device (VID_CAFE)

Options:
  --port COMx       specify the native USB serial port
  --timeout N       seconds to wait for UF2 drive and HID device, default 30
  --uf2 PATH        use an existing UF2 file
  --no-build        skip build, use out/usb_device-pico2.uf2
  --check-only      skip build/flash, run the checks only
  --monitor         open serial monitor at the end
  -h, --help        show this help

Examples:
  ./test_usb_device.sh
  ./test_usb_device.sh --no-build
  ./test_usb_device.sh --check-only --port COM12
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --port) PORT="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --uf2) UF2="$2"; shift 2 ;;
    --no-build) NO_BUILD=1; shift ;;
    --check-only) CHECK_ONLY=1; shift ;;
    --monitor) MONITOR=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# ---- 烧录交给 cp.sh ----
flash_uf2() {
  "$ROOT/cp.sh" "$1" --timeout "$TIMEOUT"
}

list_ports() {
  powershell.exe -NoProfile -Command 'Get-PnpDevice -Class Ports -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "OK" } | ForEach-Object { $id = $_.InstanceId; $name = $_.FriendlyName; if ($id -match "VID_2E8A" -or $name -match "Pico|RP2350|USB Serial Device") { if ($name -match "(COM[0-9]+)") { $Matches[1] } } }' | tr -d '\r' | sort -u
}

resolve_port() {
  if [ -n "$PORT" ]; then echo "$PORT"; return 0; fi
  local ports count
  ports="$(list_ports)"
  count="$(echo "$ports" | grep -c . || true)"
  if [ "$count" -eq 1 ]; then echo "$ports" | grep .; return 0; fi
  if [ "$count" -gt 1 ]; then
    echo "ERROR: multiple serial ports found:" >&2
    echo "$ports" >&2
    echo "Use --port COMx" >&2
    return 1
  fi
  echo "ERROR: no serial port found, check the native USB cable or use --port COMx" >&2
  return 1
}

capture_serial() {
  local port="$1" secs="$2"
  powershell.exe -NoProfile -Command "\$s=New-Object System.IO.Ports.SerialPort('$port',115200); \$s.ReadTimeout=200; \$s.Open(); \$end=(Get-Date).AddSeconds($secs); while((Get-Date) -lt \$end){ if(\$s.BytesToRead -gt 0){ Write-Host -NoNewline \$s.ReadExisting() }; Start-Sleep -Milliseconds 50 }; \$s.Close()" | tr -d '\r'
}

hid_devices() {
  powershell.exe -NoProfile -Command 'Get-PnpDevice -Class HIDClass -ErrorAction SilentlyContinue | ForEach-Object { if ($_.InstanceId -match "VID_CAFE" -or $_.FriendlyName -match "Pico PIO USB") { $_.FriendlyName } }' | tr -d '\r' | sort -u
}

monitor_serial() {
  local port="$1"
  echo "==> Monitoring $port @115200, Ctrl+C to exit"
  powershell.exe -NoProfile -Command "\$s=New-Object System.IO.Ports.SerialPort('$port',115200); \$s.ReadTimeout=200; \$s.Open(); while(\$true){ if(\$s.BytesToRead -gt 0){ Write-Host -NoNewline \$s.ReadExisting() }; Start-Sleep -Milliseconds 50 }"
}

# ---- build / flash ----
if [ "$CHECK_ONLY" -eq 0 ]; then
  if [ -n "$UF2" ]; then
    flash_uf2 "$UF2"
  else
    file="$OUT/usb_device-pico2.uf2"
    [ "$NO_BUILD" -eq 1 ] || "$BUILD_SH" --src "$TEST_PROJECT" --target usb_device --build-dir usb_device_test
    [ -f "$file" ] || { echo "ERROR: $file not found" >&2; exit 1; }
    flash_uf2 "$file"
  fi
fi

# ---- check 1: native USB CDC ----
echo "==> Checking native USB CDC..."
PORT="$(resolve_port)"
CAPTURED="$(capture_serial "$PORT" 4)"
printf '%s\n' "$CAPTURED" | tail -10
if printf '%s' "$CAPTURED" | grep -qi 'hello'; then
  echo "==> PASS: native USB CDC (hello!)"
else
  echo "==> FAIL: no 'hello!' on $PORT" >&2
fi

# ---- check 2: PIO-USB HID device ----
echo "==> Checking PIO-USB HID device (plug the board USB-A port into a PC)..."
HID=""
for i in $(seq 1 "$TIMEOUT"); do
  HID="$(hid_devices || true)"
  if [ -n "$(echo "$HID" | grep . || true)" ]; then break; fi
  sleep 1
done
if [ -n "$(echo "$HID" | grep . || true)" ]; then
  echo "$HID" | grep . | sed 's/^/    /'
  echo "==> PASS: PIO-USB HID device enumerated"
else
  echo "==> FAIL: no VID_CAFE HID device found" >&2
fi

[ "$MONITOR" -eq 1 ] && monitor_serial "$PORT"
