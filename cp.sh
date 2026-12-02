#!/usr/bin/env bash
# 将 UF2 拷贝到 RP2350 的 UF2 磁盘并等待重启。
# MSYS2 UCRT64: ./cp.sh [UF2_PATH] [--timeout N]
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
OUT="$ROOT/out"
TIMEOUT=60
UF2=""

usage() {
  cat <<'EOF'
Usage: ./cp.sh [UF2_PATH] [options]

Copies a UF2 file to the RP2350 USB drive. If UF2_PATH is omitted,
the newest *.uf2 file in out/ is used.

Options:
  --timeout N   seconds to wait for the UF2 drive, default 60
  -h, --help    show this help

Examples:
  ./cp.sh
  ./cp.sh out/usb_device-pico2.uf2 --timeout 30
EOF
}

while [ $# -gt 0 ]; do
  case "$1" in
    --timeout) TIMEOUT="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    -*) echo "ERROR: unknown option: $1" >&2; usage >&2; exit 2 ;;
    *) UF2="$1"; shift ;;
  esac
done

if [ -z "$UF2" ]; then
  UF2="$(find "$OUT" -maxdepth 1 -type f -name '*.uf2' -printf '%T@ %p\n' 2>/dev/null | sort -rn | head -1 | cut -d' ' -f2- || true)"
fi
[ -n "$UF2" ] || { echo "ERROR: no UF2 file found in $OUT" >&2; exit 1; }
[ -f "$UF2" ] || { echo "ERROR: $UF2 not found" >&2; exit 1; }

find_uf2_drive() {
  local letter d
  for letter in {a..z}; do
    d="$(cygpath -u "${letter}:/")" || continue
    d="${d%/}"
    [ -f "$d/INFO_UF2.TXT" ] && { echo "$d"; return 0; }
  done
  return 1
}

echo "==> Waiting for the UF2 drive (hold BOOT + RESET, release RESET first, then BOOT)..."
DRIVE=""
for i in $(seq 1 "$TIMEOUT"); do
  if DRIVE="$(find_uf2_drive)"; then break; fi
  sleep 1
done
[ -n "$DRIVE" ] || { echo "ERROR: no UF2 drive found within ${TIMEOUT}s" >&2; exit 1; }

echo "==> UF2 drive: $DRIVE"
cp -f "$UF2" "$DRIVE/"
echo "==> Flashed $(basename "$UF2")"

for i in $(seq 1 30); do
  find_uf2_drive >/dev/null 2>&1 || break
  sleep 1
done
echo "==> Done"
