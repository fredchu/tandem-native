#!/bin/sh
set -eu
cd "$(dirname "$0")"
case "${1:-}" in
  --fault) shift; exec ./fault.sh "$@";;
  --check) ./fault.sh --check; exec node check.mjs;;
esac
tools=$PWD
source="$HOME/dev/tandem-reader"
port=${PORT:-18768}
case "$port" in *[!0-9]*) exit 2;; esac
mkdir -p "../../build/demo-$port"
cd "../../build/demo-$port"
python3 -B "$tools/fixtures.py"
export TANDEM_DATA="$PWD/state" TANDEM_CONFIG="$PWD/demo.yaml" HOST=127.0.0.1 PORT="$port"
unset TANDEM_BACKUP TANDEM_CF_PORT TANDEM_PASSWORD HARDCOVER_TOKEN
exec node --experimental-strip-types "$source/server/main.ts"
