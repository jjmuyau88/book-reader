#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WEB_DIR="${ROOT_DIR}/web"
OUT_DIR="${ROOT_DIR}/build/BookReader-PWA"
ZIP_PATH="${ROOT_DIR}/build/BookReader-PWA.zip"
JSC_BIN="/System/Library/Frameworks/JavaScriptCore.framework/Versions/A/Helpers/jsc"

echo "============================================================"
echo "  Book Reader — Standalone Offline Web App (iPhone & iPad)"
echo "============================================================"
echo ""

if [[ ! -d "${WEB_DIR}" ]]; then
    echo "Error: web/ directory not found at ${WEB_DIR}" >&2
    exit 1
fi

# 1. Validate manifest JSON and service worker asset list.
python3 - "${WEB_DIR}" <<'PY'
import json, re, sys
from pathlib import Path

web = Path(sys.argv[1])
manifest_path = web / "manifest.webmanifest"
manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
for key in ("name", "start_url", "display", "icons"):
    assert key in manifest, f"manifest.webmanifest missing '{key}'"

for icon in manifest["icons"]:
    src = icon["src"].lstrip("./")
    assert (web / src).is_file(), f"Missing manifest icon: {src}"

sw_text = (web / "sw.js").read_text(encoding="utf-8")
assets_block = re.search(r"const\s+ASSETS\s*=\s*\[(.*?)\];", sw_text, re.S)
assert assets_block, "Could not parse ASSETS array in sw.js"
for rel in re.findall(r'"([^"]+)"', assets_block.group(1)):
    if rel == "./":
        continue
    clean = rel.lstrip("./")
    assert (web / clean).is_file(), f"Missing sw.js cached asset: {clean}"

print("Validated manifest.webmanifest and sw.js offline asset list.")
PY

# 2. Syntax-check JavaScript using macOS WebKit JavaScriptCore (same engine as iOS Safari).
if [[ -x "${JSC_BIN}" ]]; then
    "${JSC_BIN}" -e 'checkModuleSyntax(read(arguments[0])); checkScriptSyntax(read(arguments[1]));' -- "${WEB_DIR}/app.js" "${WEB_DIR}/sw.js"
    echo "Validated app.js and sw.js syntax with WebKit JavaScriptCore."
fi

# 3. Assemble clean static bundle in build/BookReader-PWA.
rm -rf "${OUT_DIR}" "${ZIP_PATH}"
mkdir -p "${OUT_DIR}"
cp -R "${WEB_DIR}/." "${OUT_DIR}/"

# GitHub Pages: skip Jekyll so dotfiles/folders are served as-is.
touch "${OUT_DIR}/.nojekyll"

# Cloudflare Pages / Netlify headers: ensure sw.js never gets stuck in CDN cache.
cat > "${OUT_DIR}/_headers" <<'EOF'
/sw.js
  Cache-Control: no-cache

/manifest.webmanifest
  Content-Type: application/manifest+json; charset=utf-8
  Cache-Control: no-cache

/vendor/*.mjs
  Content-Type: application/javascript; charset=utf-8
  Cache-Control: public, max-age=31536000, immutable
EOF

# 4. Create drag-and-drop zip archive.
(
    cd "${OUT_DIR}"
    zip -rq "${ZIP_PATH}" .
)

BUNDLE_SIZE="$(du -sh "${OUT_DIR}" | awk '{print $1}')"
ZIP_SIZE="$(du -sh "${ZIP_PATH}" | awk '{print $1}')"

echo ""
echo "Built standalone offline PWA successfully!"
echo "  Folder: ${OUT_DIR} (${BUNDLE_SIZE})"
echo "  Zip:    ${ZIP_PATH} (${ZIP_SIZE})"
echo ""
echo "How to install permanently on iPhone & iPad (Free, No Xcode, Never Expires):"
echo "  1. Host the folder on any free static HTTPS host:"
echo "     • Netlify Drop:     Open https://app.netlify.com/drop and drag"
echo "                         build/BookReader-PWA (instant free HTTPS link)"
echo "     • Cloudflare Pages: Upload build/BookReader-PWA.zip in Direct Upload"
echo "     • GitHub Pages:     Push this repo to GitHub & enable Pages (workflow included)"
echo "  2. Open your HTTPS link once in Safari on your iPhone and/or iPad."
echo "  3. Tap Share -> Add to Home Screen -> Add."
echo "  4. Launch from your Home Screen — works 100% offline, never expires!"
