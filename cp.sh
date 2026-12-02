#!/usr/bin/env bash
# ./build.sh rgb          # WS2812B RGB 示例
# ./build.sh all          # 两个 PIO-USB 示例一起编
# ./build.sh blink        # 官方示例

# Wait for the RP2350 BOOTSEL drive on E:, copy a UF2, then wait for it to
# disconnect. Pass a UF2 path to select a specific build; otherwise use the
# most recently modified UF2 in out/.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"

if [ "$#" -gt 1 ]; then
    printf 'Usage: %s [path/to/firmware.uf2]\n' "$0" >&2
    exit 2
fi

if [ "$#" -eq 1 ]; then
    firmware="$1"
else
    firmware=""
    for candidate in "$ROOT"/out/*.uf2; do
        [ -f "$candidate" ] || continue
        if [ -z "$firmware" ] || [ "$candidate" -nt "$firmware" ]; then
            firmware="$candidate"
        fi
    done
fi

if [ -z "$firmware" ] || [ ! -f "$firmware" ]; then
    printf 'UF2 file not found. Build firmware first or pass its path as an argument.\n' >&2
    exit 1
fi

printf 'Using firmware: %s\n' "$firmware"
printf 'Waiting for drive E, checking every 2 seconds (Ctrl+C to stop)...\n'
while [ ! -d /e/ ]; do
    sleep 2
done

if ! cp "$firmware" /e/flash.uf2; then
    printf 'Copy failed.\n' >&2
    exit 1
fi

printf 'Firmware copied at %s. Waiting for drive E to disconnect.\n' "$(date +%H:%M:%S)"
while [ -d /e/ ]; do
    sleep 1
done
printf 'Drive E disconnected.\n'
