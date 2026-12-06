#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
APP_NAME="Reader.app"
DIST_DIR="${AEXUS_MARGIN_DIST:-${REPO_ROOT}/dist}"
INSTALL_HELPER="${SCRIPT_DIR}/install_margin_bundle.py"
ICON_SCRIPT="${SCRIPT_DIR}/generate_app_icon.swift"
MODE="full"
KEEP_DIST="${AEXUS_KEEP_DIST:-0}"
KEEP_BUILD="${AEXUS_KEEP_BUILD:-0}"
for arg in "$@"; do
    case "${arg}" in
        --install-staged)
            [[ "${MODE}" == "full" ]] || { echo "usage: $0 [--stage-only|--install-staged] [--keep-dist] [--keep-build]" >&2; exit 2; }
            MODE="install-staged"
            ;;
        --stage-only)
            [[ "${MODE}" == "full" ]] || { echo "usage: $0 [--stage-only|--install-staged] [--keep-dist] [--keep-build]" >&2; exit 2; }
            MODE="stage-only"
            ;;
        --keep-dist) KEEP_DIST="1" ;;
        --keep-build) KEEP_BUILD="1" ;;
        *) echo "usage: $0 [--stage-only|--install-staged] [--keep-dist] [--keep-build]" >&2; exit 2 ;;
    esac
done

if [[ "${MODE}" == "install-staged" ]]; then
    INSTALL_ARGS=()
    [[ "${KEEP_DIST}" == "1" ]] && INSTALL_ARGS+=(--keep-dist)
    exec python3 "${INSTALL_HELPER}" install "${DIST_DIR}" "${INSTALL_ARGS[@]}"
fi

SOURCE_BEFORE="$(python3 "${INSTALL_HELPER}" source "${DIST_DIR}")"
mkdir -p "${DIST_DIR}"
DIST_DIR="$(cd "${DIST_DIR}" && pwd)"
ASSEMBLY_DIR="$(mktemp -d "${DIST_DIR}/.aexus-margin-stage.XXXXXXXX")"
AUTO_BUILD_SCRATCH=""
if [[ "${MODE}" == "full" && -z "${AEXUS_BUILD_SCRATCH:-}" ]]; then
    AUTO_BUILD_SCRATCH="$(mktemp -d "${TMPDIR:-/tmp}/aexus-margin-build.XXXXXXXX")"
    export AEXUS_BUILD_SCRATCH="${AUTO_BUILD_SCRATCH}"
fi
safe_remove_scratch_dir() {
    local target="${1:-}"
    [[ -n "${target}" && -d "${target}" && ! -L "${target}" ]] || return 0
    local resolved
    resolved="$(cd "${target}" 2>/dev/null && pwd -P)" || return 0
    local repo_resolved home_resolved tmpdir_resolved
    repo_resolved="$(cd "${REPO_ROOT}" && pwd -P)"
    home_resolved="$(cd "${HOME}" && pwd -P)"
    tmpdir_resolved="$(cd "${TMPDIR:-/tmp}" 2>/dev/null && pwd -P || echo /private/tmp)"
    case "${resolved}" in
        "/"|"/tmp"|"/private/tmp"|"/Applications"|"${repo_resolved}"|"${home_resolved}"|"${tmpdir_resolved}")
            echo "Skipping scratch cleanup for protected directory: ${resolved}" >&2
            return 0
            ;;
    esac
    rm -rf -- "${resolved}"
}
cleanup_on_exit() {
    if [[ -n "${ASSEMBLY_DIR:-}" && -d "${ASSEMBLY_DIR}" && ! -f "${ASSEMBLY_DIR}/keep-recovery" ]]; then
        rm -rf -- "${ASSEMBLY_DIR}"
    fi
    if [[ -n "${AUTO_BUILD_SCRATCH:-}" && "${KEEP_BUILD}" != "1" ]]; then
        safe_remove_scratch_dir "${AUTO_BUILD_SCRATCH}"
    fi
}
trap cleanup_on_exit EXIT
APP_BUNDLE="${ASSEMBLY_DIR}/${APP_NAME}"
ICON_FILE="${ASSEMBLY_DIR}/AppIcon.icns"

cd "${REPO_ROOT}"

echo "==> [1/6] Validating authoritative Scripts/AppIcon.icns..."
REPO_ICON_FILE="${SCRIPT_DIR}/AppIcon.icns"
if [[ ! -f "${REPO_ICON_FILE}" ]]; then
    echo "error: Scripts/AppIcon.icns is missing" >&2
    exit 1
fi
cp "${REPO_ICON_FILE}" "${ICON_FILE}"

# Validate the ICNS container, not a compression-dependent minimum file size.
python3 - "${ICON_FILE}" <<'PYICON'
import pathlib, struct, sys
data = pathlib.Path(sys.argv[1]).read_bytes()
if len(data) < 16 or data[:4] != b'icns' or struct.unpack('>I', data[4:8])[0] != len(data):
    raise SystemExit("error: invalid ICNS header or length")
offset = 8
chunks = 0
while offset < len(data):
    if offset + 8 > len(data):
        raise SystemExit("error: incomplete ICNS chunk")
    length = struct.unpack('>I', data[offset + 4:offset + 8])[0]
    if length <= 8 or offset + length > len(data):
        raise SystemExit("error: invalid ICNS chunk boundary")
    offset += length
    chunks += 1
if chunks < 3:
    raise SystemExit("error: missing ICNS size variants")
print(f"Validated ICNS: {chunks} chunks, {len(data)} bytes")
PYICON

echo "==> [2/6] Building the Release application and Xmind CLI..."
# A supplied scratch directory makes the verified build disposable after installation.
build_release() {
    if [[ -n "${AEXUS_BUILD_SCRATCH:-}" ]]; then
        swift build --scratch-path "${AEXUS_BUILD_SCRATCH}" -c release "$@"
    else
        swift build -c release "$@"
    fi
}
build_release --product AexusMarginReader -j "${AEXUS_BUILD_JOBS:-4}"
build_release --product aexus-xmind -j "${AEXUS_BUILD_JOBS:-4}"

BIN_DIR="$(build_release --show-bin-path)"
APP_BIN="${BIN_DIR}/AexusMarginReader"

if [[ ! -x "${APP_BIN}" ]]; then
    echo "error: missing release executable at ${APP_BIN}" >&2
    exit 1
fi

echo "==> [3/6] Assembling ${APP_BUNDLE}..."
mkdir -p \
    "${APP_BUNDLE}/Contents/MacOS" \
    "${APP_BUNDLE}/Contents/Resources" \
    "${APP_BUNDLE}/Contents/Resources/bin"

cp "${APP_BIN}" "${APP_BUNDLE}/Contents/MacOS/AexusMarginReader"
cp "${BIN_DIR}/aexus-xmind" "${APP_BUNDLE}/Contents/MacOS/aexus-xmind"
ln -s "../../MacOS/AexusMarginReader" "${APP_BUNDLE}/Contents/Resources/bin/aexus-margin"
ln -s "../../MacOS/aexus-xmind" "${APP_BUNDLE}/Contents/Resources/bin/aexus-xmind"
chmod +x "${APP_BUNDLE}/Contents/MacOS/AexusMarginReader" "${APP_BUNDLE}/Contents/MacOS/aexus-xmind"
strip -S -x "${APP_BUNDLE}/Contents/MacOS/AexusMarginReader"

cp "${ICON_FILE}" "${APP_BUNDLE}/Contents/Resources/AppIcon.icns"
cp "${REPO_ROOT}/Sources/XmindCore/LICENSE-Xmind.txt" "${APP_BUNDLE}/Contents/Resources/LICENSE-Xmind.txt"
printf 'APPL????' > "${APP_BUNDLE}/Contents/PkgInfo"

echo "==> [4/6] Generating Info.plist and document type declarations..."
cat > "${APP_BUNDLE}/Contents/Info.plist" << 'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleDevelopmentRegion</key>
    <string>zh_CN</string>
    <key>CFBundleDisplayName</key>
    <string>Reader</string>
    <key>CFBundleExecutable</key>
    <string>AexusMarginReader</string>
    <key>CFBundleIconFile</key>
    <string>AppIcon</string>
    <key>CFBundleIconName</key>
    <string>AppIcon</string>
    <key>CFBundleIdentifier</key>
    <string>com.aexus.marginreader</string>
    <key>CFBundleInfoDictionaryVersion</key>
    <string>6.0</string>
    <key>CFBundleName</key>
    <string>Reader</string>
    <key>CFBundlePackageType</key>
    <string>APPL</string>
    <key>CFBundleVersion</key>
    <string>407</string>
    <key>LSApplicationCategoryType</key>
    <string>public.app-category.productivity</string>
    <key>LSMinimumSystemVersion</key>
    <string>14.0</string>
    <key>NSPrincipalClass</key>
    <string>NSApplication</string>
    <key>NSHighResolutionCapable</key>
    <true/>
    <key>CADisableMinimumFrameDuration</key>
    <true/>
    <key>NSSupportsAutomaticGraphicsSwitching</key>
    <true/>
    <key>NSSupportsAutomaticTermination</key>
    <false/>
    <key>CFBundleDocumentTypes</key>
    <array>
        <dict>
            <key>CFBundleTypeName</key>
            <string>PDF Document</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.adobe.pdf</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>pdf</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>EPUB Publication</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>org.idpf.epub-container</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>epub</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Markdown Document</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSItemContentTypes</key>
            <array>
                <string>net.daringfireball.markdown</string>
                <string>public.plain-text</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>md</string>
                <string>markdown</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>Aexus Reader Study Package</string>
            <key>CFBundleTypeIconFile</key>
            <string>AppIcon</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Owner</string>
            <key>LSTypeIsPackage</key>
            <false/>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.aexus.marginreader.marginpkg</string>
                <string>com.qreader.marginnote.marginpkg</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>marginpkg</string>
                <string>opkg</string>
            </array>
        </dict>
        <dict>
            <key>CFBundleTypeName</key>
            <string>MarginNote Study Notebook</string>
            <key>CFBundleTypeIconFile</key>
            <string>AppIcon</string>
            <key>CFBundleTypeRole</key>
            <string>Editor</string>
            <key>LSHandlerRank</key>
            <string>Alternate</string>
            <key>LSTypeIsPackage</key>
            <false/>
            <key>LSItemContentTypes</key>
            <array>
                <string>com.qreader.marginnote.marginnotes</string>
                <string>com.aexus.marginreader.marginnotes</string>
            </array>
            <key>CFBundleTypeExtensions</key>
            <array>
                <string>marginnotes</string>
            </array>
        </dict>
    </array>
    <key>UTExportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.aexus.marginreader.marginpkg</string>
            <key>UTTypeDescription</key>
            <string>Aexus Reader Study Package</string>
            <key>UTTypeIconFile</key>
            <string>AppIcon</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.archive</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>marginpkg</string>
                </array>
                <key>public.mime-type</key>
                <string>application/vnd.aexus.marginpkg+zip</string>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.aexus.marginreader.marginnotes</string>
            <key>UTTypeDescription</key>
            <string>MarginNote Study Notebook</string>
            <key>UTTypeIconFile</key>
            <string>AppIcon</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
                <string>public.database</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>marginnotes</string>
                </array>
                <key>public.mime-type</key>
                <string>application/x-sqlite3</string>
            </dict>
        </dict>
    </array>
    <key>UTImportedTypeDeclarations</key>
    <array>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>net.daringfireball.markdown</string>
            <key>UTTypeDescription</key>
            <string>Markdown Document</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.plain-text</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>md</string>
                    <string>markdown</string>
                </array>
                <key>public.mime-type</key>
                <string>text/markdown</string>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.qreader.marginnote.marginnotes</string>
            <key>UTTypeDescription</key>
            <string>MarginNote Notes File</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>marginnotes</string>
                </array>
            </dict>
        </dict>
        <dict>
            <key>UTTypeIdentifier</key>
            <string>com.qreader.marginnote.marginpkg</string>
            <key>UTTypeDescription</key>
            <string>MarginNote Notebook Package</string>
            <key>UTTypeConformsTo</key>
            <array>
                <string>public.data</string>
            </array>
            <key>UTTypeTagSpecification</key>
            <dict>
                <key>public.filename-extension</key>
                <array>
                    <string>marginpkg</string>
                </array>
            </dict>
        </dict>
    </array>
</dict>
</plist>
PLIST

# Keep Finder/Open With declarations aligned with the local offline importer.
python3 - "${APP_BUNDLE}/Contents/Info.plist" <<'PYTYPES'
import plistlib, sys
path = sys.argv[1]
with open(path, "rb") as handle:
    info = plistlib.load(handle)
groups = [
    ("Text and Rich Text", ["txt", "rtf"], ["public.plain-text", "public.rtf"], False),
    ("Rich Text Package", ["rtfd"], ["com.apple.rtfd"], True),
    ("Offline Web Document", ["html", "htm", "webarchive"], ["public.html", "com.apple.webarchive"], False),
    ("Office Document", ["docx", "doc", "pptx", "ppt", "xlsx", "xls", "csv"],
     ["org.openxmlformats.wordprocessingml.document", "com.microsoft.word.doc", "org.openxmlformats.presentationml.presentation", "com.microsoft.powerpoint.ppt", "org.openxmlformats.spreadsheetml.sheet", "com.microsoft.excel.xls", "public.comma-separated-values-text"], False),
    ("iWork Document", ["pages", "key", "numbers"], ["com.apple.iwork.pages.pages", "com.apple.iwork.keynote.key", "com.apple.iwork.numbers.numbers"], True),
    ("Image Document", ["png", "jpg", "jpeg", "heic", "tif", "tiff", "webp", "gif"],
     ["public.png", "public.jpeg", "public.heic", "public.tiff", "org.webmproject.webp", "com.compuserve.gif"], False),
    ("Audio Recording", ["mp3", "m4a", "wav", "aif", "aiff"],
     ["public.mp3", "com.apple.m4a-audio", "com.microsoft.waveform-audio", "public.aiff-audio"], False),
    ("Video Recording", ["mov", "mp4", "m4v"],
     ["com.apple.quicktime-movie", "public.mpeg-4", "com.apple.m4v-video"], False),
    ("OPML Outline", ["opml"], ["org.opml.opml"], False),
    ("Xmind Workbook", ["xmind"], ["com.aexus.xmind.workbook"], False),
]
for name, extensions, identifiers, package in groups:
    entry = {"CFBundleTypeName": name, "CFBundleTypeRole": "Editor", "LSHandlerRank": "Alternate", "CFBundleTypeExtensions": extensions, "LSItemContentTypes": identifiers}
    if package:
        entry["LSTypeIsPackage"] = True
    info["CFBundleDocumentTypes"].append(entry)
library_type = "com.aexus.marginreader.library-backup"
info["CFBundleDocumentTypes"].append({
    "CFBundleTypeName": "Aexus Local Library Backup", "CFBundleTypeRole": "Viewer", "LSHandlerRank": "Owner",
    "LSTypeIsPackage": True, "CFBundleTypeExtensions": ["aexusbackup"], "LSItemContentTypes": [library_type],
})
info["UTExportedTypeDeclarations"].append({
    "UTTypeIdentifier": library_type, "UTTypeDescription": "Aexus Local Library Backup", "UTTypeConformsTo": ["com.apple.package"],
    "UTTypeTagSpecification": {"public.filename-extension": ["aexusbackup"]},
})
info["UTImportedTypeDeclarations"].append({
    "UTTypeIdentifier": "com.aexus.xmind.workbook",
    "UTTypeDescription": "Xmind Workbook",
    "UTTypeConformsTo": ["public.data"],
    "UTTypeTagSpecification": {"public.filename-extension": ["xmind"]},
})
info["UTExportedTypeDeclarations"].append({
    "UTTypeIdentifier": "com.aexus.marginreader.pdf-pages",
    "UTTypeDescription": "Aexus PDF Page Selection",
    "UTTypeConformsTo": ["public.data"],
})
with open(path, "wb") as handle:
    plistlib.dump(info, handle, sort_keys=False)
PYTYPES

python3 "${INSTALL_HELPER}" manifest "${APP_BUNDLE}" "${APP_BIN}" "${SOURCE_BEFORE}"
plutil -lint "${APP_BUNDLE}/Contents/Info.plist"

echo "==> [5/6] Signing and validating staged bundle..."
xattr -cr "${APP_BUNDLE}" 2>/dev/null || true
codesign --force --deep --sign - "${APP_BUNDLE}"
python3 "${INSTALL_HELPER}" publish "${DIST_DIR}" "${APP_BUNDLE}"

if [[ "${MODE}" != "stage-only" ]]; then
    echo "==> [6/6] Installing verified app and both CLI aliases..."
    INSTALL_ARGS=(--allow-quit)
    [[ "${KEEP_DIST}" == "1" ]] && INSTALL_ARGS+=(--keep-dist)
    python3 "${INSTALL_HELPER}" install "${DIST_DIR}" "${INSTALL_ARGS[@]}"

    if [[ "${KEEP_BUILD}" != "1" ]]; then
        if [[ -n "${AEXUS_BUILD_SCRATCH:-}" ]]; then
            safe_remove_scratch_dir "${AEXUS_BUILD_SCRATCH}"
        fi
        if [[ -d "${REPO_ROOT}/.build" ]]; then
            rm -rf -- "${REPO_ROOT}/.build"
        fi
    fi

    echo "==> Post-install cleanup verification:"
    echo "    .build present : $([[ -e "${REPO_ROOT}/.build" ]] && echo yes || echo no)"
    echo "    dist   present : $([[ -e "${DIST_DIR}" ]] && echo yes || echo no)"
    if [[ -n "${AEXUS_BUILD_SCRATCH:-}" ]]; then
        echo "    scratch present: $([[ -e "${AEXUS_BUILD_SCRATCH}" ]] && echo yes || echo no)"
    fi
fi
