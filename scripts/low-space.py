#!/usr/bin/env python3
"""Exercise low-space preflight on a small disposable filesystem, never the host."""
import argparse
from pathlib import Path
import os
import runpy
import subprocess
import tempfile

helpers = runpy.run_path(str(Path(__file__).with_name("asif-fixture.py")), run_name="fixture_helpers")
run, require, disk_id, identity = (helpers[key] for key in ("run", "require", "disk_id", "image_identity"))
DISK, HDI = helpers["DISK"], helpers["HDI"]


def attachments(path):
    return [row for row in run(HDI, "info", "-plist", structured=True)["images"]
            if row.get("image-path") == str(path)]


def main():
    args = argparse.ArgumentParser(description=__doc__)
    args.add_argument("directory", type=Path)
    options = args.parse_args()
    require(os.getuid() != 0, "run as a local user")
    root = Path(tempfile.mkdtemp(dir=options.directory.resolve(strict=True), prefix="fpw-space-"))
    path, mount = root / "Small.dmg", root / "Mounted"
    print(f"Test directory {root}", flush=True)
    run(HDI, "create", "-size", "20m", "-fs", "HFS+", "-volname", "FPW Small", str(path), write=True)
    pin = identity(path)
    require(not attachments(path), "unexpected attachment after create")
    run(DISK, "image", "--plist", "attach", "--nobrowse", "--mountPoint", str(mount),
        "--mountPolicy", "forceMount", str(path), structured=True, write=True)
    rows = attachments(path)
    require(len(rows) == 1, "unresolved attachment")
    entities = rows[0]["system-entities"]
    entry = entities[0]["dev-entry"]
    require(entry.startswith("/dev/"), "missing device path")
    whole = disk_id(entry[5:])

    def confirm():
        info = run(DISK, "info", "-plist", whole, structured=True)
        require(info["DeviceIdentifier"] == whole and info["WholeDisk"] is True
                and info["BusProtocol"] == "Disk Image" and info["SystemImage"] is False
                and info["Internal"] is False and 0 < info["TotalSize"] <= 32_000_000,
                "unexpected device scope")
        require(sum(e.get("mount-point") == str(mount) for e in entities) == 1 and os.path.ismount(mount)
                and mount.stat().st_dev != root.stat().st_dev and attachments(path) == rows and identity(path) == pin,
                "test mount changed")

    confirm()
    try:
        env = dict(os.environ, FPW_LOW_SPACE_DIR=str(mount), FPW_LOW_SPACE_DISK=whole,
                   FPW_LOW_SPACE_DEVICE=str(mount.stat().st_dev))
        subprocess.run(["swift", "test", "--scratch-path", str(root.parent / "fpw-low-space-build"),
                        "-Xswiftc", "-warnings-as-errors", "-Xcc", "-Werror"],
                       env=env, check=True)
    finally:
        confirm()
        run(DISK, "eject", whole, write=True)
        require(not attachments(path) and whole not in run(DISK, "list", "-plist", structured=True)["AllDisks"]
                and not mount.exists() and identity(path) == pin, "cleanup unconfirmed, retain original image")
        path.unlink()
        root.rmdir()
        print("cleanup=confirmed")


if __name__ == "__main__":
    main()
