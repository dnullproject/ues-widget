#!/usr/bin/env bash
# Package face/bin/aurora.iq for a Connect IQ Store (beta) upload. No API key inside: it is set in Garmin Connect.
# Every version must be signed with the same developer key: $CIQ_DEVELOPER_KEY_B64 (base64 DER, GitHub secret)
# or ~/.Garmin/keys/aurora_developer_key.der. Bump version= in manifest.xml before each upload.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="$HOME/.Garmin/ConnectIQ/Sdks/$(ls "$HOME/.Garmin/ConnectIQ/Sdks" | sort -V | tail -1)/bin:$PATH"
key=$(mktemp --suffix=.der); trap 'rm -f "$key"' EXIT
if [ -n "${CIQ_DEVELOPER_KEY_B64:-}" ]; then
  echo "$CIQ_DEVELOPER_KEY_B64" | base64 -d > "$key"
elif [ -f "$HOME/.Garmin/keys/aurora_developer_key.der" ]; then
  cp "$HOME/.Garmin/keys/aurora_developer_key.der" "$key"
else
  echo "no developer key: the Store needs the same key for every version" >&2; exit 1
fi
mkdir -p bin
monkeyc -e -r -f monkey.jungle -o bin/aurora.iq -y "$key" -w
echo "packaged: $PWD/bin/aurora.iq ($(grep -o '<iq:application[^>]*' manifest.xml | grep -o 'version="[^"]*"'))"
