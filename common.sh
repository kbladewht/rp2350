#!/usr/bin/env bash
# RP2350-USB-A USB 测试：烧录 + 串口验证 / USB CDC / PIO-USB 主机
# 在 MSYS2 UCRT64 中运行： ./common.sh [mode] [options]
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
Usage: ./common.sh [mode] [options]

Modes (default: serial):
  serial    Test native USB CDC: flash hello_usb, PASS if "Hello, world!" is received
  device    Flash the combined firmware (native CDC device + PIO-USB host)
  host      Flash the combined firmware and print PIO-USB HID reports
  dfu       Send the CDC command to enter RP2350 BOOTSEL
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
  ./common.sh serial
  ./common.sh host --monitor
  ./common.sh dfu --port COM131
  ./common.sh device --no-build
  ./common.sh monitor --port COM12
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    serial|device|host|dfu|monitor|flash) MODE="$1"; shift ;;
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

# ---- 烧录交给 cp.sh ----
flash_uf2() {
  "$ROOT/cp.sh" "$1" --timeout "$TIMEOUT"
}

# ---- 串口 ----
list_ports() {
  powershell.exe -NoProfile -Command 'Get-PnpDevice -Class Ports -ErrorAction SilentlyContinue | Where-Object { $_.Status -eq "OK" } | ForEach-Object { $id = $_.InstanceId; $name = $_.FriendlyName; if ($id -match "VID_2E8A|VID_CAFE" -or $name -match "Pico|RP2350|USB Serial Device|qmk_pico|TinyUSB") { if ($name -match "(COM[0-9]+)") { $Matches[1] } } }' | tr -d '\r' | sort -u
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
  powershell.exe -NoProfile -Command "\$s=New-Object System.IO.Ports.SerialPort('$port',115200); \$s.ReadTimeout=200; \$s.DtrEnable=\$true; \$s.Open(); \$end=(Get-Date).AddSeconds($secs); while((Get-Date) -lt \$end){ if(\$s.BytesToRead -gt 0){ Write-Host -NoNewline \$s.ReadExisting() }; Start-Sleep -Milliseconds 50 }; \$s.Close()" | tr -d '\r'
}

monitor_serial() {
  local port="$1"
  echo "==> Monitoring $port @115200, Ctrl+C to exit"
  powershell.exe -NoProfile -Command "\$s=New-Object System.IO.Ports.SerialPort('$port',115200); \$s.ReadTimeout=200; \$s.DtrEnable=\$true; \$s.Open(); while(\$true){ if(\$s.BytesToRead -gt 0){ Write-Host -NoNewline \$s.ReadExisting() }; Start-Sleep -Milliseconds 50 }"
}

request_dfu() {
  local port="$1"
  echo "==> Sending dfu command to $port"
  powershell.exe -NoProfile -Command "\$ErrorActionPreference='Stop'; \$s=New-Object System.IO.Ports.SerialPort('$port',115200); \$s.DtrEnable=\$true; \$s.Open(); \$s.WriteLine('dfu'); Start-Sleep -Milliseconds 100; \$s.Close()"
  echo "==> Command sent; the board should reappear as an RP2350 UF2 drive"
}

# ---- 编译并烧录 ----
build_and_flash() {
  local src="" target="" name="" file build_dir=""
  case "$1" in
    serial)
      src="$ROOT/pico-examples"; target="hello_usb"; name="hello_usb" ;;
    device|host)
      src="$ROOT/pico_2350_qmk"; target="usb_device"; name="usb_device"; build_dir="qmk_pico" ;;
    custom)
      name="$TARGET_OPT"; target="$TARGET_OPT" ;;
  esac

  if [ "$NO_BUILD" -eq 1 ]; then
    file="$OUT/${name}-pico2.uf2"
  else
    "$BUILD_SH" --src "$src" --target "$target" --build-dir "${build_dir:-$name}"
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
==> Combined USB firmware flashed.
    The native USB port appears as the qmk_pico CDC device.
    The PIO-USB port is configured as a HID host; use host mode to monitor reports.
EOF
    [ "$MONITOR" -eq 1 ] && monitor_serial "$(resolve_port)"
    ;;
  host)
    if [ -n "$UF2" ]; then flash_uf2 "$UF2"; else build_and_flash host; fi
    PORT="$(resolve_port)"
    cat <<'EOF'
==> PIO-USB host mode flashed.
    Connect a USB mouse/keyboard to the board USB-A port (PIO USB), then use the device.
    HID reports are printed on the native USB CDC serial port; use --monitor to view them.
    For low-speed devices or hot-plug issues, R13 on the board may need to be removed.
EOF
    [ "$MONITOR" -eq 1 ] && monitor_serial "$PORT"
    ;;
  dfu)
PORT="$(resolve_port)"
request_dfu "$PORT"
;;
  monitor)
    monitor_serial "$(resolve_port)"
    ;;
  flash)
    [ -n "$UF2" ] || [ -n "$TARGET_OPT" ] || { echo "ERROR: flash mode needs --uf2 or --target" >&2; exit 2; }
    if [ -n "$UF2" ]; then flash_uf2 "$UF2"; else build_and_flash custom; fi
    ;;
esac
