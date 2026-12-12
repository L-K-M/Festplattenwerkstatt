"""Offline hardware gate tests. No storage tools or device access."""
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest
from unittest.mock import patch

gate = runpy.run_path(str(Path(__file__).with_name("hardware-check.py")))


class HardwareGate(unittest.TestCase):
    def setUp(self):
        self.name = "disk20"
        self.row = dict(model="USB SSD", serial="test", capacity=65536, bridge="USB:0001:0002")
        self.info = dict(DeviceIdentifier=self.name, WholeDisk=True, VirtualOrPhysical="Physical",
                         Internal=False, SystemImage=False, RAIDMaster=False, RAIDSlice=False,
                         Writable=True, BusProtocol="USB", TotalSize=self.row["capacity"])
        self.entries = {self.name: (192, "test", "USB SSD")}
        self.bridges = {self.name: self.row["bridge"]}
        self.partition = dict(DeviceIdentifier="disk20s1", Content="Apple_APFS")
        self.layout = dict(AllDisksAndPartitions=[dict(DeviceIdentifier=self.name, Partitions=[self.partition])])
        self.root = dict(APFSPhysicalStores=[dict(DeviceIdentifier="disk0s1")], APFSContainerReference="disk2")
        self.system = dict(ContainerReference="disk2", PhysicalStores=[dict(DeviceIdentifier="disk0s1")])
        self.volume = dict(DeviceIdentifier="disk21s1", Roles=[], Locked=False)
        self.container = dict(ContainerReference="disk21", PhysicalStores=[self.partition], Volumes=[self.volume])

    def validate(self, **changes):
        return gate["validate_tuple"](self.name, self.info, self.entries, self.bridges, [dict(self.row, **changes)])

    def scope(self):
        return gate["check_scope"](self.name, self.layout, self.root, [self.system, self.container])

    def test_exact_tuple_required(self):
        self.assertEqual(self.validate(), 192)
        for field in self.row:
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.validate(**{field: 123 if field == "capacity" else "different"})
        self.entries[self.name] = (193, "", "USB SSD")
        with self.assertRaises(ValueError):
            self.validate()

    def test_same_name_drives(self):
        self.entries["disk22"] = (194, "distinct", "USB SSD")
        self.assertEqual(self.validate(), 192)
        self.entries["disk22"] = (195, "test", "USB SSD")
        with self.assertRaises(ValueError):
            self.validate()

    def test_protected_drive(self):
        for field, value in dict(Internal=True, SystemImage=True, WholeDisk=False, BusProtocol="Thunderbolt",
                                 RAIDMaster=True, RAIDSlice=True, Writable=False, VirtualOrPhysical="Virtual").items():
            original = self.info[field]
            self.info[field] = value
            with self.subTest(field=field), self.assertRaises(ValueError):
                self.validate()
            self.info[field] = original

    def test_topology(self):
        self.assertEqual(self.scope(), {"disk20", "disk20s1", "disk21", "disk21s1"})
        self.container["PhysicalStores"].append(dict(DeviceIdentifier="disk22s1"))
        with self.assertRaises(ValueError):
            self.scope()
        self.container["PhysicalStores"] = []
        with self.assertRaises(ValueError):
            self.scope()
        self.container["PhysicalStores"] = [self.partition]
        self.root["APFSPhysicalStores"].append(self.partition)
        with self.assertRaises(ValueError):
            self.scope()

    def test_observed_startup_store_shape(self):
        self.root["APFSPhysicalStores"] = [dict(APFSPhysicalStore="disk0s1")]
        self.assertIn(self.name, self.scope())
        self.root["APFSPhysicalStores"][0]["DeviceIdentifier"] = "disk20s1"
        with self.assertRaises(ValueError):
            self.scope()
        self.root["APFSPhysicalStores"] = [dict(APFSPhysicalStore="disk1s2")]
        with self.assertRaises(ValueError):
            self.scope()
        self.root["APFSPhysicalStores"] = [dict(APFSPhysicalStore="disk20s3")]
        self.system["PhysicalStores"] = [dict(DeviceIdentifier="disk20s3")]
        with self.assertRaises(ValueError):
            self.scope()

    def test_protected_volume(self):
        for role in ("Data", "System", "Recovery", "Backup", "Unknown"):
            self.volume["Roles"] = [role]
            with self.subTest(role=role), self.assertRaises(ValueError):
                self.scope()
        self.volume.update(Roles=[], Locked=True)
        with self.assertRaises(ValueError):
            self.scope()
        self.volume.update(Locked=False, MountPoint="/")
        with self.assertRaises(ValueError):
            self.scope()

    def test_nested_hubs_and_sibling_drives(self):
        usb = gate["usb_bridges"]
        def endpoint(vendor, product, *children):
            return dict(IOObjectClass="IOUSBHostDevice", idVendor=vendor, idProduct=product,
                        IORegistryEntryChildren=children)
        def drive(name, identity):
            return dict(IOObjectClass="IOMedia", Whole=True, IORegistryEntryID=identity, **{"BSD Name": name})

        self.entries["disk22"] = (194, "distinct", "USB SSD")
        first = endpoint(1, 2, drive(self.name, 192))
        other = endpoint(3, 4, drive("disk22", 194))
        hub = endpoint(5, 6, dict(IORegistryEntryChildren=[endpoint(7, 8, first), other]))
        self.assertEqual(usb([hub], self.entries), {"disk20": "USB:0001:0002", "disk22": "USB:0003:0004"})
        with self.assertRaises(ValueError):
            usb([hub, endpoint(5, 6, drive(self.name, 192))], self.entries)
        with self.assertRaises(ValueError):
            usb([endpoint(1, 2, drive(self.name, 193))], self.entries)
        for field, bad in (("idProduct", None), ("idVendor", True), ("idVendor", 65536), ("bDeviceClass", 9)):
            with self.subTest(field=field, value=bad), self.assertRaises(ValueError):
                usb([endpoint(5, 6, dict(first, **{field: bad}))], self.entries)

    def test_usb_serial_cannot_replace_drive_serial(self):
        self.info["DeviceSerialNumber"] = "different"
        with self.assertRaises(ValueError):
            self.validate()
        self.info["DeviceSerialNumber"] = self.row["serial"]
        self.entries[self.name] = (192, "", self.row["model"])
        with self.assertRaisesRegex(ValueError, "missing drive serial"):
            self.validate()
        self.entries[self.name] = (192, "test", self.row["model"])
        self.entries["disk22"] = (195, "TEST", "Different")
        with self.assertRaisesRegex(ValueError, "duplicated"):
            self.validate()

    def test_fat32_fixture_uses_only_nonidentifying_fields(self):
        record = gate["fat32_fixture"]
        first = (192, "secret", "", False, "USB:0001:0002", 65536, {"disk20", "disk20s1"})
        info = dict(self.info, Content="FDisk_partition_scheme", Removable=True, SMARTStatus="Not Supported",
                    DeviceSerialNumber="secret")
        part = dict(self.partition, ParentWholeDisk="disk20", Content="Windows_FAT_32", FilesystemType="msdos",
                    FilesystemName="MS-DOS FAT32", BusProtocol="USB", Internal=False, Removable=True,
                    VolumeName="secret", MountPoint="/Volumes/secret", VolumeUUID="secret", Size=64512,
                    PartitionMapPartitionOffset=1024, VolumeSize=64000, FreeSpace=32)
        with patch.dict(record.__globals__, read=lambda *args: info if args[-1] == self.name else part), \
                patch("subprocess.check_output", return_value="26A434"):
            result = record(self.name, first)
            self.assertNotIn(b"secret", plistlib.dumps(result))
            self.assertNotIn(b"disk20", plistlib.dumps(result))
            self.assertEqual(result["partition"]["FreeSpace"], 32)
            part["FreeSpace"] = 64001
            with self.assertRaises(ValueError):
                record(self.name, first)
            part.update(FreeSpace=0, ParentWholeDisk="disk21")
            with self.assertRaises(ValueError):
                record(self.name, first)

    def test_explicit_private_designation(self):
        with tempfile.TemporaryDirectory() as directory:
            path = Path(directory) / "allowlist.plist"
            path.write_bytes(plistlib.dumps([self.row]))
            path.chmod(0o644)
            read = gate["load_allowlist"]
            with self.assertRaises(ValueError):
                read(path)
            path.chmod(0o600)
            self.assertEqual(read(path), [self.row])
            for rows in ([], [self.row] * 2, [dict(self.row, capacity=True)], [dict(self.row, serial=" ")]):
                path.write_bytes(plistlib.dumps(rows))
                with self.assertRaises(ValueError):
                    read(path)


if __name__ == "__main__":
    unittest.main()
