#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
PROJECT_PATH="${ROOT_DIR}/BookReader.xcodeproj"
SCHEME="BookReader"
BUILD_ROOT="${ROOT_DIR}/build/iPad"
DERIVED_DATA="${BUILD_ROOT}/DerivedData"

MODE="device" # device | ipa | simulator
TEAM_ID="${BOOKREADER_TEAM_ID:-}"
BUNDLE_ID="${BOOKREADER_BUNDLE_ID:-}"
DEVICE_ID="${BOOKREADER_DEVICE_ID:-}"
CONFIGURATION="Release"
LAUNCH_AFTER_INSTALL="true"

usage() {
    cat <<'EOF'
Book Reader — iPad Installer

Usage:
  ./scripts/install_ipad.sh [options]

Options:
  --team <TEAM_ID>        Apple Development Team ID (10-character ID from Xcode / Apple ID)
  --bundle-id <ID>        Custom bundle identifier (e.g. com.yourname.bookreader)
  --device <UDID>         Target iPad identifier (auto-detected if only one iPad is connected)
  --ipa-only              Build BookReader.ipa without installing to a connected iPad
  --simulator             Build and run on an iPad Simulator instead of a physical iPad
  --config <Debug|Release> Build configuration (default: Release)
  --no-launch             Install on iPad without auto-launching
  -h, --help              Show this help message

Examples:
  ./scripts/install_ipad.sh
  ./scripts/install_ipad.sh --team ABCDE12345 --bundle-id com.joel.bookreader
  ./scripts/install_ipad.sh --ipa-only
  ./scripts/install_ipad.sh --simulator
EOF
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --team)
            TEAM_ID="${2:-}"
            shift 2
            ;;
        --bundle-id)
            BUNDLE_ID="${2:-}"
            shift 2
            ;;
        --device)
            DEVICE_ID="${2:-}"
            shift 2
            ;;
        --ipa-only)
            MODE="ipa"
            shift
            ;;
        --simulator)
            MODE="simulator"
            shift
            ;;
        --config)
            CONFIGURATION="${2:-Release}"
            shift 2
            ;;
        --no-launch)
            LAUNCH_AFTER_INSTALL="false"
            shift
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown option: $1" >&2
            usage
            exit 1
            ;;
    esac
done

echo "=================================================="
echo "  Book Reader — iPad Installer"
echo "=================================================="
echo ""

# 1. Verify full Xcode installation (iPhoneOS SDK is required for iPad builds).
DEVELOPER_DIR="$(xcode-select -p 2>/dev/null || true)"
if [[ "${DEVELOPER_DIR}" != *".app/Contents/Developer" ]]; then
    if [[ -d "/Applications/Xcode.app/Contents/Developer" ]]; then
        echo "Xcode.app is installed at /Applications/Xcode.app, but xcode-select points to:"
        echo "  ${DEVELOPER_DIR:-<none>}"
        echo ""
        echo "Run this once to activate Xcode, then re-run this installer:"
        echo "  sudo xcode-select -s /Applications/Xcode.app/Contents/Developer"
        exit 1
    else
        echo "Xcode is required to build and sign native iPadOS apps (iPhoneOS SDK)."
        echo "This Mac currently only has macOS Command Line Tools installed."
        echo ""
        echo "One-time setup (free — no paid Apple Developer account needed):"
        echo "  1. Install Xcode from the Mac App Store (or developer.apple.com/xcode)."
        echo "  2. Open Xcode once to finish installing the iOS / iPadOS platform SDK."
        echo "  3. In Xcode → Settings → Accounts, sign in with your Apple ID."
        echo "  4. Connect your iPad via USB (and enable Developer Mode on iPad:"
        echo "     Settings → Privacy & Security → Developer Mode)."
        echo "  5. Re-run this installer:"
        echo "     ./scripts/install_ipad.sh"
        echo ""
        echo "Opening the Mac App Store Xcode page? Run:"
        echo "  open \"macappstore://apps.apple.com/app/id497799835\""
        exit 1
    fi
fi

if ! xcrun --sdk iphoneos --show-sdk-path >/dev/null 2>&1; then
    echo "Xcode is installed, but the iOS / iPadOS SDK is not downloaded yet."
    echo "Open Xcode → Settings → Components (or Platforms) and install iOS."
    exit 1
fi

echo "Using Xcode: $(xcodebuild -version | tr '\n' ' ')"
echo "iOS SDK:     $(xcrun --sdk iphoneos --show-sdk-version)"
echo ""

mkdir -p "${BUILD_ROOT}"

# 2. Simulator mode (no code signing required).
if [[ "${MODE}" == "simulator" ]]; then
    echo "Locating an available iPad Simulator..."
    SIM_UDID="$(python3 - <<'PY'
import json, subprocess, sys
out = subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "--json"], text=True)
data = json.loads(out)
booted = []
ipads = []
for runtime, devices in data.get("devices", {}).items():
    if "iOS" not in runtime:
        continue
    for d in devices:
        if not d.get("isAvailable", False):
            continue
        if "iPad" in d.get("name", ""):
            if d.get("state") == "Booted":
                booted.append(d["udid"])
            ipads.append(d["udid"])
if booted:
    print(booted[0])
elif ipads:
    print(ipads[0])
PY
)"
    if [[ -z "${SIM_UDID}" ]]; then
        echo "No available iPad Simulator found. Install an iOS Simulator runtime in Xcode → Settings → Components."
        exit 1
    fi

    echo "Booting iPad Simulator (${SIM_UDID})..."
    xcrun simctl boot "${SIM_UDID}" >/dev/null 2>&1 || true
    open -a Simulator

    echo "Building BookReader for iPad Simulator..."
    xcodebuild \
        -project "${PROJECT_PATH}" \
        -scheme "${SCHEME}" \
        -configuration Debug \
        -destination "platform=iOS Simulator,id=${SIM_UDID}" \
        -derivedDataPath "${DERIVED_DATA}" \
        build

    APP_PATH="${DERIVED_DATA}/Build/Products/Debug-iphonesimulator/BookReader.app"
    echo "Installing onto iPad Simulator..."
    xcrun simctl install "${SIM_UDID}" "${APP_PATH}"
    xcrun simctl launch "${SIM_UDID}" "com.bookreader.app"
    echo "Done! Book Reader is now running on the iPad Simulator."
    exit 0
fi

# 3. Auto-detect Apple Development Team if not passed via --team.
TEAM_SOURCE=""
if [[ -z "${TEAM_ID}" ]]; then
    TEAM_ID="$(security find-identity -v -p codesigning 2>/dev/null | python3 -c '
import re, sys
text = sys.stdin.read()
matches = re.findall(r"Apple Development:.*?\(([A-Z0-9]{10})\)", text)
if not matches:
    matches = re.findall(r"\(([A-Z0-9]{10})\)", text)
if matches:
    print(matches[0])
' || true)"
    if [[ -n "${TEAM_ID}" ]]; then
        TEAM_SOURCE="Keychain"
    fi
fi

# Fallback: read the Apple Team ID directly from Xcode Accounts preferences
# (handles first-time installs before Xcode has created a Keychain certificate).
if [[ -z "${TEAM_ID}" ]]; then
    TEAM_INFO="$(defaults export com.apple.dt.Xcode - 2>/dev/null | python3 -c '
import plistlib, re, sys
raw = sys.stdin.buffer.read()
if not raw:
    sys.exit(0)
try:
    plist = plistlib.loads(raw)
except Exception:
    sys.exit(0)
by_id = plist.get("IDEProvisioningTeamByIdentifier", {})
teams = []
for acct_teams in by_id.values():
    if isinstance(acct_teams, list):
        for t in acct_teams:
            if isinstance(t, dict):
                tid = str(t.get("teamID", "")).strip()
                if re.fullmatch(r"[A-Z0-9]{10}", tid):
                    is_free = bool(t.get("isFreeProvisioningTeam", False))
                    name = str(t.get("teamName", "")).strip()
                    teams.append((is_free, tid, name))
if teams:
    # Prefer paid teams if multiple are configured; otherwise use Personal Team.
    teams.sort(key=lambda x: x[0])
    print(f"{teams[0][1]}\t{teams[0][2]}")
' || true)"
    if [[ -n "${TEAM_INFO}" ]]; then
        TEAM_ID="$(echo "${TEAM_INFO}" | cut -f1)"
        TEAM_NAME="$(echo "${TEAM_INFO}" | cut -f2)"
        TEAM_SOURCE="Xcode Accounts${TEAM_NAME:+ (${TEAM_NAME})}"
    fi
fi

if [[ -z "${TEAM_ID}" ]]; then
    if [[ -t 0 ]]; then
        echo "Could not auto-detect an Apple Development team from Keychain or Xcode Accounts."
        echo "Tip: Open Xcode → Settings → Accounts and sign in with your Apple ID first."
        read -r -p "Enter your 10-character Apple Team ID (or press Enter to cancel): " TEAM_ID
    fi
fi

if [[ -z "${TEAM_ID}" ]]; then
    echo "No Apple Development Team ID provided."
    echo "Re-run with: ./scripts/install_ipad.sh --team <YOUR_TEAM_ID>"
    echo "Or open BookReader.xcodeproj in Xcode, pick your Team under Signing & Capabilities, and press Run."
    exit 1
fi

# Generate a unique bundle ID per team so Apple automatic provisioning succeeds cleanly.
if [[ -z "${BUNDLE_ID}" ]]; then
    LOWER_TEAM="$(echo "${TEAM_ID}" | tr '[:upper:]' '[:lower:]')"
    BUNDLE_ID="com.bookreader.${LOWER_TEAM}.app"
fi

echo "Signing Team: ${TEAM_ID}${TEAM_SOURCE:+ [detected via ${TEAM_SOURCE}]}"
echo "Bundle ID:    ${BUNDLE_ID}"
echo ""

# 4. If installing directly to a connected iPad, detect the iPad first.
DEVICE_NAME=""
if [[ "${MODE}" == "device" ]]; then
    echo "Searching for connected iPads (USB or Wi-Fi)..."
    DEVICES_JSON="${BUILD_ROOT}/devices.json"
    xcrun devicectl list devices --json-output "${DEVICES_JSON}" >/dev/null 2>&1 || true

    DETECTED="$(python3 - "${DEVICES_JSON}" "${DEVICE_ID}" <<'PY'
import json, sys
path, requested = sys.argv[1], sys.argv[2]
try:
    with open(path) as f:
        data = json.load(f)
except Exception:
    sys.exit(0)

def parse_dev_mode(val):
    if isinstance(val, str):
        return val.lower()
    if isinstance(val, dict) and val:
        return next(iter(val.keys())).lower()
    return ""

devices = data.get("result", {}).get("devices", [])
ipads = []
for d in devices:
    props = d.get("properties") or {}
    hw = props.get("hardware") or d.get("hardwareProperties") or {}
    st = props.get("state") or {}
    dp = d.get("deviceProperties") or {}
    cp = props.get("connection") or d.get("connectionProperties") or {}

    platform = (hw.get("osPlatform") or hw.get("platform") or "").lower()
    marketing = hw.get("marketingName") or hw.get("productFamily") or hw.get("deviceType") or ""
    name = st.get("name") or dp.get("name") or marketing or "iPad"
    ident = d.get("identifier") or hw.get("udid") or ""
    udid = hw.get("udid") or ident
    tunnel = (cp.get("state") or cp.get("tunnelState") or "").lower()
    transport = (cp.get("transportType") or "").lower()
    dev_mode = parse_dev_mode(st.get("developerModeStatus") or dp.get("developerModeStatus"))
    pairing = (cp.get("pairingState") or "").lower()

    if "ipad" in marketing.lower() or "ipad" in name.lower() or (platform == "ios" and "ipad" in str(hw).lower()):
        ipads.append((ident, udid, name, tunnel, transport, dev_mode, pairing))

if requested:
    for item in ipads:
        if requested in (item[0], item[1]):
            print(f"{item[0]}\t{item[1]}\t{item[2]}\t{item[5]}\t{item[6]}")
            sys.exit(0)

if ipads:
    # Prefer connected/wired iPads first.
    ipads.sort(key=lambda x: (x[3] != "connected", x[4] != "wired"))
    print(f"{ipads[0][0]}\t{ipads[0][1]}\t{ipads[0][2]}\t{ipads[0][5]}\t{ipads[0][6]}")
PY
)"
    rm -f "${DEVICES_JSON}"

    if [[ -z "${DETECTED}" ]]; then
        echo "No connected iPad detected."
        echo ""
        echo "Make sure your iPad is:"
        echo "  • Plugged into this Mac with a USB cable (and unlocked)"
        echo "  • Tapped 'Trust This Computer' when prompted"
        echo "  • Developer Mode enabled (Settings → Privacy & Security → Developer Mode)"
        echo ""
        echo "Tip: You can still build a standalone .ipa file with:"
        echo "  ./scripts/install_ipad.sh --ipa-only --team ${TEAM_ID}"
        exit 1
    fi

    DEVICECLT_ID="$(echo "${DETECTED}" | cut -f1)"
    TARGET_UDID="$(echo "${DETECTED}" | cut -f2)"
    DEVICE_NAME="$(echo "${DETECTED}" | cut -f3)"
    DEV_MODE="$(echo "${DETECTED}" | cut -f4)"
    PAIRING_STATE="$(echo "${DETECTED}" | cut -f5)"
    echo "Found iPad:   ${DEVICE_NAME} (${TARGET_UDID})"

    if [[ -n "${PAIRING_STATE}" && "${PAIRING_STATE}" != "paired" ]]; then
        echo ""
        echo "${DEVICE_NAME} is not paired with this Mac yet (state: ${PAIRING_STATE})."
        echo "Unlock your iPad, tap 'Trust This Computer', enter your passcode, then re-run this installer."
        exit 1
    fi

    if [[ "${DEV_MODE}" == "disabled" ]]; then
        echo ""
        echo "Developer Mode is currently OFF on ${DEVICE_NAME}."
        echo "iPadOS requires Developer Mode to install and run apps signed with your Apple ID."
        echo ""
        echo "To enable it on your iPad:"
        echo "  1. Open Settings → Privacy & Security → Developer Mode"
        echo "  2. Toggle Developer Mode ON and tap Restart"
        echo "  3. After the iPad restarts, unlock it and confirm 'Turn On'"
        echo "  4. Re-run this installer (double-click 'Install on iPad.command' or run ./scripts/install_ipad.sh)"
        exit 1
    fi
    echo ""
fi

# 5. Build signed iPadOS app and package BookReader.ipa.
echo "Building BookReader (${CONFIGURATION}) for iPadOS..."
DESTINATION="generic/platform=iOS"
if [[ -n "${TARGET_UDID:-}" ]]; then
    DESTINATION="platform=iOS,id=${TARGET_UDID}"
fi

xcodebuild \
    -project "${PROJECT_PATH}" \
    -scheme "${SCHEME}" \
    -configuration "${CONFIGURATION}" \
    -destination "${DESTINATION}" \
    -derivedDataPath "${DERIVED_DATA}" \
    -allowProvisioningUpdates \
    -allowProvisioningDeviceRegistration \
    DEVELOPMENT_TEAM="${TEAM_ID}" \
    PRODUCT_BUNDLE_IDENTIFIER="${BUNDLE_ID}" \
    build

APP_PATH="${DERIVED_DATA}/Build/Products/${CONFIGURATION}-iphoneos/BookReader.app"
if [[ ! -d "${APP_PATH}" ]]; then
    echo "Build succeeded, but BookReader.app was not found at ${APP_PATH}." >&2
    exit 1
fi

# Package a standard sideloadable .ipa (Payload/BookReader.app).
IPA_PATH="${BUILD_ROOT}/BookReader.ipa"
PAYLOAD_STAGE="${BUILD_ROOT}/PayloadStage"
rm -rf "${PAYLOAD_STAGE}" "${IPA_PATH}"
mkdir -p "${PAYLOAD_STAGE}/Payload"
cp -R "${APP_PATH}" "${PAYLOAD_STAGE}/Payload/BookReader.app"
(
    cd "${PAYLOAD_STAGE}"
    zip -qr "${IPA_PATH}" Payload
)
rm -rf "${PAYLOAD_STAGE}"

echo ""
echo "Created iPad installer package:"
echo "  ${IPA_PATH}"

if [[ "${MODE}" == "ipa" ]]; then
    echo ""
    echo "You can install this .ipa on your iPad using Xcode Devices & Simulators,"
    echo "Apple Configurator, AltStore, or Sideloadly."
    exit 0
fi

# 6. Install directly onto the connected iPad and launch!
echo ""
echo "Installing BookReader onto ${DEVICE_NAME}..."
xcrun devicectl device install app --device "${DEVICECLT_ID}" "${APP_PATH}"

if [[ "${LAUNCH_AFTER_INSTALL}" == "true" ]]; then
    echo "Launching BookReader on ${DEVICE_NAME}..."
    xcrun devicectl device process launch --device "${DEVICECLT_ID}" "${BUNDLE_ID}" || true
fi

echo ""
echo "=================================================="
echo "  Installed Book Reader on ${DEVICE_NAME}!"
echo "=================================================="
echo "First time installing with a personal Apple ID?"
echo "If iPad says 'Untrusted Developer', go to:"
echo "  Settings → General → VPN & Device Management → Trust your Apple ID"
