#!/bin/sh
set -eu
cd "$(dirname "$0")"
export SCENES="$(python3 -B -c 'import runpy,json,pathlib; print(json.dumps(runpy.run_path(str(pathlib.Path.home()/"dev/tandem-reader-ios/Tools/demo-server/generate.py"))["SCENES"],ensure_ascii=False))')"
exec node server.mjs "$@"
