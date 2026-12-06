#!/usr/bin/env bash
set -euo pipefail

# Build a verified, distributable macOS DMG installer for Aexus Reader (Reader.app).
# Usage:
#   ./Scripts/build_dmg.sh [--app /path/to/Reader.app] [--out-dir dist] [--name Aexus-Reader-macOS-arm64.dmg] [--version 3.12.0]

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"

APP_PATH=""
OUT_DIR="${REPO_ROOT}/dist"
DMG_NAME=""
VERSION_TAG=""
VOLUME_NAME="Aexus Reader"

while [[ $# -gt 0 ]]; do
    case "$1" in
        --app)
            APP_PATH="${2:?--app requires a path}"
            shift 2
            ;;
        --out-dir)
            OUT_DIR="${2:?--out-dir requires a directory}"
            shift 2
            ;;
        --name)
            DMG_NAME="${2:?--name requires a filename}"
            shift 2
            ;;
        --version)
            VERSION_TAG="${2:?--version requires a version string}"
            shift 2
            ;;
        -h|--help)
            echo "Usage: $0 [--app PATH] [--out-dir DIR] [--name FILENAME.dmg] [--version VERSION]"
            exit 0
            ;;
        *)
            echo "error: unknown argument: $1" >&2
            exit 2
            ;;
    esac
done

mkdir -p "${OUT_DIR}"
OUT_DIR="$(cd "${OUT_DIR}" && pwd)"

STAGE_TMP=""
WORK_TMP="$(mktemp -d "${TMPDIR:-/tmp}/aexus-reader-dmg.XXXXXXXX")"
MOUNT_DIR=""

cleanup() {
    if [[ -n "${MOUNT_DIR}" && -d "${MOUNT_DIR}" ]]; then
        hdiutil detach "${MOUNT_DIR}" -quiet -force 2>/dev/null || true
    fi
    if [[ -n "${WORK_TMP}" && -d "${WORK_TMP}" ]]; then
        rm -rf -- "${WORK_TMP}"
    fi
    if [[ -n "${STAGE_TMP}" && -d "${STAGE_TMP}" ]]; then
        rm -rf -- "${STAGE_TMP}"
    fi
}
trap cleanup EXIT

if [[ -z "${APP_PATH}" ]]; then
    echo "==> [1/5] Staging Release Reader.app via Scripts/package_app.sh --stage-only..."
    STAGE_TMP="$(mktemp -d "${TMPDIR:-/tmp}/aexus-reader-stage.XXXXXXXX")"
    AEXUS_MARGIN_DIST="${STAGE_TMP}" bash "${SCRIPT_DIR}/package_app.sh" --stage-only
    APP_PATH="${STAGE_TMP}/Reader.app"
else
    echo "==> [1/5] Using existing app bundle: ${APP_PATH}"
fi

if [[ ! -d "${APP_PATH}" ]]; then
    echo "error: Reader.app not found at ${APP_PATH}" >&2
    exit 1
fi

echo "==> [2/5] Verifying app bundle signature and metadata..."
codesign --verify --deep --strict "${APP_PATH}"
BUNDLE_VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo "3.12.1")"
BUNDLE_BUILD="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "${APP_PATH}/Contents/Info.plist" 2>/dev/null || echo "407")"
ARCH="$(uname -m)"

if [[ -z "${DMG_NAME}" ]]; then
    DMG_NAME="Aexus-Reader-macOS-${ARCH}.dmg"
fi

FINAL_DMG="${OUT_DIR}/${DMG_NAME}"
RW_DMG="${WORK_TMP}/rw.dmg"
STAGING_ROOT="${WORK_TMP}/payload"

echo "==> [3/5] Assembling DMG payload (v${BUNDLE_VERSION} build ${BUNDLE_BUILD}, ${ARCH})..."
mkdir -p "${STAGING_ROOT}"
ditto "${APP_PATH}" "${STAGING_ROOT}/Reader.app"
ln -s /Applications "${STAGING_ROOT}/Applications"

if [[ -f "${SCRIPT_DIR}/AppIcon.icns" ]]; then
    cp "${SCRIPT_DIR}/AppIcon.icns" "${STAGING_ROOT}/.VolumeIcon.icns"
fi

# Clean extended attributes inside staging payload so Finder & hdiutil stay spotless
xattr -cr "${STAGING_ROOT}/Reader.app" 2>/dev/null || true
codesign --verify --deep --strict "${STAGING_ROOT}/Reader.app"

echo "==> [4/5] Creating and compressing UDZO disk image..."
hdiutil create \
    -volname "${VOLUME_NAME}" \
    -srcfolder "${STAGING_ROOT}" \
    -ov \
    -format UDRW \
    -fs HFS+ \
    "${RW_DMG}"

MOUNT_DIR="${WORK_TMP}/mnt"
mkdir -p "${MOUNT_DIR}"
hdiutil attach "${RW_DMG}" -mountpoint "${MOUNT_DIR}" -nobrowse -readwrite -noverify -quiet

# Mark volume icon attribute if SetFile is available
if [[ -f "${MOUNT_DIR}/.VolumeIcon.icns" ]] && command -v SetFile >/dev/null 2>&1; then
    SetFile -a C "${MOUNT_DIR}" 2>/dev/null || true
fi

# Best-effort Finder icon layout when running in an interactive desktop session (skip safely on headless CI)
if [[ -z "${CI:-}" && "${AEXUS_HEADLESS_DMG:-0}" != "1" ]]; then
    osascript <<APPLESCRIPT 2>/dev/null || true
tell application "Finder"
    tell disk "${VOLUME_NAME}"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set the bounds of container window to {200, 140, 760, 480}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 104
        set position of item "Reader.app" of container window to {155, 165}
        set position of item "Applications" of container window to {405, 165}
        update without registering applications
        delay 1
        close
    end tell
end tell
APPLESCRIPT
fi

sync
hdiutil detach "${MOUNT_DIR}" -quiet
MOUNT_DIR=""

rm -f "${FINAL_DMG}"
hdiutil convert "${RW_DMG}" \
    -format UDZO \
    -imagekey zlib-level=9 \
    -o "${FINAL_DMG}" \
    -quiet

echo "==> [5/5] Verifying compressed DMG integrity and generating checksums..."
hdiutil verify "${FINAL_DMG}"

# Optionally also produce a version-tagged alias copy for GitHub Releases
VERSIONED_DMG=""
if [[ -n "${VERSION_TAG}" ]]; then
    CLEAN_VER="${VERSION_TAG#v}"
    VERSIONED_NAME="Aexus-Reader-${CLEAN_VER}-macOS-${ARCH}.dmg"
    if [[ "${VERSIONED_NAME}" != "${DMG_NAME}" ]]; then
        VERSIONED_DMG="${OUT_DIR}/${VERSIONED_NAME}"
        cp "${FINAL_DMG}" "${VERSIONED_DMG}"
    fi
fi

(
    cd "${OUT_DIR}"
    if [[ -n "${VERSIONED_DMG}" ]]; then
        shasum -a 256 "$(basename "${FINAL_DMG}")" "$(basename "${VERSIONED_DMG}")" > SHA256SUMS.txt
    else
        shasum -a 256 "$(basename "${FINAL_DMG}")" > SHA256SUMS.txt
    fi
)

DMG_BYTES="$(stat -f%z "${FINAL_DMG}")"
DMG_MB="$(python3 -c "print(f'{${DMG_BYTES} / (1024*1024):.2f}')")"
echo ""
echo "✓ DMG ready: ${FINAL_DMG} (${DMG_MB} MB)"
if [[ -n "${VERSIONED_DMG}" ]]; then
    echo "✓ Versioned copy: ${VERSIONED_DMG}"
fi
cat "${OUT_DIR}/SHA256SUMS.txt"
