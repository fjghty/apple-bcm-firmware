#!/usr/bin/env python3
"""Verify the firmware package, file manifest, path list, and checksum."""

import argparse
import hashlib
import os
import subprocess
import sys
import tarfile
import tempfile
from pathlib import PurePosixPath


PREFIX = "usr/lib/firmware/brcm/"
ZSTD_MAGIC = b"\x28\xb5\x2f\xfd"


def fail(message):
    raise ValueError(message)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--archive", required=True)
    parser.add_argument("--manifest", required=True)
    parser.add_argument("--file-list", required=True)
    parser.add_argument("--checksum", required=True)
    parser.add_argument("--sha256sums", required=True)
    parser.add_argument("--min-size", type=int, default=1048576)
    args = parser.parse_args()

    archive_path = os.path.abspath(args.archive)
    size = os.path.getsize(archive_path)
    if size < args.min_size:
        fail(f"archive is too small ({size} bytes; minimum {args.min_size})")
    with open(archive_path, "rb") as stream:
        if stream.read(4) != ZSTD_MAGIC:
            fail("archive is not a zstd-compressed package")

    with open(args.checksum, encoding="utf-8") as stream:
        expected_checksum = stream.read().split()
    if len(expected_checksum) != 2 or expected_checksum[1] != os.path.basename(
        archive_path
    ):
        fail("checksum file must contain this archive's basename and SHA256")
    digest = hashlib.sha256()
    with open(archive_path, "rb") as stream:
        for chunk in iter(lambda: stream.read(1024 * 1024), b""):
            digest.update(chunk)
    if digest.hexdigest() != expected_checksum[0]:
        fail("archive SHA256 does not match checksum file")
    with open(args.sha256sums, encoding="utf-8") as stream:
        sums = stream.read().split()
    if sums != expected_checksum:
        fail("SHA256SUMS does not match the archive checksum file")

    with tempfile.TemporaryDirectory(prefix="apple-bcm-verify-") as work:
        tar_path = os.path.join(work, "archive.tar")
        with open(tar_path, "wb") as output:
            result = subprocess.run(
                ["zstd", "-q", "-d", "-c", archive_path],
                stdout=output,
                stderr=subprocess.PIPE,
                check=False,
            )
        if result.returncode:
            fail("zstd decompression failed: " + result.stderr.decode(errors="replace"))

        with tarfile.open(tar_path, "r:") as archive:
            members = {}
            for member in archive:
                path = PurePosixPath(member.name)
                if (
                    not member.name.startswith(PREFIX)
                    or path.is_absolute()
                    or ".." in path.parts
                ):
                    fail(f"unexpected archive path: {member.name}")
                if member.name in members:
                    fail(f"duplicate archive entry: {member.name}")
                if not (member.isfile() or member.islnk() or member.issym()):
                    fail(f"unexpected archive entry type: {member.name}")
                members[member.name] = member

            records = {}
            with open(args.manifest, encoding="utf-8") as stream:
                manifest_lines = list(stream)
            for line_number, line in enumerate(manifest_lines, start=1):
                fields = line.split()
                if not fields:
                    continue
                if fields[0] == "FILE" and len(fields) == 4 and fields[2] == "SHA256":
                    name, expected = fields[1], fields[3]
                    if name in records:
                        fail(f"duplicate manifest entry: {name}")
                    if len(expected) != 64:
                        fail(f"invalid SHA256 on manifest line {line_number}")
                    member = members.get(name)
                    if member is None or not member.isfile():
                        fail(f"manifest file is absent or not a regular file: {name}")
                    content = archive.extractfile(member)
                    if content is None or hashlib.sha256(content.read()).hexdigest() != expected:
                        fail(f"firmware SHA256 mismatch: {name}")
                    records[name] = ("FILE", None)
                elif fields[0] == "LINK" and len(fields) == 3:
                    name, target = fields[1:]
                    if name in records:
                        fail(f"duplicate manifest entry: {name}")
                    member = members.get(name)
                    if member is None or not (member.islnk() or member.issym()):
                        fail(f"manifest link is absent or not a link: {name}")
                    if member.linkname != target:
                        fail(f"link target mismatch for {name}: {member.linkname}")
                    records[name] = ("LINK", target)
                else:
                    fail(f"malformed manifest line {line_number}")

            if set(records) != set(members):
                missing = sorted(set(members) - set(records))
                extra = sorted(set(records) - set(members))
                fail(f"manifest/archive entries differ; unlisted={missing}, absent={extra}")

            for name, (kind, target) in records.items():
                if kind != "LINK":
                    continue
                member = members[name]
                if member.islnk():
                    target_path = target
                else:
                    target_path = str(PurePosixPath(name).parent / target)
                    target_path = str(PurePosixPath(target_path))
                target_member = members.get(target_path)
                if target_member is None or not target_member.isfile():
                    fail(f"link does not resolve to a regular archive file: {name} -> {target}")

            with open(args.file_list, encoding="utf-8") as stream:
                listed = [line.strip() for line in stream if line.strip()]
            if listed != sorted(members):
                fail("manifest.txt is not the complete sorted archive filename list")

    print(
        f"verified {len(members)} firmware entries "
        f"({size} bytes, SHA256 {digest.hexdigest()})"
    )


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, tarfile.TarError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
