#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
OUTPUT="$ROOT/dist/apple-bcm-firmware-14.0-1-any.pkg.tar.zst"
DMG=""
FIRMWARE_DIR=""
MACOS_VERSION="sonoma"

usage() {
  cat <<'EOF'
Usage:
  build-firmware.sh [--dmg BaseSystem.dmg | --firmware-dir DIR]
                    [--macos VERSION] [--output FILE]

With no source argument, downloads the selected macOS Recovery image using
the pinned recovery downloader, then extracts its firmware. Supported download
selection names include sonoma, sequoia, and tahoe.

Inputs:
  --dmg FILE          Use an existing macOS Recovery DMG.
  --firmware-dir DIR  Use an extracted firmware directory, or its parent.
  --macos VERSION     Deterministic Recovery selection name (default: sonoma).
  --output FILE       Output .pkg.tar.zst path.
  -h, --help          Show this help.
EOF
}

die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

while (($#)); do
  case "$1" in
    --dmg)
      (($# >= 2)) || die "--dmg requires a path"
      DMG="$2"
      shift 2
      ;;
    --firmware-dir)
      (($# >= 2)) || die "--firmware-dir requires a path"
      FIRMWARE_DIR="$2"
      shift 2
      ;;
    --macos)
      (($# >= 2)) || die "--macos requires a version name"
      MACOS_VERSION="$2"
      shift 2
      ;;
    --output)
      (($# >= 2)) || die "--output requires a path"
      OUTPUT="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      die "unknown argument: $1"
      ;;
  esac
done

[[ -z "$DMG" || -z "$FIRMWARE_DIR" ]] ||
  die "use only one of --dmg and --firmware-dir"
[[ "$(basename -- "$OUTPUT")" == "apple-bcm-firmware-14.0-1-any.pkg.tar.zst" ]] ||
  die "output filename must be apple-bcm-firmware-14.0-1-any.pkg.tar.zst"
case "$MACOS_VERSION" in
  high-sierra|mojave|catalina|big-sur|monterey|ventura|sonoma|sequoia|tahoe) ;;
  *) die "unsupported macOS selection: $MACOS_VERSION" ;;
esac

for cmd in python3 zstd sha256sum; do
  command -v "$cmd" >/dev/null 2>&1 || die "required tool not found: $cmd"
done
if [[ -n "$DMG" || -z "$FIRMWARE_DIR" ]]; then
  command -v 7z >/dev/null 2>&1 || die "required tool not found: 7z"
fi
if [[ -z "$DMG" && -z "$FIRMWARE_DIR" ]]; then
  command -v curl >/dev/null 2>&1 || die "required tool not found: curl"
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/apple-bcm-firmware.XXXXXX")"
cleanup() {
  rm -rf -- "$WORK"
}
trap cleanup EXIT

find_firmware_root() {
  local base="$1"
  local found
  if [[ -d "$base/wifi" ]]; then
    printf '%s\n' "$base"
    return 0
  fi
  found="$(find "$base" -type d \( -path '*/usr/share/firmware' -o -path '*/share/firmware' \) -print -quit)"
  if [[ -n "$found" && -d "$found/wifi" ]]; then
    printf '%s\n' "$found"
    return 0
  fi
  return 1
}

if [[ -n "$FIRMWARE_DIR" ]]; then
  [[ -d "$FIRMWARE_DIR" ]] || die "firmware directory does not exist: $FIRMWARE_DIR"
  SOURCE="$(find_firmware_root "$FIRMWARE_DIR")" ||
    die "could not find a firmware root containing wifi/ under: $FIRMWARE_DIR"
elif [[ -z "$DMG" ]]; then
  DOWNLOADER="$WORK/fetch-macOS-v2.py"
  DOWNLOAD_DIR="$WORK/recovery"
  mkdir -p "$DOWNLOAD_DIR"
  printf 'Downloading pinned macOS Recovery downloader...\n'
  curl --fail --location --retry 3 \
    "https://raw.githubusercontent.com/kholia/OSX-KVM/4c378a4b5e0b219783683012bec680325eb40719/fetch-macOS-v2.py" \
    --output "$DOWNLOADER"
  printf 'Requesting macOS Recovery selection: %s\n' "$MACOS_VERSION"
  (
    cd "$DOWNLOAD_DIR"
    python3 "$DOWNLOADER" --shortname "$MACOS_VERSION"
  )
  mapfile -t DMGS < <(find "$DOWNLOAD_DIR" -maxdepth 1 -type f -iname '*.dmg' -print | sort)
  ((${#DMGS[@]} == 1)) ||
    die "expected one downloaded Recovery DMG, found ${#DMGS[@]} in $DOWNLOAD_DIR"
  DMG="${DMGS[0]}"
fi

if [[ -n "$DMG" ]]; then
  [[ -f "$DMG" && -s "$DMG" ]] || die "DMG is missing or empty: $DMG"
  EXTRACT_DIR="$WORK/recovery"
  mkdir -p "$EXTRACT_DIR"
  printf 'Extracting Recovery DMG with 7-Zip...\n'
  EXTRACT_LOG="$WORK/7z-extract.log"
  set +e
  7z x -y "$DMG" "-o$EXTRACT_DIR" >"$EXTRACT_LOG" 2>&1
  EXTRACT_STATUS=$?
  set -e
  if ((EXTRACT_STATUS != 0)); then
    if grep -E '^ERROR:' "$EXTRACT_LOG" |
      grep -Ev '^ERROR: Dangerous (symbolic )?link path was ignored :' |
      grep -q .; then
      cat "$EXTRACT_LOG" >&2
      die "7-Zip reported extraction errors for the Recovery image: $DMG"
    fi
    if ! grep -Eq '^ERROR: Dangerous (symbolic )?link path was ignored :' "$EXTRACT_LOG"; then
      cat "$EXTRACT_LOG" >&2
      die "7-Zip could not extract the Recovery image: $DMG"
    fi
    printf 'Warning: 7-Zip skipped unsafe macOS system links; checking firmware tree.\n' >&2
  fi
  SOURCE="$(find_firmware_root "$EXTRACT_DIR")" ||
    die "Recovery image contains no usr/share/firmware/wifi tree"
fi

RAW_TAR="$WORK/firmware.tar"
printf 'Renaming Broadcom firmware and creating normalized package tree...\n'
python3 "$ROOT/rename_firmware.py" "$SOURCE" "$RAW_TAR" ||
  die "firmware extraction or validation failed"

OUTPUT_DIR="$(dirname -- "$OUTPUT")"
OUTPUT_BASE="$(basename -- "$OUTPUT")"
mkdir -p "$OUTPUT_DIR"
PACKAGE_TMP="$WORK/$OUTPUT_BASE"
MANIFEST_TMP="$WORK/apple-bcm-firmware.manifest.txt"
LIST_TMP="$WORK/manifest.txt"
CHECKSUM_TMP="$WORK/$OUTPUT_BASE.sha256"
SUMS_TMP="$WORK/SHA256SUMS"

python3 "$ROOT/scripts/package_firmware.py" \
  "$RAW_TAR" "$PACKAGE_TMP" "$MANIFEST_TMP" "$LIST_TMP"
zstd -q -19 -T1 --no-progress --force "$PACKAGE_TMP" -o "$PACKAGE_TMP.zst"
mv -- "$PACKAGE_TMP.zst" "$PACKAGE_TMP"
(
  cd "$WORK"
  sha256sum "$OUTPUT_BASE" > "$CHECKSUM_TMP"
)
cp -- "$CHECKSUM_TMP" "$SUMS_TMP"

python3 "$ROOT/scripts/verify_firmware.py" \
  --archive "$PACKAGE_TMP" \
  --manifest "$MANIFEST_TMP" \
  --file-list "$LIST_TMP" \
  --checksum "$CHECKSUM_TMP" \
  --sha256sums "$SUMS_TMP" \
  --min-size 1048576

mv -- "$PACKAGE_TMP" "$OUTPUT"
mv -- "$MANIFEST_TMP" "$OUTPUT_DIR/apple-bcm-firmware.manifest.txt"
mv -- "$LIST_TMP" "$OUTPUT_DIR/manifest.txt"
mv -- "$CHECKSUM_TMP" "$OUTPUT.sha256"
cp -- "$OUTPUT.sha256" "$OUTPUT_DIR/SHA256SUMS"

printf 'Built and verified:\n  %s\n  %s\n' "$OUTPUT" "$OUTPUT.sha256"
