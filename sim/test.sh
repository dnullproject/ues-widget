#!/usr/bin/env bash
# Run the (:test) functions of a .prg built with `monkeyc --unit-test` in the headless simulator (see shot.sh).
# Usage: sim/test.sh <file.prg> [device=fenix847mm]   — exits non-zero unless the run prints PASSED.
set -euo pipefail
prg=$(realpath "$1"); dev=${2:-fenix847mm}
here=$(cd "$(dirname "$0")" && pwd)
sdk=$(ls -d "$HOME"/.Garmin/ConnectIQ/Sdks/*/ | sort -V | tail -1)
docker image inspect ues-ciq-sim >/dev/null 2>&1 || docker build -q -t ues-ciq-sim "$here" >/dev/null
tmp=$(mktemp -d); trap 'rm -rf "$tmp"' EXIT; cp "$prg" "$tmp/app.prg"
docker run --rm -e HOME=/root -v "$HOME/.Garmin:/root/.Garmin" -v "$tmp:/out" ues-ciq-sim bash -c "
  Xvfb :77 -screen 0 1280x1000x24 >/dev/null 2>&1 & sleep 2; export DISPLAY=:77
  /root/.Garmin/ConnectIQ/Sdks/$(basename "$sdk")/bin/simulator >/out/sim.log 2>&1 & sleep 8
  timeout 180 /root/.Garmin/ConnectIQ/Sdks/$(basename "$sdk")/bin/monkeydo /out/app.prg $dev -t >/out/run.log 2>&1
  chown -R $(id -u):$(id -g) /out /root/.Garmin" || true
cat "$tmp/run.log"
grep -q '^PASSED' "$tmp/run.log"
