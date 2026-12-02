#!/usr/bin/env bash
# RP2350-USB-A USB 测试：烧录 + 串口验证 / PIO-USB 设备 / PIO-USB 主机
# 在 MSYS2 UCRT64 中运行： ./test_usb.sh [mode] [options]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
BUILD_SH="$ROOT/build.sh"
OUT="$ROOT/out"

MODE="serial"
PORT=""
TIMEOUT=60
NO_BUILD=0
MONITOR=0
UF2=""
TARGET_OPT=""

usage() {
  cat <<'EOF'
Usage: ./test_usb.sh [mode] [options]

Modes (default: serial):
  serial    Test native USB CDC: flash hello_usb, PASS if "Hello, world!" is received
  device    Test PIO-USB device: flash usb_device, host cursor moves every 0.5s
  host      Test PIO-USB host: flash host_hid_to_device_cdc, print HID reports
  monitor   Open the serial monitor only
  flash     Flash only, use with --uf2 or --target

Options:
  --port COMx      specify the serial port (auto-detect if omitted)
  --timeout N      seconds to wait for the UF2 drive, default 60
  --target NAME    any target supported by build.sh
  --uf2 PATH       use an existing UF2 file
  --no-build       skip build, use the existing UF2 in out/
  --monitor        keep the serial monitor open after verification
  -h, --help       show this help

Examples:
  ./test_usb.sh serial
  ./test_usb.sh host --monitor
  ./test_usb.sh device --no-build
  ./test_usb.sh monitor --port COM12
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    serial|device|host|monitor|flash) MODE="$1"; shift ;;
    --port) PORT="$2"; shift 2 ;;
    --timeout) TIMEOUT="$2"; shift 2 ;;
    --target) TARGET_OPT="$2"; shift 2 ;;
    --uf2) UF2="$2"; shift 2 ;;
    --no-build) NO_BUILD=1; shift ;;
    --monitor) MONITOR=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "ERROR: unknown argument: $1" >&2; usage >&2; exit 2 ;;
  esac
done

# ---- UF2 磁盘 ----
find_uf2_drive() {
  local d
  for d in /[a-z]; do
    [ -f "$d/INFO_UF2.TXT" ] && { echo "$d"; return 0; }
  done
  return 1
}

wait_uf2_drive() {
  local i d
  echo "==> Waiting for the RPI-RP2 / RP2350 UF2 drive (hold BOOT + RESET, release RESET first, then BOOT)..."
  for i in $(seq 1 "$TIMEOUT"); do
    if d="$(find_uf2_drive)"; then
      echo "==> UF2 drive found: $d"
      UF2_DRIVE="$d"
      return 0
    fi
    sleep 1
  done
  echo "ERROR: no UF2 drive found within ${TIMEOUT}s" >&2
  return 1
}

flash_uf2() {
  local file="$1" d
  wait_uf2_drive
  d="$UF2_DRIVE"
  cp -f "$file" "$d/"
  echo "==> Flashed $(basename "$file"), waiting for reboot..."
  for i in $(seq 1 30); do
    find_uf2_drive >/dev/null 2>&1 || break
    sleep 1
  done
}

# ---- 串口 ----
list_ports() {
  powershell.exe -NoProfile -Command 'Get-PnpDevice -Class Ports -ErrorAction SilentlyContinue | ForEach-Object { if ($_.FriendlyName -match "(COM[0-9]+)") { $Matches[1] } }' | tr -d '\r' | sort -u
}

resolve_port() {
  if [ -n "$PORT" ]; then echo "$PORT"; return 0; fi
  local ports count
  ports="$(list_ports)"
  count="$(echo "$ports" | grep -c . || true)"
  if [ "$count" -eq 1 ]; then
    echo "$ports" | grep .
    return 0
  fi
  if [ "$count" -gt 1 ]; then
    echo "ERROR: multiple serial ports found:" >&2
    echo "$ports" >&2
    echo "Use --port COMx" >&2
    return 1
  fi
  echo "ERROR: no serial port found, check the USB cable or use --port COMx" >&2
  return 1
}

capture_serial() {
  local port="$1" secs="$2"
  powershell.exe -NoProfile -Command "\$s=New-Object System.IO.Ports.SerialPort('$port',115200); \$s.ReadTimeout=200; \$s.Open(); \$end=(Get-Date).AddSeconds($secs); while((Get-Date) -lt \$end){ if(\$s.BytesToRead -gt 0){ Write-Host -NoNewline \$s.ReadExisting() }; Start-Sleep -Milliseconds 50 }; \$s.Close()" | tr -d '\r'
}

monitor_serial() {
  local port="$1"
  echo "==> Monitoring $port @115200, Ctrl+C to exit"
  powershell.exe -NoProfile -Command "\$s=New-Object System.IO.Ports.SerialPort('$port',115200); \$s.ReadTimeout=200; \$s.Open(); while(\$true){ if(\$s.BytesToRead -gt 0){ Write-Host -NoNewline \$s.ReadExisting() }; Start-Sleep -Milliseconds 50 }"
}

# ---- 编译并烧录 ----
build_and_flash() {
  local src="" target="" name="" file
  case "$1" in
    serial)
      src="$ROOT/pico-examples/hello_world/usb"; target="hello_usb"; name="hello_usb" ;;
    device)
      src="$ROOT/waveshare/RP2350-USB-A/RP2350-USB-A/examples"; target="usb_device"; name="usb_device" ;;
    host)
      src="$ROOT/waveshare/RP2350-USB-A/RP2350-USB-A/examples"; target="host_hid_to_device_cdc"; name="host_hid_to_device_cdc" ;;
    custom)
      name="$TARGET_OPT"; target="$TARGET_OPT" ;;
  esac

  if [ "$NO_BUILD" -eq 1 ]; then
    file="$OUT/${name}-pico2.uf2"
  else
    "$BUILD_SH" --src "$src" --target "$target" --build-dir "$name"
    file="$OUT/${name}-pico2.uf2"
  fi
  [ -f "$file" ] || { echo "ERROR: $file not found" >&2; return 1; }
  flash_uf2 "$file"
}

# ---- 各模式 ----
case "$MODE" in
  serial)
    if [ -n "$UF2" ]; then
      flash_uf2 "$UF2"
    else
      build_and_flash serial
    fi
    PORT="$(resolve_port)"
    echo "==> Reading $PORT for 6 seconds..."
    CAPTURED="$(capture_serial "$PORT" 6)"
    printf '%s\n' "$CAPTURED" | tail -20
    if printf '%s' "$CAPTURED" | grep -qi 'Hello, world'; then
      echo "==> PASS: native USB CDC is working"
    else
      echo "==> FAIL: 'Hello, world!' not received, check the USB cable / serial port / driver" >&2
    fi
    [ "$MONITOR" -eq 1 ] && monitor_serial "$PORT"
    ;;
  device)
    if [ -n "$UF2" ]; then flash_uf2 "$UF2"; else build_and_flash device; fi
    cat <<'EOF'
==> PIO-USB device mode flashed.
    Connect the board USB-A port (PIO USB) to a PC; the cursor should move every 0.5s.
    The native USB port is only used for stdio in this test.
EOF
    [ "$MONITOR" -eq 1 ] && monitor_serial "$(resolve_port)"
    ;;
  host)
    if [ -n "$UF2" ]; then flash_uf2 "$UF2"; else build_and_flash host; fi
    PORT="$(resolve_port)"
    cat <<'EOF'
==> PIO-USB host mode flashed.
    Connect a USB mouse/keyboard to the board USB-A port (PIO USB), then use the device.
    For low-speed devices or hot-plug issues, R13 on the board may need to be removed.
EOF
    [ "$MONITOR" -eq 1 ] && monitor_serial "$PORT"
    ;;
  monitor)
    monitor_serial "$(resolve_port)"
    ;;
  flash)
    [ -n "$UF2" ] || [ -n "$TARGET_OPT" ] || { echo "ERROR: flash mode needs --uf2 or --target" >&2; exit 2; }
    if [ -n "$UF2" ]; then flash_uf2 "$UF2"; else build_and_flash custom; fi
    ;;
esac
