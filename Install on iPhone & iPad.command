#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${ROOT_DIR}"
STATUS=0
./scripts/install_ipad.sh "$@" || STATUS=$?
echo ""
read -r -p "Press Enter to close this window..."
exit "${STATUS}"
