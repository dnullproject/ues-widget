#!/usr/bin/env bash
# Run a .prg in the Connect IQ simulator headless (Ubuntu 22.04 container + Xvfb) and save a screenshot of the display.
# Usage: sim/shot.sh <file.prg> <out.png> [device=fenix847mm] [wait_s=20]
# Needs: docker, SDK + device files + device fonts in ~/.Garmin/ConnectIQ (connect-iq-sdk-manager device download -F).
# Why a container: the simulator bundles its own FreeType, which segfaults against Debian 12's system libraries.
set -euo pipefail
prg=$(realpath "$1"); out=$(realpath -m "$2"); dev=${3:-fenix847mm}; wait=${4:-20}
here=$(cd "$(dirname "$0")" && pwd)
sdk=$(ls -d "$HOME"/.Garmin/ConnectIQ/Sdks/*/ | sort -V | tail -1)
docker image inspect ues-ciq-sim >/dev/null 2>&1 || docker build -q -t ues-ciq-sim "$here" >/dev/null
tmp=$(mktemp -d); cp "$prg" "$tmp/app.prg"
docker run --rm -e HOME=/root -v "$HOME/.Garmin:/root/.Garmin" -v "$tmp:/out" ues-ciq-sim bash -c "
  Xvfb :77 -screen 0 1280x1000x24 >/dev/null 2>&1 & sleep 2; export DISPLAY=:77
  /root/.Garmin/ConnectIQ/Sdks/$(basename "$sdk")/bin/simulator >/out/sim.log 2>&1 & sp=\$!; sleep 8
  timeout $((wait + 15)) /root/.Garmin/ConnectIQ/Sdks/$(basename "$sdk")/bin/monkeydo /out/app.prg $dev >/out/run.log 2>&1 & sleep $wait
  kill -0 \$sp || { echo 'simulator died' >&2; tail -5 /out/sim.log >&2; exit 1; }
  import -window root -crop 500x500+111+226 /out/shot.png; chown -R $(id -u):$(id -g) /out /root/.Garmin"
cp "$tmp/shot.png" "$out"; tail -20 "$tmp/run.log" | grep -v '^$' || true; rm -rf "$tmp"
echo "screenshot: $out"
