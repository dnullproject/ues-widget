#!/usr/bin/env bash
# Build face/bin/aurora.prg for each device (default: all in manifest.xml).
# Needs `monkeyc` on PATH and the device files in ~/.Garmin/ConnectIQ/Devices.
# Signing key: $CIQ_DEVELOPER_KEY_B64 (base64 DER) if set, else a throwaway key (the .prg works for sideloading).
# $UES_API_KEY (just face-prg-personal) is baked into the app: sideloaded apps get no settings from the phone.
set -euo pipefail
cd "$(dirname "$0")"
out="$PWD/bin"
export PATH="$HOME/.Garmin/ConnectIQ/Sdks/$(ls "$HOME/.Garmin/ConnectIQ/Sdks" | sort -V | tail -1)/bin:$PATH"
# Build from a temp copy so a baked key never touches the checkout.
src=$(mktemp -d); cp -r manifest.xml monkey.jungle resources source "$src"
key=$(mktemp --suffix=.der); trap 'rm -rf "$src" "$key"' EXIT
if [ -n "${UES_API_KEY:-}" ]; then
  python3 - "$src/resources/properties.xml" <<'PY'
import sys, xml.sax.saxutils as x, os
p = sys.argv[1]; s = open(p).read()
open(p, "w").write(s.replace('<property id="apiKey" type="string"></property>',
    '<property id="apiKey" type="string">' + x.escape(os.environ["UES_API_KEY"]) + '</property>'))
PY
fi
cd "$src"
devices=("$@")
[ ${#devices[@]} -gt 0 ] || mapfile -t devices < <(grep -o 'product id="[^"]*"' manifest.xml | cut -d'"' -f2)
if [ -n "${CIQ_DEVELOPER_KEY_B64:-}" ]; then
  echo "$CIQ_DEVELOPER_KEY_B64" | base64 -d > "$key"
else
  openssl genrsa 4096 2>/dev/null | openssl pkcs8 -topk8 -inform PEM -outform DER -nocrypt -out "$key"
fi
mkdir -p "$out"
for d in "${devices[@]}"; do
  monkeyc -d "$d" -f monkey.jungle -o "$out/aurora.prg" -y "$key" -w
done
