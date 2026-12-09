#!/usr/bin/env python3
"""Exercise the 50 GB ASIF backend on files created by this process."""
import argparse
import hashlib
import os
from pathlib import Path
import plistlib
import pwd
import grp
import re
import stat
import subprocess
import tempfile

DISK = "/usr/sbin/diskutil"
HDI = "/usr/bin/hdiutil"
ENV = {"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"}
DEVICE = re.compile(r"disk[0-9]+(?:s[0-9]+)*\Z")
WHOLE = re.compile(r"disk[0-9]+\Z")
CAPACITY = 50_000_000_000
QUOTA = 1_000_000_000
ROUNDED = 1_000_001_536


def require(predicate, reason):
    if not predicate:
        raise RuntimeError(reason)


def run(tool, *arguments, structured=False, write=False):
    # Only read probes have a subprocess deadline. A timed-out write
    # does not license removal of its file or a second dispatch.
    result = subprocess.run([tool, *arguments], cwd="/", env=ENV,
                            stdin=subprocess.DEVNULL, capture_output=True,
                            timeout=None if write else 10, check=False)
    print(f"{Path(tool).name} {arguments[0]} status={result.returncode}", flush=True)
    require(result.returncode == 0, f"{Path(tool).name} {arguments[0]} failed")
    return plistlib.loads(result.stdout) if structured else result.stdout


def image_identity(path):
    st = path.lstat()
    require(stat.S_ISREG(st.st_mode) and st.st_uid == os.getuid() and st.st_nlink == 1,
            "expected our private image file")
    return st.st_dev, st.st_ino


def disk_id(s):
    require(isinstance(s, str) and DEVICE.fullmatch(s), "invalid device identifier")
    return s


def owned_attachment(path, identity):
    require(image_identity(path) == identity, "backing file changed")
    image_rows = run(HDI, "info", "-plist", structured=True)["images"]
    rows = [row for row in image_rows if row.get("image-path") == str(path)]
    if not rows:
        return None
    require(len(rows) == 1, "ambiguous attachment")
    entries = rows[0]["system-entities"]
    first = entries[0]["dev-entry"]
    require(first.startswith("/dev/") and WHOLE.fullmatch(first[5:]), "expected whole image device")
    device = first[5:]
    info = run(DISK, "info", "-plist", device, structured=True)
    require(info["DeviceIdentifier"] == device and info["WholeDisk"] is True
            and info["Internal"] is False and info["SystemImage"] is False
            and info["BusProtocol"] == "Disk Image" and info["TotalSize"] == CAPACITY,
            "device does not match disposable image")
    require(image_identity(path) == identity, "backing file changed during device probe")
    return rows[0], device


def scope(path, identity):
    attachment = owned_attachment(path, identity)
    require(attachment is not None, "image missing from attachment list")
    row, device = attachment
    listing = run(DISK, "list", "-plist", structured=True)
    disks = listing["AllDisksAndPartitions"]
    physical = [entry for entry in disks if entry["DeviceIdentifier"] == device]
    require(len(physical) == 1, "missing physical image device")
    partitions = {disk_id(part["DeviceIdentifier"]) for part in physical[0]["Partitions"]}
    apfs = run(DISK, "apfs", "list", "-plist", structured=True)
    containers = [entry for entry in apfs["Containers"] if any(
        store["DeviceIdentifier"] in partitions for store in entry["PhysicalStores"])]
    require(len(containers) == 1, "expected one matching APFS container")
    container = containers[0]
    require(len(container["PhysicalStores"]) == 1
            and container["PhysicalStores"][0]["DeviceIdentifier"] in partitions,
            "APFS container reaches beyond this image")
    reference = disk_id(container["ContainerReference"])
    require(reference != device and WHOLE.fullmatch(reference), "invalid APFS reference")
    require(owned_attachment(path, identity) == attachment, "attachment changed during scope probe")
    nodes = partitions | {device, reference} | {disk_id(vol["DeviceIdentifier"]) for vol in container["Volumes"]}
    return row, device, container, listing, nodes


UUID = re.compile(r"[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}")


def redact(value, replacements, key=""):
    if isinstance(value, dict):
        return {k: redact(v, replacements, k) for k, v in value.items()
                if k not in {"SMARTDeviceSpecificKeysMayVaryNotGuaranteed", "image-alias", "hdid-pid"}}
    if isinstance(value, list):
        return [redact(item, replacements, key) for item in value]
    if isinstance(value, str):
        if "path" in key.lower() and value.startswith("/") and not value.startswith("/dev/"):
            return replacements.get(value, "/fixture")
        value = re.sub(r"disk[0-9]+(?:s[0-9]+)*", lambda match: replacements.get(match[0], match[0]), value)
        value = UUID.sub(lambda match: "00000000-0000-0000-0000-" +
                         hashlib.sha256(match[0].lower().encode()).hexdigest()[:12].upper(), value)
        for old, new in replacements.items():
            if not DEVICE.fullmatch(old):
                value = value.replace(old, new)
    return value


def record(target, path, name, quota_name, scope_result, metadata):
    row, device, container, listing, nodes = scope_result
    ref = container["ContainerReference"]
    replacements = {str(path): "/fixture/Two Volumes.asif", name: "Fixture Primary", quota_name: "Fixture Quota",
                    device: "disk70", ref: "disk71"}
    for node in nodes - {device, ref}:
        prefix = device if node.startswith(device + "s") else ref
        require(node.startswith(prefix + "s"), "unexpected descendant")
        replacements[node] = replacements[prefix] + node[len(prefix):]

    # Retain only the documented keys used by this fixture, including all image size keys.
    # In particular never export image aliases, raw path blobs or unrelated host inventory.
    info_keys = set("""DeviceIdentifier VolumeName MediaName BusProtocol WholeDisk Internal SystemImage DiskUUID
        VolumeUUID Mounted Size TotalSize ParentWholeDisk PartitionMapPartitionOffset FilesystemName MountPoint
        Content Writable Ejectable SMARTStatus DeviceBlockSize APFSContainerReference""".split())
    info = [run(DISK, "info", "-plist", disk, structured=True) for disk in sorted(nodes)]
    image_keys = {"Image Format", "Format Description", "Encryption Info", "Size Info", "Partitions", "ASIF Info"}
    filtered = {
        "list": {
            "AllDisksAndPartitions": [item for item in listing["AllDisksAndPartitions"]
                                      if item["DeviceIdentifier"] in {device, ref}],
            "AllDisks": sorted(nodes),
        },
        "apfs": {"Containers": [container]},
        "info": [{k: v for k, v in item.items() if k in info_keys} for item in info],
        "image": {k: v for k, v in metadata.items() if k in image_keys},
        "attachments": {"images": [{"image-path": str(path), "system-entities": [
            {"dev-entry": entry["dev-entry"]} for entry in row["system-entities"]
            if entry.get("dev-entry", "")[5:] in nodes
        ]}]},
    }
    target.write_bytes(plistlib.dumps(redact(filtered, replacements)))


def apfs_changes(path, identity, primary_uuid, extra_uuid, name):
    """Exercise changes on the original attachment while observing a sibling."""
    def current():
        result = scope(path, identity)
        by_uuid = {vol["APFSVolumeUUID"]: vol for vol in result[2]["Volumes"]}
        require(len(by_uuid) == len(result[2]["Volumes"]), "duplicate volume identity")
        require(primary_uuid in by_uuid, "primary volume missing")
        return result, by_uuid

    def volume_scope(volumes):
        return {identity: {key: row.get(key) for key in (
            "DeviceIdentifier", "Name", "Roles", "CapacityQuota", "CapacityReserve", "Locked", "Encryption"
        )} for identity, row in volumes.items()}

    before, volumes = current()
    require(set(volumes) == {primary_uuid, extra_uuid}, "unexpected APFS children")
    primary = disk_id(volumes[primary_uuid]["DeviceIdentifier"])
    extra = disk_id(volumes[extra_uuid]["DeviceIdentifier"])
    mount = run(DISK, "info", "-plist", primary, structured=True).get("MountPoint")
    require(isinstance(mount, str) and mount.startswith("/Volumes/FPW Primary "), "unexpected primary mount")
    witness = Path(mount) / "FPW integration witness.txt"
    payload = b"Festplattenwerkstatt disposable-image witness\\n"
    with witness.open("xb") as stream:
        stream.write(payload)
    check, confirmed = current()
    require(check[1] == before[1] and check[2]["APFSContainerUUID"] == before[2]["APFSContainerUUID"]
            and volume_scope(confirmed) == volume_scope(volumes), "rename scope changed")
    run(DISK, "renameVolume", extra, name, write=True)
    renamed, volumes = current()
    require(renamed[1] == before[1] and renamed[2]["APFSContainerUUID"] == before[2]["APFSContainerUUID"]
            and set(volumes) == {primary_uuid, extra_uuid}
            and volumes[extra_uuid]["Name"] == name, "rename postcondition failed")
    primary_before = run(DISK, "info", "-plist", primary, structured=True)
    check, confirmed = current()
    require(check[1] == before[1] and check[2]["APFSContainerUUID"] == before[2]["APFSContainerUUID"]
            and volume_scope(confirmed) == volume_scope(volumes), "repair scope changed")
    run(DISK, "repairVolume", primary, write=True)
    repaired, volumes = current()
    primary_after = run(DISK, "info", "-plist", primary, structured=True)
    require(repaired[1] == before[1] and repaired[2]["APFSContainerUUID"] == before[2]["APFSContainerUUID"]
            and set(volumes) == {primary_uuid, extra_uuid}
            and primary_before.get("VolumeUUID") == primary_after.get("VolumeUUID")
            and primary_after.get("MountPoint") == mount and witness.read_bytes() == payload,
            "repair scope, mount or witness changed")
    check, confirmed = current()
    require(check[1] == before[1] and check[2]["APFSContainerUUID"] == before[2]["APFSContainerUUID"]
            and volume_scope(confirmed) == volume_scope(volumes) and volumes[extra_uuid]["DeviceIdentifier"] == extra, "delete scope changed")
    run(DISK, "apfs", "deleteVolume", extra, write=True)
    deleted, survivors = current()
    require(deleted[1] == before[1] and deleted[2]["APFSContainerUUID"] == before[2]["APFSContainerUUID"]
            and set(survivors) == {primary_uuid} and witness.read_bytes() == payload,
            "delete did not remove exactly the extra volume or survivor changed")
    print("apfs_changes=rename,repair,delete witness=unchanged mount=restored")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("scratch_root", type=Path)
    parser.add_argument("--record", type=Path, help="write an anonymized fixture to a new pathname")
    parser.add_argument("--verify", action="store_true", help="verify the original disposable volume")
    parser.add_argument("--apfs-changes", action="store_true", help="rename, repair and delete on the private disposable image")
    args = parser.parse_args()
    require(os.getuid() != 0, "run as a local user without elevation")
    if args.record is not None:
        require(not os.path.lexists(args.record), "fixture output already exists")
    uid = pwd.getpwuid(os.getuid())
    print("os_build=" + subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], text=True).strip())
    groups = os.getgrouplist(uid.pw_name, uid.pw_gid)
    print("account=" + ("administrator" if grp.getgrnam("admin").gr_gid in groups else "standard")
          + " access=user-shell")
    directory = Path(tempfile.mkdtemp(prefix="fpw-asif-", dir=args.scratch_root.resolve(strict=True)))
    path = directory / "Two Volumes.asif"
    name = f"FPW Primary {directory.name[-8:]}"
    quota_name = f"FPW Quota {directory.name[-8:]}"
    identity = None
    attachment_attempted = False
    safe_to_remove = False
    interrupted = False
    try:
        reply = run(DISK, "image", "--plist", "create", "blank", "--size", str(CAPACITY),
                    "--format", "ASIF", "--volumeName", name, "--fs", "APFS", str(path),
                    structured=True, write=True)
        require(reply.get("image-path") == str(path), "create returned a different path")
        identity = image_identity(path)
        require(owned_attachment(path, identity) is None, "creation left the image attached")
        metadata = run(DISK, "image", "--plist", "info", str(path), structured=True)
        require(metadata.get("Image Format") == "ASIF" and metadata["Encryption Info"]["Is Encrypted"] == 0
                and metadata["Size Info"]["Total Bytes"] == CAPACITY, "unexpected ASIF metadata")
        file = path.stat()
        print(f"logical_bytes={CAPACITY} file_length={file.st_size} allocated_bytes={file.st_blocks * 512}")
        attachment_attempted = True
        run(DISK, "image", "--plist", "attach", "--mountPolicy", "autoMount", str(path),
            structured=True, write=True)
        pre = scope(path, identity)
        ref = disk_id(pre[2]["ContainerReference"])
        volumes = pre[2]["Volumes"]
        require(len(volumes) == 1 and volumes[0]["Name"] == name, "wrong initial volume")
        original = volumes[0]["APFSVolumeUUID"]
        run(DISK, "apfs", "addVolume", ref, "APFS", quota_name, "-quota", str(QUOTA), write=True)
        post = scope(path, identity)
        require(pre[1] == post[1] and pre[2]["APFSContainerUUID"] == post[2]["APFSContainerUUID"],
                "container identity or attachment changed")
        volumes = post[2]["Volumes"]
        primary = [volume for volume in volumes if volume["APFSVolumeUUID"] == original]
        quota = [volume for volume in volumes if volume["Name"] == quota_name]
        require(len(volumes) == 2 and len(primary) == 1 and len(quota) == 1
                and quota[0]["CapacityQuota"] == ROUNDED, "unexpected quota or APFS layout")
        print(f"quota_requested={QUOTA} quota_observed={ROUNDED} volumes=2")
        if args.verify:
            target = disk_id(primary[0]["DeviceIdentifier"])
            before = run(DISK, "info", "-plist", target, structured=True)
            check = scope(path, identity)
            require(check[1] == post[1] and check[2]["APFSContainerUUID"] == post[2]["APFSContainerUUID"] and target in check[4], "verify target changed")
            run(DISK, "verifyVolume", target, write=True)
            check = scope(path, identity)
            require(check[1] == post[1] and check[2]["APFSContainerUUID"] == post[2]["APFSContainerUUID"] and target in check[4], "post-verify attachment changed")
            after = run(DISK, "info", "-plist", target, structured=True)
            require(before.get("VolumeUUID") == after.get("VolumeUUID") and
                    before.get("MountPoint") == after.get("MountPoint"), "verify changed volume or mount state")
            print("verify=exit-zero mount_state=restored")
        if args.record:
            record(args.record, path, name, quota_name, post, metadata)
        if args.apfs_changes:
            apfs_changes(path, identity, original, quota[0]["APFSVolumeUUID"], quota_name + " Renamed")
    except KeyboardInterrupt:
        interrupted = True
        raise
    finally:
        if identity is not None and not interrupted:
            try:
                attached = owned_attachment(path, identity)
                if attached is not None and attachment_attempted:
                    before_detach = scope(path, identity)
                    require(before_detach[:2] == attached, "detach scope changed")
                    run(DISK, "eject", attached[1], write=True)
                safe_to_remove = owned_attachment(path, identity) is None
                if attached is not None and safe_to_remove:
                    ids = run(DISK, "list", "-plist", structured=True)["AllDisks"]
                    safe_to_remove = attached[1] not in ids
            except Exception as error:
                print(f"cleanup unresolved: {error}")
        if safe_to_remove and image_identity(path) == identity:
            path.unlink()
            directory.rmdir()
            print("cleanup=confirmed")
        else:
            print(f"Preserved scratch directory for inspection: {directory}")
            require(False, "cleanup could not confirm detachment and identity")


if __name__ == "__main__":
    main()
