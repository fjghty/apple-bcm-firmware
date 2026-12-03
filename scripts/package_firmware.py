#!/usr/bin/env python3
"""Re-root a renamed firmware tar and write its content manifest."""

import hashlib
import io
import sys
import tarfile
from pathlib import Path, PurePosixPath


PREFIX = "usr/lib/firmware/brcm"


def safe_name(name):
    path = PurePosixPath(name)
    if path.is_absolute() or len(path.parts) != 1 or path.name in ("", ".", ".."):
        raise ValueError(f"unexpected source archive path: {name!r}")
    return path.name


def main():
    if len(sys.argv) != 5:
        raise SystemExit(
            "usage: package_firmware.py INPUT.tar OUTPUT.tar MANIFEST FILE_LIST"
        )
    source_path, output_path, manifest_path, list_path = map(Path, sys.argv[1:])
    records = []
    names = set()

    with tarfile.open(source_path, "r:") as source, tarfile.open(
        output_path, "w:", format=tarfile.USTAR_FORMAT
    ) as output:
        for member in source:
            basename = safe_name(member.name)
            name = f"{PREFIX}/{basename}"
            if name in names:
                raise ValueError(f"duplicate archive path: {name}")
            names.add(name)

            info = tarfile.TarInfo(name)
            info.uid = info.gid = info.mtime = 0
            info.uname = info.gname = ""
            info.mode = 0o777 if member.issym() else 0o644

            if member.isfile():
                content = source.extractfile(member)
                if content is None:
                    raise ValueError(f"cannot read archive member: {member.name}")
                data = content.read()
                info.type = tarfile.REGTYPE
                info.size = len(data)
                output.addfile(info, io.BytesIO(data))
                digest = hashlib.sha256(data).hexdigest()
                records.append(f"FILE {name} SHA256 {digest}")
            elif member.islnk():
                target = f"{PREFIX}/{safe_name(member.linkname)}"
                info.type = tarfile.LNKTYPE
                info.linkname = target
                output.addfile(info)
                records.append(f"LINK {name} {target}")
            elif member.issym():
                info.type = tarfile.SYMTYPE
                info.linkname = member.linkname
                output.addfile(info)
                records.append(f"LINK {name} {member.linkname}")
            else:
                raise ValueError(
                    f"unsupported source archive member type: {member.name}"
                )

    records.sort(key=lambda line: line.split()[1])
    manifest_path.write_text("\n".join(records) + "\n", encoding="utf-8")
    list_path.write_text(
        "\n".join(line.split()[1] for line in records) + "\n", encoding="utf-8"
    )


if __name__ == "__main__":
    try:
        main()
    except (OSError, tarfile.TarError, ValueError) as error:
        print(f"ERROR: {error}", file=sys.stderr)
        raise SystemExit(1)
