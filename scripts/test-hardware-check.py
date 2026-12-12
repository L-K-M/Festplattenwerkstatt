"""Offline hardware gate tests. No storage tools or device access."""
from pathlib import Path
import plistlib
import runpy
import tempfile
import unittest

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
        self.volume = dict(DeviceIdentifier="disk21s1", Roles=[], Locked=False)
        self.container = dict(ContainerReference="disk21", PhysicalStores=[self.partition], Volumes=[self.volume])

    def validate(self, **changes):
        return gate["validate_tuple"](self.name, self.info, self.entries, self.bridges, [dict(self.row, **changes)])

    def scope(self):
        return gate["check_scope"](self.name, self.layout, self.root, [self.container])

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
