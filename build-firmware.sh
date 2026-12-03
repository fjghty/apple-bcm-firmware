#!/usr/bin/env bash
# Build Broadcom Wi-Fi/Bluetooth firmware archive from a macOS Recovery image.
# Based on the MIT-licensed t2linux/Asahi firmware extraction logic; see LICENSE/NOTICE.
set -Eeuo pipefail

ROOT="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
DIST="$ROOT/dist"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/apple-bcm-firmware.XXXXXX")"
KEEP_WORK="${KEEP_WORK:-0}"

cleanup() {
  if [[ "$KEEP_WORK" == "1" ]]; then
    echo "Keeping temporary files in: $WORK"
  else
    rm -rf -- "$WORK"
  fi
}
trap cleanup EXIT

log() { printf '\n==> %s\n' "$*"; }
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

missing=()
for cmd in python3 curl 7z tar gzip sha256sum; do
  command -v "$cmd" >/dev/null 2>&1 || missing+=("$cmd")
done
if ((${#missing[@]})); then
  if command -v apt-get >/dev/null 2>&1; then
    log "Installing prerequisites: ${missing[*]}"
    sudo apt-get update
    # p7zip-full provides the 7z DMG/HFS+ extractor on common Ubuntu Codespaces images.
    sudo apt-get install -y python3 curl p7zip-full gzip coreutils
  else
    die "Missing tools: ${missing[*]}. Install Python 3, curl, 7-Zip, gzip, and sha256sum."
  fi
fi

mkdir -p "$DIST"

log "Downloading the macOS Recovery downloader"
curl --fail --location --retry 3 \
  https://raw.githubusercontent.com/kholia/OSX-KVM/master/fetch-macOS-v2.py \
  --output "$WORK/fetch-macOS-v2.py"

cat <<'MSG'
The Recovery downloader will display its available macOS installers.
Choose macOS Monterey, Ventura, or Sonoma for the broadest firmware coverage.
The downloader may ask you to confirm a selection; follow its prompts.
MSG

log "Downloading the selected macOS Recovery image"
(
  cd "$WORK"
  python3 fetch-macOS-v2.py
)

DMG="$WORK/BaseSystem.dmg"
[[ -s "$DMG" ]] || die "BaseSystem.dmg was not produced. Check the downloader output and try again."

log "Extracting the DMG with 7-Zip (no loop devices or mounts)"
EXTRACT="$WORK/recovery-files"
mkdir -p "$EXTRACT"
7z x -y "$DMG" "-o$EXTRACT" >/dev/null || die "7-Zip could not extract BaseSystem.dmg. The image may use an unsupported format."

log "Locating /usr/share/firmware in the extracted image"
FWTREE="$(find "$EXTRACT" -type d -path '*/usr/share/firmware' -print -quit)"
[[ -n "$FWTREE" ]] || {
  echo "No usr/share/firmware directory was found. The selected Recovery image may not contain the expected firmware." >&2
  echo "Temporary extraction directory: $WORK" >&2
  KEEP_WORK=1
  exit 1
}

log "Renaming and packaging Broadcom firmware"
python3 "$ROOT/rename_firmware.py" "$FWTREE" "$DIST/apple-bcm-firmware.tar"
[[ -s "$DIST/apple-bcm-firmware.tar" ]] || die "The firmware archive was not created."

log "Compressing archive and generating SHA256 checksum"
gzip --force --best "$DIST/apple-bcm-firmware.tar"
(
  cd "$DIST"
  sha256sum apple-bcm-firmware.tar.gz > apple-bcm-firmware.tar.gz.sha256
)

log "Build complete"
printf 'Archive:  %s\nManifest: %s\nChecksum: %s\n' \
  "$DIST/apple-bcm-firmware.tar.gz" \
  "$DIST/apple-bcm-firmware.manifest.txt" \
  "$DIST/apple-bcm-firmware.tar.gz.sha256"
printf '\nReview the manifest and verify redistribution permissions before publishing firmware binaries.\n'
