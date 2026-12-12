# Hardware qualification

The hardware preflight is a read-only eligibility check for an operator-designated, expendable USB device. It cannot enroll a device or start a test. No physical storage operation is enabled by a passing result.

Keep the allowlist outside the checkout in a local, owner-only plist (mode 0600). It must be an array of dictionaries with exactly these keys.

| Key | Expected value |
| --- | --- |
| `model` | Drive product name reported by IOBlockStorageDevice |
| `serial` | Drive serial number from the same storage device, unique among connected devices |
| `capacity` | Integer total byte count |
| `bridge` | Nearest USB device vendor and product IDs in the form `USB:vvvv:pppp`, four lowercase hexadecimal digits each |

Bridge serial suffixes and USB locations in the inspector help distinguish ports and enclosures. They cannot substitute for a missing drive serial. A BSD identifier is a lookup key for the current observation only.

Run the offline suite with `python3 scripts/test-hardware-check.py`. On a designated test Mac, the operator can run `scripts/hardware-check.py diskN /absolute/path/to/local.plist` without elevation. The check compares two live reads of the external physical disk, registry identity, allowlist and relevant APFS scope. It refuses incomplete or shared stores, startup stores, locked or role-bearing APFS volumes, unknown bridges and mismatched identities. It deliberately excludes Thunderbolt at this stage.

A separate per-verb implementation must re-resolve the tuple, topology, mount state, protection and scope immediately before each destructive step, bind dispatch to the verified device and compare postconditions with the preview. Never use a previous preflight as authorization. If the designated device or a required identity is absent, stop. Preserve the original media on uncertainty. Record each OS build, target and transport, account, signing and privilege path and observed result in the [qualification log](QUALIFICATION.md).

To inspect an external USB device without an allowlist, use `scripts/hardware-check.py --inspect diskN`. This reads the model, capacity, nearest USB vendor/product pair and presence of a unique storage serial twice. It neither shows the serial nor writes a designation. A USB hub can also have a serial of its own. The preflight follows the I/O Registry tree to the closest USB device, compares the media generation across both trees and checks the startup stores reported by both APFS and the running root volume.

The designated SanDisk 3.2Gen1 on 2026-12-12 reported a USB endpoint serial and no storage serial. Its identity is sufficient to inspect. The destructive test gate refused it. Plugging it into another port does not by itself satisfy this check.
