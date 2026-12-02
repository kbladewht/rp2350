#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

if [ "$#" -eq 1 ] && { [ "$1" = "-h" ] || [ "$1" = "--help" ]; }; then
  exec "$ROOT/build.sh" --help
fi

"$ROOT/build.sh" \
  --src "$ROOT/tests/usb_device" \
  --target usb_device \
  --build-dir usb_device_test \
  "$@"

UF2="$ROOT/out/usb_device-pico2.uf2"
[ -s "$UF2" ] || { echo "ERROR: UF2 not generated at $UF2" >&2; exit 1; }
echo "==> UF2 ready: $UF2"
"$ROOT/cp.sh" "$UF2"