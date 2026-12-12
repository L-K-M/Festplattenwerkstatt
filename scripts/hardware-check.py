#!/usr/bin/env python3
"""Read-only qualification preflight. No device operations or enrollment."""
import argparse
from pathlib import Path
import os
import plistlib
import re
import stat
import subprocess
import sys

DISK = "/usr/sbin/diskutil"
IOREG = "/usr/sbin/ioreg"


def require(check, reason):
    if not check:
        raise ValueError(reason)


def read(*args):
    return plistlib.loads(subprocess.check_output(
        args, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=10,
        env={"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"}))


def load_allowlist(path):
    fd = os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as file:
        info = os.fstat(fd)
        require(stat.S_ISREG(info.st_mode) and info.st_uid == os.getuid() and info.st_mode & 0o077 == 0
                and info.st_size <= 65536, "use an owner-only local allowlist")
        rows = plistlib.loads(file.read(65537))
    require(type(rows) is list and rows, "empty allowlist")
    for row in rows:
        require(type(row) is dict and set(row) == {"model", "serial", "capacity", "bridge"}
                and type(row["capacity"]) is int and row["capacity"] > 0
                and all(type(row[k]) is str and row[k].strip() for k in ("model", "serial", "bridge")),
                "invalid hardware tuple")
    require(len({row["serial"] for row in rows}) == len(rows), "duplicate serial in allowlist")
    return rows


def media(node):
    if node.get("Whole") is True and node.get("IOObjectClass") == "IOMedia":
        yield node
    for child in node.get("IORegistryEntryChildren", []):
        yield from media(child)


def registry():
    result = {}
    for device in read(IOREG, "-a", "-l", "-r", "-c", "IOBlockStorageDevice"):
        traits = device.get("Device Characteristics", {})
        for drive in media(device):
            disk = drive["BSD Name"]
            require(disk not in result, "ambiguous registry ownership")
            result[disk] = (drive["IORegistryEntryID"], traits.get("Serial Number", "").strip(),
                            traits.get("Product Name", "").strip())
    bridges = {}
    for usb in read(IOREG, "-a", "-l", "-r", "-c", "IOUSBHostDevice"):
        # Walk upward from each disk by visiting only the nearest USB device.
        stack = [usb]
        while stack:
            node = stack.pop()
            if node is not usb and node.get("IOObjectClass") == "IOUSBHostDevice":
                continue
            if node.get("Whole") is True and node.get("IOObjectClass") == "IOMedia":
                key = node["BSD Name"]
                bridge = f"USB:{usb['idVendor']:04x}:{usb['idProduct']:04x}"
                require(bridges.setdefault(key, bridge) == bridge, "ambiguous USB bridge")
            stack.extend(node.get("IORegistryEntryChildren", []))
    return result, bridges


def validate_tuple(disk, info, entries, bridges, allowlist):
    require(info["DeviceIdentifier"] == disk and info["WholeDisk"] is True
            and info["VirtualOrPhysical"] == "Physical" and info["Internal"] is False
            and info["SystemImage"] is False and info["RAIDMaster"] is False and info["RAIDSlice"] is False
            and info["Writable"] is True, "protected or unresolved device")
    entry, serial, model = entries[disk]
    require(type(entry) is int and entry > 0 and serial and model, "unresolved drive serial, model or generation")
    require(sum(peer[1] == serial for peer in entries.values()) == 1, "serial is duplicated")
    require(type(info["TotalSize"]) is int and info["TotalSize"] > 0, "invalid capacity")
    require(info["BusProtocol"] == "USB" and disk in bridges, "unqualified bridge")
    candidate = {"model": model, "serial": serial, "capacity": info["TotalSize"], "bridge": bridges[disk]}
    require(candidate in allowlist, "device tuple is not designated")
    return entry


def check_scope(disk, layout, root, containers):
    drives = [item for item in layout["AllDisksAndPartitions"] if item["DeviceIdentifier"] == disk]
    require(len(drives) == 1, "unresolved whole disk")
    children = {disk} | {item["DeviceIdentifier"] for item in drives[0].get("Partitions", [])}
    require(len(children) == 1 + len(drives[0].get("Partitions", [])), "duplicate partition")
    startup = {item["DeviceIdentifier"] for item in root["APFSPhysicalStores"]}
    require(startup and children.isdisjoint(startup), "startup backing store")
    seen = set()
    scope = set(children)
    for container in containers:
        stores = {item["DeviceIdentifier"] for item in container["PhysicalStores"]}
        if stores.isdisjoint(children):
            continue
        require(len(container["PhysicalStores"]) == len(stores) == 1 and not seen.intersection(stores)
                and container["ContainerReference"] != root["APFSContainerReference"], "protected or shared store")
        seen.update(stores)
        require(container["ContainerReference"] not in scope, "ambiguous container")
        scope.add(container["ContainerReference"])
        for volume in container["Volumes"]:
            roles = {role.lower() for role in volume["Roles"]}
            require(not roles and volume["Locked"] is False,
                    "protected, locked or unrecognized volume role")
            require(not volume.get("MountPoint", "").startswith(("/System/", "/Volumes/.timemachine"))
                    and volume.get("MountPoint") != "/", "protected mount")
            require(volume["DeviceIdentifier"] not in scope, "ambiguous volume")
            scope.add(volume["DeviceIdentifier"])
    for item in drives[0].get("Partitions", []):
        if "APFS" in item.get("Content", ""):
            require(item["DeviceIdentifier"] in seen, "APFS store topology is incomplete")
    return scope


def observe(disk, allowlist):
    require(re.fullmatch(r"disk[0-9]+", disk), "expected a whole device identifier")
    listing = read(DISK, "list", "-plist", "external", "physical")
    require(listing["WholeDisks"].count(disk) == 1, "not an external physical disk")
    entries, bridges = registry()
    identifier = validate_tuple(disk, read(DISK, "info", "-plist", disk), entries, bridges, allowlist)
    scope = check_scope(disk, listing, read(DISK, "info", "-plist", "/"),
                        read(DISK, "apfs", "list", "-plist")["Containers"])
    return identifier, scope


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("allowlist", type=Path)
    args = parser.parse_args()
    require(os.getuid() != 0, "run preflight without elevation")
    rows = load_allowlist(args.allowlist)
    first = observe(args.device, rows)
    require(load_allowlist(args.allowlist) == rows and observe(args.device, rows) == first,
            "designation, attachment or scope changed")
    print("Read-only preflight matched. Every future dispatch requires a new check and a bound target.")


if __name__ == "__main__":
    try:
        main()
    except (KeyError, TypeError, AttributeError, OSError, ValueError, subprocess.SubprocessError) as error:
        print(f"Preflight stopped. {error if type(error) is ValueError else type(error).__name__}", file=sys.stderr)
        sys.exit(1)
