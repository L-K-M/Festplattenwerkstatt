# Storage fixture index

| Fixture | Environment | Structured sources |
| --- | --- | --- |
| [two-volume-asif.plist](two-volume-asif.plist) | 2026-12-08, macOS 27.0.1 build 26A434, arm64, administrator account without elevation, disposable user-owned ASIF | `diskutil image --plist create blank --size 50000000000 --format ASIF --volumeName <name> --fs APFS <image>`, then `diskutil image --plist info <image>`, `diskutil image --plist attach --mountPolicy autoMount <image>`, `hdiutil info -plist`, `diskutil list -plist`, `diskutil apfs list -plist` and `diskutil info -plist <node>`. |
| [usb-fat32.plist](usb-fat32.plist) | 2026-12-12, macOS 27.0.1 build 26A434, arm64, administrator account without elevation, designated SanDisk USB flash drive | `diskutil info -plist <whole>` and `diskutil info -plist <partition>`. Both exited zero. Mounted MBR/FAT32, SMART unsupported and no storage serial. |

In the ASIF fixture, the extra volume was created with `diskutil apfs addVolume <container> APFS <name> -quota 1000000000`. The observed quota was 1,000,001,536 bytes. The original volume was checked with `diskutil verifyVolume <volume>`. Exit status was zero and fresh structured reads showed the same mount point. The backing file was removed after `diskutil eject <image-device>` exited zero and attachment and inventory reads confirmed removal. The initial image length was 16,777,216 bytes, with 13,828,096 bytes allocated.

Only the test image's graph is included. The generator replaces BSD identifiers and UUIDs, uses stable fixture volume names and a synthetic backing path, and removes host-specific metadata. The disk image itself is regenerated on demand.

To record a new USB fixture on a designated test Mac, run `scripts/hardware-check.py --inspect diskN --record-fat32 /private/scratch/new.plist` with a new output path outside the test device. The recorder checks for one mounted FAT32 partition, validates the reported sizes, and repeats identity and scope inspection. It keeps the whole-device, partition and filesystem byte counts separate. The file has synthetic device names, a synthetic label and mount point, and no registry ID, UUID, serial or host path. Check the result before committing it. Recording does not enroll hardware or enable operations. The checked-in fixture is enough to run the offline tests.

Run the local exit test on the reference Mac with a writable private scratch directory.

```sh
swift test -Xswiftc -warnings-as-errors -Xcc -Werror &&
  scripts/asif-fixture.py /path/to/private/scratch --verify
```

Add `--record /path/to/new.plist` to regenerate the golden input. Review the diff for identifying information and verify the changes with the decoder tests.

Pass `--apfs-changes` to exercise rename, repair and deletion in the same disposable two-volume image. The harness rechecks the backing file, APFS container and affected volumes. It confirms that repair restored the mount and that the surviving primary volume retains a known witness file. Pass `--verify` for the original mounted-volume checker test.

Run `scripts/image-format-matrix.py /path/to/private/scratch` to exercise clean blank creation with RAW, ASIF and UDSB, each paired with APFS, ExFAT, MS-DOS and no filesystem. It validates the returned path and observes capacity, format, encryption, partition hints, file length, allocated space and detachment. For ExFAT and MS-DOS the detached metadata on the reference build reported the same Microsoft Basic Data content hint. The signed RAW path now checks the GPT and boot sector independently. ASIF and UDSB with these filesystems remain unqualified.

The extended backend probe is `scripts/extended-images.py /path/to/private/scratch`. It checks a generated folder's witness after ASIF-to-RAW conversion and after detached ASIF image-only growth, then verifies both disposable attachments are gone before cleaning up.

## Additional reference checks on 26A434

Use an absolute, private scratch directory on local storage. The harnesses create unique test folders. Inspect preserved folders after a refusal. Never clean up a disk by guessing its current BSD name.

```sh
scratch=/path/to/private/scratch
FPW_LIVE_IMAGE_DIR="$scratch" scripts/low-space.py "$scratch"
python3 scripts/test-hardware-check.py
```

The first command runs the package suite and all four live tests in two passes. It serializes the tests so one test cannot mistake another test’s descriptor attachment for an unowned source. The map test changes seven bytes individually in a generated RAW image, restores each byte, then swaps the source path before a repair request. The replacement and destination must remain untouched. It creates a disposable 20 MiB HFS+ image with `hdiutil create`, uses `diskutil image --plist attach --nobrowse --mountPoint <private> --mountPolicy forceMount`, checks mount and image identity, and exercises insufficient-space refusal before creation. It then fills only the checked disposable volume through a pinned descriptor, with a 32 MB cap, and verifies that journal ENOSPC preserves the previous record and refuses a new dispatch. A separate disposable image tests publication, interrupted observation and source and destination replacement. The second pass creates a 64 MiB HFS+ volume, verifies the attachment and mount, then uses the normal executor to request a 128 MiB unformatted RAW file. The journal stays outside the small volume. On 26A434 the tool returned 1, left the private stage empty and published no file. Reopening the journal, checking the empty stage and submitting the same job ID returned the recorded failure. The wrapper confirms removal before cleanup and preserves failed test volumes for inspection. The hardware tests use synthetic inputs entirely offline.

### Apple Development process probe

This is a separately compiled test entry point. Always use a separate derived-data directory. Never install or distribute the probe. The normal application does not accept these arguments.

```sh
xcodegen generate
xcodebuild -scheme Festplattenwerkstatt -configuration Release \
  -derivedDataPath "$scratch/SignedProbe" CODE_SIGN_STYLE=Manual \
  DEVELOPMENT_TEAM=293A48LC7B CODE_SIGN_IDENTITY="Apple Development" \
  SWIFT_ACTIVE_COMPILATION_CONDITIONS=FPW_QUALIFICATION build
app="$scratch/SignedProbe/Build/Products/Release/Festplattenwerkstatt.app"
codesign --verify --deep --strict "$app"
"$app/Contents/MacOS/Festplattenwerkstatt" "$scratch"
```

Run under each account with read and execute access to the verified probe and a private writable scratch directory for that account. It accepts a parent directory only. It generates a new journal and all of its own test files. The signed probes, GUI observations and exact test environment are recorded in [qualification evidence](../docs/QUALIFICATION.md).

| Signed operation | Execution and postcondition |
| --- | --- |
| Create | `diskutil image --plist create blank --size <bytes> --format <ASIF or RAW> --fs <APFS or None> [--volumeName <name>] <stage>`. Inspect path, detached image metadata, allocation and exclusive publication. |
| Inspect | `diskutil image --plist --stdinpassphrase info /dev/fd/<inherited>` with closed stdin. Verify the file version and path identity again. |
| Convert | `diskutil image --plist --stdinpassphrase create from --format RAW /dev/fd/<source> <stage>`. Validate detached source, unchanged source version, exact capacity, layout and RAW file length. |
| Attach | `diskutil image --plist --stdinpassphrase attach --readOnly --mountPolicy noMount /dev/fd/<inherited>`. Corroborate the device set with `hdiutil info -plist`, I/O Registry and device detail. |
| Mount at attach | For unchanged single-volume APFS files with a matching creation record, replace `--mountPolicy noMount` with `--nobrowse --mountPolicy forceMount`. Still read-only. Check the one reported mount against the attachment, device, filesystem owner, source and local, read-only and no-browse flags. |
| Unmount Volume | Pin the checked mount at preview with `O_EVTONLY`, check scope and identity at dispatch and call `funmount(fd, 0)`. Expect EBUSY with an independent holder. Confirm still mounted, retry explicitly after closing the holder and verify the device remains attached without mounts. Refuse stale plans. |
| Verify | `fsck_apfs -n -W /dev/fd/<raw-store>`. Check scope and unmounted state again after exit. |
| Eject | SDK `DKIOCEJECT` on a verified open whole-image block handle. Expect busy with a holder, confirmed removal after explicit retry, and refusal of a stale confirmation on reattachment. |
| Encrypted image | Add `--stdinpassphrase --encrypt` to blank ASIF creation or `--encrypt` to ASIF conversion. Feed a generated secret through private stdin. Check AES-256 metadata and reopen. Test a wrong value before attaching with the right value. Confirm no secret in the journal or export. |
| Repair a copy | Convert into a new staged RAW. Verify the protective MBR, GPT geometry, CRCs and single APFS extent. Copy the extent to an unlinked regular file, run `fsck_apfs -y -W /dev/fd/<store>` then `fsck_apfs -n -W /dev/fd/<store>`. Check GPT again and inspect the output before publication. |
| Verify partition map | Check the two GPTs in a detached RAW file and pin its version through the check. |
| Grow ASIF copy | Make a new staged ASIF. Run `diskutil image --stdinpassphrase resize --size <bytes> /dev/fd/<staged>`. Compare image, partition, container and volume sizes, name and format before publishing. |
| Rename APFS volume | For setup only, create a 256 MB ASIF and use `diskutil image --plist --stdinpassphrase attach --mountPolicy forceMount <fixture>`. Preview, eject and reattach. Reject the stale preview. A fresh plan uses `fsetattrlist` on the held APFS mount. Observe the Unicode name both live and after harness ejection. The app does no writable attachment or ejection for rename. |
| Skip snapshots | Use `fsck_apfs -n -W -S /dev/fd/<raw-store>` with the same scope and postcondition checks as Verify. The generated test volumes contain no deliberately seeded snapshots. |
| RAW basic data | Use `--format RAW` with `--fs ExFAT` or `--fs MS-DOS` at 256 MB and 50 GB. Check the partition type, boot signature and filesystem-specific fields. Attach read-only without mounts, validate the live partition, eject and refuse stale plans after reattachment. |
