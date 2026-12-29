# Festplattenwerkstatt

A native macOS storage browser and disk image utility under development. [PLAN.md](PLAN.md) defines the release gates. The [qualification log](docs/QUALIFICATION.md) separates local checks from distribution and hardware evidence.

## Using the app

- The disk map under a disk's name draws the whole device at true scale. Point along it to open partitions too thin to see; the line below the map names what is under the pointer and how much the map enlarges it. Click a partition, or use the arrow keys, Return and Escape, to open its volumes and close them again. Under a volume with a quota or reserve, dimension lines show its limits. Previews of unmount, verify, eject and rename draw the map at true scale and hatch what will change. Settings (⌘,) can turn off the app's sounds.
- Each physical drive wears a plate: four characters and a coloured band derived from its serial number, so it keeps the same plate in any port while diskN names are reused. The inspector's Identity section says where the plate comes from or why a drive has none, and compares a drive with any other connected drive of the same model and capacity. **File → Print Drive Labels** (⌘P) prints a sticker for each plated drive. A plate is a reminder, not proof: check the serial number and volumes before changing a drive. An unplugged drive's row stays, marked with the time it was removed, until you select something else or plug the same drive back in.
- Compare devices in independent disk windows. Use ⌘F to filter the sidebar, Escape to clear it and ⇧⌘O to open the selection in another window. Select a partition in the map or its table. The APFS inspector shows shared free space once per container and lists each volume’s consumption separately.
- Choose **File → New Disk Image** (⌥⌘N). Settings (⌘,) sets the starting unit for new images. Enter a size such as `50 GB`, or drag the blank beside the form to size it, snapping to common sizes (hold Option to size freely). ↑ and ↓ in the size field step between those sizes. Choose Apple Sparse Image or Raw Image, then APFS or no filesystem. A bar shows how much the image can take of the destination volume. The preview compares the request with the aligned logical size. Save to a **new** local file. Existing files are preserved.
- Choose **Inspect Image** or open a local `.asif` or `.img` file. Compare the logical capacity, file length and actual space allocated. **Attach Read-Only** (⌥⌘A) leaves the volumes unmounted by default. **Show in Disks** opens the attached device in its own window.
- To read files, select **Mount APFS Volume Read-Only** before attaching. This option requires an unchanged APFS image created here and its original creation record in Activity. The volume mounts without opening a Finder window. **Unmount Volume** (⌥⌘U) leaves the image attached. If the volume is busy, close its open files and try again.
- **Verify APFS Container** (⌥⌘V) checks the unmounted container and its volume. **Eject Image** (⌥⌘E) checks every related device and requires removal to be observed. Only verified, app-managed attachments qualify. A busy image stays attached.
- For a detached ASIF, **Convert to RAW** creates a separate `.img` file. Allow space for the full logical size. Inspect the new copy after creation.
- Open **Window → Activity** (⌥⌘0) to see jobs and blockers, cancel queued work, recheck interrupted jobs or preview and export redacted diagnostics. Filter by job ID, device, name, operation or phase. **Unfinished Only** includes unresolved jobs. Times start when you submit a job, including time in the queue. Closing a disk window leaves its jobs running.
- **Clear Finished Jobs** applies across Activity, including hidden results. Removing an image’s creation record can prevent mounting it here.

For USB drives, the inspector distinguishes the whole device, partition size and usable filesystem space. The USB product, port and serial suffix can help identify a device. To check a test drive from Terminal, run `scripts/hardware-check.py --inspect diskN` with its current whole-device identifier. See the [hardware procedure](docs/HARDWARE.md) for the additional requirements for destructive tests.

The image operations above require an Apple Development build signed for team `293A48LC7B`, running on Apple silicon without elevation. The tested accounts depend on the exact macOS build.

| macOS | Build | Signed image operations |
| --- | --- | --- |
| 27.0.1 | 26A434 | Administrator and standard account |
| 27.2.1 | 26B131 | Administrator account |

The table covers plain APFS and unformatted images. Other builds retain read-only discovery. The following additional operations require the signed administrator path on one of the two listed builds.

| Task | Where to start | Scope |
| --- | --- | --- |
| Encrypt a blank image | **New Disk Image → Encrypt Image (AES-256)** | ASIF with one APFS volume. Enter and confirm a password in the preview. |
| Read an encrypted ASIF | **Open Image → Open Encrypted Image** | Enter the password to inspect, then again to attach read-only. Keep the password safe. The app has no password recovery. |
| Encrypt an existing image | Open a detached, plain single-volume APFS image and choose **Image Actions → Encrypt Copy** | Creates a separate AES-256 ASIF. The original remains unencrypted. |
| Check the partition map | **Image Actions → Verify Partition Map** | Checks both GPT copies and partition boundaries for the supported detached RAW APFS layout. This gives no filesystem verdict. |
| Repair an APFS copy | **Image Actions → Repair APFS Copy** | Detached RAW or ASIF input with one APFS volume. Choose a new RAW destination. Allow twice the image’s logical capacity in free space. The copy must pass an independent check. Repair can discard data. |
| Grow an image | **Image Actions → Grow ASIF Copy** | The new ASIF and its APFS container grow together. Use a larger size divisible by 4,096 bytes. |
| Rename a mounted volume | Select the volume in **Disks → Disk → Rename APFS Volume** | Changes the original. Use a local ASIF that you own and that macOS has already mounted writable under `/Volumes`. It must have a single unencrypted APFS volume without a special role or group. The app’s own read-only attachment cannot be renamed. Review the image path, UUID, mount point and names. Saved paths can break. |
| Skip snapshots in Verify | **Disk → Verify Without Snapshots** | Managed unmounted APFS image. Use the ordinary Verify command to include snapshots. |
| Create a FAT image | Choose **Raw Image** first, then **ExFAT** or **MS-DOS** | 256 MB through 50 GB. Use 1–11 uppercase ASCII letters, digits or underscores. Supports read-only attachment without mounting and checked ejection. |

The physical device commands remain unavailable. In-place repair, APFS add and delete, external unlock, erase, partition changes, snapshot deletion, folder and device imaging, restore and RAID operations still need implementation or qualification. There is no privileged helper or public release.

## Build and test

Use XcodeGen and the shared scheme. The generated project and Info.plist stay outside version control. Give each checkout its own build directory.

```sh
xcodegen generate
xcodebuild -scheme Festplattenwerkstatt -configuration Debug -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO build
swift test -Xswiftc -warnings-as-errors -Xcc -Werror
python3 scripts/test-hardware-check.py
python3 scripts/test-localization.py
```

For a locally signed build replace `CODE_SIGNING_ALLOWED=NO` with `CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=293A48LC7B CODE_SIGN_IDENTITY="Apple Development"` if the matching identity is available. Debug and Release configurations use the same signing and build checks. A Debug app launched with `FPW_FIXTURE` set to the absolute golden fixture path displays its recorded inventory.

See the [fixture and live test commands](fixtures/VERBS.md), [decision log](docs/DECISIONS.md), [hardware procedure](docs/HARDWARE.md) and [distribution procedure](docs/DISTRIBUTION.md).

## Release builds

A manual run of **Release packages** tests and archives the unsigned Release build.
A version tag on main matching the built app (for example `v0.1`) also stages
the archive and its SHA-256 checksum in a new draft for internal qualification.
Do not publish the unsigned archive. Follow [the distribution requirements](docs/DISTRIBUTION.md)
and [the exit tests](PLAN.md) before preparing a signed preview.
