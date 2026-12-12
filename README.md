# Festplattenwerkstatt

A native macOS storage browser and disk image utility under development. [PLAN.md](PLAN.md) defines the release gates. The [qualification log](docs/QUALIFICATION.md) separates local checks from distribution and hardware evidence.

## Using the app

- Compare devices in independent disk windows. Select a partition in the map or its table. The APFS inspector shows shared free space once per container and lists each volume’s consumption separately.
- Choose **File → New Disk Image** (⌥⌘N). Enter a size such as `50 GB`, choose Apple Sparse Image or Raw Image, then APFS or no filesystem. The preview compares the request with the aligned logical size. Save to a **new** local file. Existing files are preserved.
- Choose **Inspect Image** or open a local `.asif` or `.img` file. Compare the logical capacity, file length and actual space allocated. **Attach Read-Only** (⌥⌘A) leaves the volumes unmounted by default. **Show in Disks** opens the attached device in its own window.
- To read files, select **Mount APFS Volume Read-Only** before attaching. This option requires an unchanged APFS image created here and its original creation record in Activity. The volume mounts without opening a Finder window. **Unmount Volume** (⌥⌘U) leaves the image attached. If the volume is busy, close its open files and try again.
- **Verify APFS Container** (⌥⌘V) checks the unmounted container and its volume. **Eject Image** (⌥⌘E) checks every related device and requires removal to be observed. Only verified, app-managed attachments qualify. A busy image stays attached.
- For a detached ASIF, **Convert to RAW** creates a separate `.img` file. Allow space for the full logical size. Inspect the new copy after creation.
- Open **Window → Activity** (⌥⌘0) to see jobs and blockers, cancel queued work, recheck interrupted jobs or preview and export redacted diagnostics. Closing a disk window leaves its jobs running.

For USB drives, the inspector distinguishes the whole device, partition size and usable filesystem space. The USB product, port and serial suffix can help identify a device. To check a test drive from Terminal, run `scripts/hardware-check.py --inspect diskN` with its current whole-device identifier. See the [hardware procedure](docs/HARDWARE.md) for the additional requirements for destructive tests.

The image operations above require an Apple Development build signed for team `293A48LC7B`, running on Apple silicon without elevation. The tested accounts depend on the exact macOS build.

| macOS | Build | Signed image operations |
| --- | --- | --- |
| 27.0.1 | 26A434 | Administrator and standard account |
| 27.2.1 | 26B131 | Administrator account |

Attachment requires a matching single-file format and an unencrypted, single-volume APFS or unformatted layout. Other builds retain read-only discovery. External lifecycle operations, repair, erase, partitioning, APFS changes and encryption are withheld. There is no privileged helper or public release.

## Build and test

Use XcodeGen and the shared scheme. The generated project and Info.plist stay outside version control. Give each checkout its own build directory.

```sh
xcodegen generate
xcodebuild -scheme Festplattenwerkstatt -configuration Debug -derivedDataPath "$PWD/DerivedData" CODE_SIGNING_ALLOWED=NO build
swift test -Xswiftc -warnings-as-errors -Xcc -Werror
python3 scripts/test-hardware-check.py
```

For a locally signed build replace `CODE_SIGNING_ALLOWED=NO` with `CODE_SIGN_STYLE=Manual DEVELOPMENT_TEAM=293A48LC7B CODE_SIGN_IDENTITY="Apple Development"` if the matching identity is available. Debug and Release configurations use the same signing and build checks. A Debug app launched with `FPW_FIXTURE` set to the absolute golden fixture path displays its recorded inventory.

See the [fixture and live test commands](fixtures/VERBS.md), [decision log](docs/DECISIONS.md), [hardware procedure](docs/HARDWARE.md) and [distribution procedure](docs/DISTRIBUTION.md).
