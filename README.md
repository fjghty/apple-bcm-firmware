# apple-bcm-firmware

This repository contains tooling to extract Broadcom Wi-Fi and Bluetooth
firmware from Apple macOS Recovery data and package the renamed files for the
Linux `brcm/` firmware directory. It does not contain a firmware source tree.

The generated archive name is
`apple-bcm-firmware-14.0-1-any.pkg.tar.zst`; its internal paths are
`usr/lib/firmware/brcm/`. The version in the filename describes this
repository's package revision, not a guarantee that every supported Mac or
Broadcom device is covered.

## Source, licensing, and redistribution

Firmware is obtained from a genuine macOS Recovery image. The default automated
mode requests the Sonoma Recovery image from Apple using the pinned
`fetch-macOS-v2.py` downloader. That helper communicates with Apple's Recovery
service; the helper is not the firmware source itself.

The repository's [LICENSE](LICENSE) and the MIT notice in
[rename_firmware.py](rename_firmware.py) apply to the extraction/packaging
software, **not** to Apple's firmware binaries. This repository does not claim
that Apple firmware may be redistributed. Check Apple's applicable terms and
obtain any required authorization before publishing or mirroring generated
firmware archives. The workflow verifies a package but deliberately does not
publish a release asset.

## Requirements

- Python 3
- `curl` for automated Recovery downloads
- 7-Zip (`7z`) for DMG extraction
- `zstd` for `.pkg.tar.zst` compression and verification
- `sha256sum` (GNU coreutils)

The script does not invoke `sudo`, install packages, or modify the host.
Install these tools using your operating system's package manager before
building.

## Build

The no-argument mode uses the pinned Recovery downloader and requests Sonoma;
the version selection is non-interactive:

```sh
./build-firmware.sh
```

Select a Recovery release by its downloader short name:

```sh
./build-firmware.sh --macos sequoia
```

For reproducible rebuilds, provide an already downloaded Recovery DMG:

```sh
./build-firmware.sh --dmg /path/to/RecoveryImage.dmg
```

Or provide an extracted firmware directory. It may be the directory containing
`wifi/` and `bluetooth/`, a `usr/share/firmware/` tree, or a parent directory
containing that tree:

```sh
./build-firmware.sh --firmware-dir /path/to/extracted/usr/share/firmware
```

The output can be redirected for local testing:

```sh
./build-firmware.sh --firmware-dir /path/to/firmware \
  --output /tmp/apple-bcm-firmware-14.0-1-any.pkg.tar.zst
```

Apple may update Recovery images available for a given release selection.
Therefore an automated selection is deterministic in *which macOS release is
requested*, but it is not a byte-for-byte source pin. For reproducible builds,
retain the original DMG and record its SHA256 alongside the build provenance.
The firmware-renaming logic currently includes Broadcom Wi-Fi chip trees
`C-4355`, `C-4364` B2/B3, and `C-4377` B3. Bluetooth files are included when
they are present in the source; older Recovery sources can omit Bluetooth
firmware. Device coverage depends on the selected Recovery source.

## Verify

The build automatically verifies its temporary output before replacing
artifacts. To check a built package and all sidecar files independently:

```sh
python3 scripts/verify_firmware.py \
  --archive dist/apple-bcm-firmware-14.0-1-any.pkg.tar.zst \
  --manifest dist/apple-bcm-firmware.manifest.txt \
  --file-list dist/manifest.txt \
  --checksum dist/apple-bcm-firmware-14.0-1-any.pkg.tar.zst.sha256 \
  --sha256sums dist/SHA256SUMS
```

Verification checks the zstd format, minimum archive size, archive SHA256,
expected `usr/lib/firmware/brcm/` layout, exact manifest membership, every
regular-file SHA256, every symlink/hard-link target, and the complete sorted
filename list. The build writes:

- `dist/apple-bcm-firmware-14.0-1-any.pkg.tar.zst`
- `dist/apple-bcm-firmware-14.0-1-any.pkg.tar.zst.sha256`
- `dist/SHA256SUMS`
- `dist/apple-bcm-firmware.manifest.txt`
- `dist/manifest.txt`

## Gentoo source URL

When a legally distributable package has been generated and committed, its
stable branch URL will be:

```text
https://raw.githubusercontent.com/fjghty/apple-bcm-firmware/main/dist/apple-bcm-firmware-14.0-1-any.pkg.tar.zst
```

This checkout does not include the Gentoo overlay ebuild. Do not configure an
ebuild to fetch a release asset until the archive exists, has passed the
verification command above, and its redistribution status is resolved.

## Validation status

The scripts can be exercised with synthetic test data in CI. No macOS Recovery
image has been downloaded or tested in this checkout, and no macOS version is
claimed as tested. A synthetic test is not evidence that a firmware package is
complete or legally redistributable.
