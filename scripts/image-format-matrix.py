#!/usr/bin/env python3
"""Record format, encryption and size for private, detached blank images."""
import argparse
import os
from pathlib import Path
import plistlib
import runpy
import shutil
import stat
import subprocess
import tempfile

harness = runpy.run_path(str(Path(__file__).with_name("asif-fixture.py")), run_name="fixture_helpers")
require = harness["require"]
DISK = harness["DISK"]
HDI = harness["HDI"]
ENV = harness["ENV"]

FILESYSTEMS = ["APFS", "ExFAT", "MS-DOS", "None"]
EXTENSIONS = {"ASIF": "asif", "RAW": "img", "UDSB": "sparsebundle"}


def tool(executable, *args, write=False):
    result = subprocess.run([executable, *args], env=ENV, cwd="/", check=False,
                            stdin=subprocess.DEVNULL, capture_output=True, timeout=None if write else 10)
    if result.returncode != 0:
        return result.returncode, None
    return result.returncode, plistlib.loads(result.stdout)


def disk_images():
    status, response = tool(HDI, "info", "-plist")
    require(status == 0 and isinstance(response.get("images"), list), "cannot check active attachments")
    return response["images"]


def measure(path, fmt):
    info = path.lstat()
    require(info.st_uid == os.getuid(), "unexpected output owner")
    if fmt != "UDSB":
        require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, "expected a single-file image")
        return info.st_size, info.st_blocks * 512
    require(stat.S_ISDIR(info.st_mode), "expected a sparse bundle")
    file_length, allocated = 0, 0
    for child in path.rglob("*"):
        entry = child.lstat()
        require(entry.st_uid == os.getuid() and (stat.S_ISDIR(entry.st_mode) or stat.S_ISREG(entry.st_mode)),
                "unexpected bundle member")
        if stat.S_ISREG(entry.st_mode):
            require(entry.st_nlink == 1, "unexpected hard link")
            file_length += entry.st_size
            allocated += entry.st_blocks * 512
    return file_length, allocated


def run_case(root, fmt, fs):
    size = 256_000_000
    stage = Path(tempfile.mkdtemp(prefix="fpw-format-", dir=root))
    dest = stage / ("Blank." + EXTENSIONS[fmt])
    try:
        status, reply = tool(DISK, "image", "--plist", "create", "blank", "--size", str(size),
                             "--format", fmt, "--volumeName", "FPWMATRIX", "--fs", fs, str(dest), write=True)
        if status != 0:
            if not list(stage.iterdir()):
                stage.rmdir()
            print(f"{fmt}/{fs}: create_status={status} stage_preserved={stage.exists()}")
            return False
        require(reply.get("image-path") == str(dest) and list(stage.iterdir()) == [dest], "created a different path")
        require(not any(str(row.get("image-path", "")).startswith(str(stage) + "/") for row in disk_images()),
                "a stage object is still attached")
        length, allocated = measure(dest, fmt)
        status, report = tool(DISK, "image", "--plist", "--stdinpassphrase", "info", str(dest))
        require(status == 0, "could not inspect blank image")
        observed_format = report.get("Image Format")
        logical = report.get("Size Info", {}).get("Total Bytes")
        encrypted = report.get("Encryption Info", {}).get("Is Encrypted")
        require(type(logical) is int and logical == size and encrypted == 0, "size or encryption did not match")
        require(observed_format == fmt, "format does not match: " + str(observed_format))
        detected = [item.get("content-hint") for item in report.get("Partitions", [])]
        require(not any(str(row.get("image-path", "")).startswith(str(stage) + "/") for row in disk_images()),
                "attachment appeared during inspection")
        if fmt == "UDSB":
            shutil.rmtree(dest)
        else:
            dest.unlink()
        stage.rmdir()
        print(f"{fmt}/{fs}: logical={logical} length={length} allocated={allocated} content={detected} cleanup=confirmed")
        return True
    except Exception as failure:
        print(f"{fmt}/{fs}: {failure}. Preserved stage: {stage}")
        return False


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scratch_root", type=Path)
    parser.add_argument("--format", action="append", choices=EXTENSIONS)
    parser.add_argument("--filesystem", action="append", choices=FILESYSTEMS)
    args = parser.parse_args()
    require(os.getuid() != 0, "run as a local user without elevation")
    root = args.scratch_root.resolve(strict=True)
    records = [run_case(root, fmt, filesystem)
               for fmt in args.format or EXTENSIONS for filesystem in args.filesystem or FILESYSTEMS]
    if not all(records):
        raise SystemExit(1)


if __name__ == "__main__":
    main()
