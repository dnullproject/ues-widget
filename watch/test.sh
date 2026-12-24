#!/usr/bin/env bash
# Build the unit-test .prg and run it in the headless simulator. Needs `monkeyc` on PATH, device files and docker.
set -euo pipefail
cd "$(dirname "$0")"
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT
cp -r manifest.xml monkey.jungle resources source "$tmp"
echo "const BUILD = \"test\";" > "$tmp/source/BuildInfo.mc"
openssl genrsa 4096 2>/dev/null | openssl pkcs8 -topk8 -inform PEM -outform DER -nocrypt -out "$tmp/key.der"
monkeyc -d fenix847mm -f "$tmp/monkey.jungle" -o "$tmp/test.prg" -y "$tmp/key.der" -w --unit-test
../sim/test.sh "$tmp/test.prg" fenix847mm
