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
    require(len({row["serial"].casefold() for row in rows}) == len(rows), "duplicate serial in allowlist")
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
    return result, usb_bridges(read(IOREG, "-a", "-l", "-r", "-c", "IOUSBHostDevice"), result)


def usb_bridges(roots, entries):
    # ioreg -r can return just the outer hub. Carry the nearest endpoint
    # down each branch, including through multiple levels of USB hubs.
    bridges = {}
    stack = [(node, None) for node in roots]
    while stack:
        node, endpoint = stack.pop()
        if node.get("IOObjectClass") == "IOUSBHostDevice":
            endpoint = node
        if node.get("Whole") is True and node.get("IOObjectClass") == "IOMedia":
            key = node["BSD Name"]
            require(key in entries and type(node.get("IORegistryEntryID")) is int
                    and node["IORegistryEntryID"] == entries[key][0], "USB media changed during discovery")
            require(endpoint is not None and endpoint.get("bDeviceClass") != 9,
                    "unresolved USB storage endpoint")
            vendor, product = endpoint.get("idVendor"), endpoint.get("idProduct")
            require(all(type(code) is int and 0 < code <= 65535 for code in (vendor, product)),
                    "invalid USB vendor or product")
            require(key not in bridges, "ambiguous USB bridge")
            bridges[key] = f"USB:{vendor:04x}:{product:04x}"
        stack.extend((child, endpoint) for child in node.get("IORegistryEntryChildren", []))
    return bridges


def validate_tuple(disk, info, entries, bridges, allowlist):
    require(info["DeviceIdentifier"] == disk and info["WholeDisk"] is True
            and info["VirtualOrPhysical"] == "Physical" and info["Internal"] is False
            and info["SystemImage"] is False and info["RAIDMaster"] is False and info["RAIDSlice"] is False
            and info["Writable"] is True, "protected or unresolved device")
    entry, serial, model = entries[disk]
    require(type(entry) is int and entry > 0 and model, "unresolved model or generation")
    require(serial, "missing drive serial. A USB endpoint serial alone cannot qualify a destructive test.")
    require(sum(peer[1].casefold() == serial.casefold() for peer in entries.values()) == 1, "serial is duplicated")
    reported = info.get("DeviceSerialNumber")
    require(reported is None or reported.strip() == serial, "drive serial observations disagree")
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
    require(all(re.fullmatch(re.escape(disk) + r"s[0-9]+", part) for part in children - {disk}),
            "unexpected partition parent")
    # diskutil info / uses APFSPhysicalStore. apfs list uses DeviceIdentifier.
    startup = set()
    for item in root["APFSPhysicalStores"]:
        keys = {item[k] for k in ("APFSPhysicalStore", "DeviceIdentifier") if k in item}
        require(len(keys) == 1, "ambiguous startup backing store")
        store = keys.pop()
        require(re.fullmatch(r"disk[0-9]+(?:s[0-9]+)*", store) and store not in startup
                and not store.startswith(disk + "s"), "invalid or protected startup store")
        startup.add(store)
    require(startup and children.isdisjoint(startup), "startup backing store")
    system = [c for c in containers if c["ContainerReference"] == root["APFSContainerReference"]]
    require(len(system) == 1 and len(system[0]["PhysicalStores"]) == len(startup)
            and {p["DeviceIdentifier"] for p in system[0]["PhysicalStores"]} == startup,
            "startup container observations disagree")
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


def inspect_device(disk):
    require(re.fullmatch(r"disk[0-9]+", disk), "expected a whole device identifier")
    listing = read(DISK, "list", "-plist", "external", "physical")
    require(listing["WholeDisks"].count(disk) == 1, "not an external physical disk")
    entries, bridges = registry()
    info = read(DISK, "info", "-plist", disk)
    scope = check_scope(disk, listing, read(DISK, "info", "-plist", "/"),
                        read(DISK, "apfs", "list", "-plist")["Containers"])
    require(info["DeviceIdentifier"] == disk and info["BusProtocol"] == "USB"
            and info["WholeDisk"] is True and info["Internal"] is False
            and info["VirtualOrPhysical"] == "Physical" and info["SystemImage"] is False
            and disk in bridges, "unresolved external USB disk")
    return info, entries, bridges, scope


def observe(disk, allowlist):
    info, entries, bridges, scope = inspect_device(disk)
    return validate_tuple(disk, info, entries, bridges, allowlist), scope


def summary(disk):
    info, entries, bridges, scope = inspect_device(disk)
    identity, serial, model = entries[disk]
    unique = bool(serial) and sum(peer[1].casefold() == serial.casefold() for peer in entries.values()) == 1
    return identity, model, serial, unique, bridges[disk], info["TotalSize"], scope


def fat32_fixture(disk, first):
    # Emit only known constants, validated byte counts and synthetic names.
    # No raw plists, mount paths, volume names, UUIDs, serials or registry IDs.
    _, _, _, unique, _, capacity, scope = first
    partition = disk + "s1"
    require(scope == {disk, partition}, "expected a single FAT32 partition")
    info = read(DISK, "info", "-plist", disk)
    part = read(DISK, "info", "-plist", partition)
    require(info["Content"] == "FDisk_partition_scheme" and info["DeviceIdentifier"] == disk
            and info["Removable"] is True and info["TotalSize"] == capacity
            and info["SMARTStatus"] == "Not Supported"
            and part["DeviceIdentifier"] == partition and part["ParentWholeDisk"] == disk
            and part["Content"] == "Windows_FAT_32" and part["FilesystemType"] == "msdos"
            and part["FilesystemName"] == "MS-DOS FAT32" and part["Removable"] is True
            and part["BusProtocol"] == "USB" and part["Internal"] is False
            and part["MountPoint"].startswith("/Volumes/"), "expected mounted removable USB FAT32 media")
    sizes = {k: part[k] for k in ("PartitionMapPartitionOffset", "Size", "VolumeSize", "FreeSpace")}
    require(all(type(v) is int and 0 <= v <= 2**63 - 1 for v in [capacity, *sizes.values()])
            and sizes["PartitionMapPartitionOffset"] + sizes["Size"] <= capacity
            and sizes["FreeSpace"] <= sizes["VolumeSize"] <= sizes["Size"], "invalid space observations")
    return {
        "provenance": {"build": subprocess.check_output(["/usr/bin/sw_vers", "-buildVersion"], text=True).strip(),
                       "account": "administrator" if 80 in os.getgroups() else "standard",
                       "elevated": False, "uniqueStorageSerial": unique,
                       "commands": ["diskutil info -plist <whole>", "diskutil info -plist <partition>"],
                       "exitCodes": [0, 0]},
        "device": {"DeviceIdentifier": "disk80", "TotalSize": capacity, "Content": "FDisk_partition_scheme",
                   "Internal": False, "BusProtocol": "USB", "Removable": True, "SMARTStatus": "Not Supported"},
        "partition": dict(sizes, DeviceIdentifier="disk80s1", ParentWholeDisk="disk80", BusProtocol="USB",
                          Internal=False, Removable=True, FilesystemName="MS-DOS FAT32", FilesystemType="msdos",
                          Content="Windows_FAT_32", VolumeName="Fixture", MountPoint="/Volumes/Fixture")
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("device")
    parser.add_argument("allowlist", type=Path, nargs="?")
    parser.add_argument("--inspect", action="store_true", help="show USB identity availability without enrollment")
    parser.add_argument("--record-fat32", type=Path, metavar="NEW_FILE",
                        help="save anonymized mounted USB FAT32 observations with --inspect")
    args = parser.parse_args()
    require(args.record_fat32 is None or args.inspect, "recording requires --inspect")
    require(os.getuid() == os.geteuid() != 0, "run preflight without elevation")
    if args.inspect:
        require(args.allowlist is None, "use either --inspect or a local allowlist")
        first = summary(args.device)
        fixture = fat32_fixture(args.device, first) if args.record_fat32 else None
        require(first == summary(args.device), "attachment or scope changed")
        if fixture:
            with args.record_fat32.open("xb") as file:
                plistlib.dump(fixture, file)
        _, model, _, unique, bridge, size, scope = first
        print(f"{ascii(model)}  {size} bytes  {bridge}  {len(scope)} storage objects")
        print("A unique drive serial is visible." if unique else "A unique drive serial is unavailable.")
        print("Inspection only. No device was enrolled.")
        return
    require(args.allowlist is not None, "supply an allowlist or use --inspect")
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
