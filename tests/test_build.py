#!/usr/bin/env python3
"""Exercise the existing build entry point with synthetic, non-firmware data."""

import hashlib
import io
import os
import pathlib
import shutil
import subprocess
import tarfile
import tempfile


ROOT = pathlib.Path(__file__).resolve().parents[1]


def main():
    with tempfile.TemporaryDirectory(prefix="apple-bcm-test-") as directory:
        work = pathlib.Path(directory)
        source = work / "source" / "usr" / "share" / "firmware"
        binary = b"".join(
            hashlib.sha256(str(index).encode("ascii")).digest()
            for index in range(65536)
        )

        for stepping in ("B2", "B3"):
            wifi = source / "wifi" / f"C-4364__s-{stepping}"
            wifi.mkdir(parents=True, exist_ok=True)
            (wifi / "P-2-1.trx").write_bytes(binary)

        bluetooth = source / "bluetooth"
        bluetooth.mkdir(parents=True)
        (bluetooth / "bcm4377b3_PCIE_macOS_Formosa_GEN.bin").write_bytes(
            b"bluetooth-firmware-test"
        )

        outputs = [
            work / f"build-{index}" / "apple-bcm-firmware-14.0-1-any.pkg.tar.zst"
            for index in (1, 2, 3)
        ]
        environment = os.environ.copy()
        for output in outputs:
            output.parent.mkdir()
        for output in outputs[:2]:
            subprocess.run(
                [
                    str(ROOT / "build-firmware.sh"),
                    "--firmware-dir",
                    str(work / "source"),
                    "--output",
                    str(output),
                ],
                cwd=ROOT,
                env=environment,
                check=True,
            )

        fake_bin = work / "mock-bin"
        fake_bin.mkdir()
        fake_7z = fake_bin / "7z"
        fake_7z.write_text(
            "#!/usr/bin/env python3\n"
            "import pathlib, shutil, sys\n"
            "output = next(arg[2:] for arg in sys.argv if arg.startswith('-o'))\n"
            "target = pathlib.Path(output) / 'macOS Base System/usr/share/firmware'\n"
            f"shutil.copytree({str(source)!r}, target)\n"
            "print('ERROR: Dangerous symbolic link path was ignored : /System/test')\n"
            "raise SystemExit(2)\n",
            encoding="utf-8",
        )
        fake_7z.chmod(0o755)
        dmg = work / "synthetic.dmg"
        dmg.write_bytes(b"synthetic test input")
        environment["PATH"] = str(fake_bin) + os.pathsep + environment["PATH"]
        subprocess.run(
            [
                str(ROOT / "build-firmware.sh"),
                "--dmg",
                str(dmg),
                "--output",
                str(outputs[2]),
            ],
            cwd=ROOT,
            env=environment,
            check=True,
        )

        first, second, recovery_build = outputs
        assert first.read_bytes() == second.read_bytes()
        assert first.read_bytes() == recovery_build.read_bytes()
        assert first.stat().st_size > 1048576
        checksum = pathlib.Path(str(first) + ".sha256")
        sums = first.parent / "SHA256SUMS"
        manifest = first.parent / "apple-bcm-firmware.manifest.txt"
        file_list = first.parent / "manifest.txt"
        assert checksum.is_file()
        assert sums.is_file()

        tar_bytes = subprocess.run(
            ["zstd", "-q", "-d", "-c", str(first)],
            check=True,
            stdout=subprocess.PIPE,
        ).stdout
        with tarfile.open(fileobj=io.BytesIO(tar_bytes), mode="r:") as archive:
            members = archive.getmembers()
            assert members
            assert all(
                member.name.startswith("usr/lib/firmware/brcm/")
                for member in members
            )
            assert any(member.issym() for member in members)

        original_checksum = checksum.read_text()
        checksum.write_text("0" * 64 + "  " + first.name + "\n")
        result = subprocess.run(
            [
                "python3",
                str(ROOT / "scripts/verify_firmware.py"),
                "--archive",
                str(first),
                "--manifest",
                str(manifest),
                "--file-list",
                str(file_list),
                "--checksum",
                str(checksum),
                "--sha256sums",
                str(sums),
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
            check=False,
        )
        checksum.write_text(original_checksum)
        assert result.returncode != 0


if __name__ == "__main__":
    main()
