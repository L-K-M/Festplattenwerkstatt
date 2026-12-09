#!/usr/bin/env python3
"""Exercise detached folder creation, conversion and resize on generated inputs."""
import argparse
import os
from pathlib import Path
import runpy
import shutil
import tempfile

helpers = runpy.run_path(str(Path(__file__).with_name("asif-fixture.py")), run_name="fixture_helpers")
run, require, disk_id, identity = (helpers[key] for key in ("run", "require", "disk_id", "image_identity"))
DISK, HDI = helpers["DISK"], helpers["HDI"]


def image_info(path, fmt):
    row = run(DISK, "image", "--plist", "--stdinpassphrase", "info", str(path), structured=True)
    require(row.get("Image Format") == fmt and row.get("Encryption Info", {}).get("Is Encrypted") == 0,
            "unexpected format or encryption state")
    size = row.get("Size Info", {}).get("Total Bytes")
    require(type(size) is int and size > 0, "unavailable capacity")
    return row, size


def attachment(path):
    images = run(HDI, "info", "-plist", structured=True)["images"]
    rows = [row for row in images if row.get("image-path") == str(path)]
    require(len(rows) <= 1, "ambiguous attachment")
    return rows[0] if rows else None


def probe_contents(path, size, directory, payload):
    pin = identity(path)
    require(attachment(path) is None, "the image is already attached")
    mount = directory / "Mounted"
    run(DISK, "image", "--plist", "attach", "--readOnly", "--mountPolicy", "forceMount",
        "--mountPoint", str(mount), str(path), structured=True, write=True)
    try:
        require(identity(path) == pin, "backing identity changed")
        row = attachment(path)
        require(row is not None, "the attachment is missing")
        entities = row["system-entities"]
        require(entities[0]["dev-entry"].startswith("/dev/"), "invalid device path")
        whole = disk_id(entities[0]["dev-entry"][5:])
        info = run(DISK, "info", "-plist", whole, structured=True)
        require(info["Internal"] is False and info["SystemImage"] is False and info["WholeDisk"] is True
                and info["BusProtocol"] == "Disk Image" and info["TotalSize"] == size
                and info["Writable"] is False, "unexpected attached disk")
        owned_mounts = [entity for entity in entities if entity.get("mount-point") == str(mount)]
        require(len(owned_mounts) == 1 and (mount / "Witness.txt").read_bytes() == payload,
                "mounted image contents changed")
        require(attachment(path) == row and identity(path) == pin, "eject scope changed")
        run(DISK, "eject", whole, write=True)
        require(attachment(path) is None and whole not in run(DISK, "list", "-plist", structured=True)["AllDisks"],
                "could not confirm ejection")
    except BaseException:
        print(f"Preserved {path} for attachment recovery.")
        raise


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scratch_root", type=Path)
    args = parser.parse_args()
    require(os.getuid() != 0, "run as a local user without elevation")
    directory = Path(tempfile.mkdtemp(prefix="fpw-extended-", dir=args.scratch_root.resolve(strict=True)))
    try:
        source = directory / "Source"
        source.mkdir()
        payload = b"Festplattenwerkstatt folder image witness\n"
        (source / "Witness.txt").write_bytes(payload)
        asif = directory / "Folder.asif"
        raw = directory / "Converted.img"
        for input_path, output_path, fmt in ((source, asif, "ASIF"), (asif, raw, "RAW")):
            reply = run(DISK, "image", "--plist", "create", "from", "--format", fmt,
                        str(input_path), str(output_path), structured=True, write=True)
            require(reply.get("image-path") == str(output_path) and attachment(output_path) is None,
                    "unexpected created path or attachment")
            identity(output_path)
        before, asif_size = image_info(asif, "ASIF")
        _, raw_size = image_info(raw, "RAW")
        require(asif_size == raw_size, "conversion changed capacity")
        probe_contents(raw, raw_size, directory, payload)
        pin = identity(asif)
        new_size = (asif_size + 16 * 1024 * 1024 + 4095) // 4096 * 4096
        require(attachment(asif) is None and identity(asif) == pin, "resize requires the same detached image")
        # Resize can return an empty or text reply even with --plist.
        # Use fresh image metadata for the actual result.
        run(DISK, "image", "resize", "--image-only", "--size", str(new_size), str(asif), write=True)
        after, observed_size = image_info(asif, "ASIF")
        require(observed_size == new_size and attachment(asif) is None, "resize postcondition mismatch")
        volume_bytes = lambda report: [node["total-space"] for node in report["Partitions"]
                                       if node.get("content-hint") == "Apple_APFS_Volume"]
        require(volume_bytes(before) and volume_bytes(before) == volume_bytes(after),
                "image-only resize changed filesystem capacity")
        probe_contents(asif, observed_size, directory, payload)
        require(set(directory.iterdir()) == {source, asif, raw}
                and attachment(asif) is None and attachment(raw) is None, "unexpected staged data")
        shutil.rmtree(directory)
        print(f"folder_asif={asif_size} converted_raw={raw_size} grown_image={observed_size} witness=unchanged cleanup=confirmed")
    except BaseException:
        print(f"Preserved scratch directory: {directory}")
        raise


if __name__ == "__main__":
    main()
