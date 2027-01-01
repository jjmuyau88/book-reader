#!/usr/bin/env bash
set -euo pipefail
ROOT_DIR="$(cd "$(dirname "$0")" && pwd)"
cd "${ROOT_DIR}"
STATUS=0
./scripts/build_pwa.sh "$@" || STATUS=$?
if [[ "${STATUS}" -eq 0 && -d "${ROOT_DIR}/build/BookReader-PWA" ]]; then
    open -R "${ROOT_DIR}/build/BookReader-PWA" >/dev/null 2>&1 || true
fi
echo ""
read -r -p "Press Enter to close this window..."
exit "${STATUS}"
