# Storage fixture index

| Fixture | Environment | Structured sources |
| --- | --- | --- |
| [two-volume-asif.plist](two-volume-asif.plist) | 2026-12-08, macOS 27.0.1 build 26A434, arm64, administrator account without elevation, disposable user-owned ASIF | `diskutil image --plist create blank --size 50000000000 --format ASIF --volumeName <name> --fs APFS <image>`, then `diskutil image --plist info <image>`, `diskutil image --plist attach --mountPolicy autoMount <image>`, `hdiutil info -plist`, `diskutil list -plist`, `diskutil apfs list -plist` and `diskutil info -plist <node>`. |

The extra volume was created with `diskutil apfs addVolume <container> APFS <name> -quota 1000000000`. The observed quota was 1,000,001,536 bytes. The original volume was checked with `diskutil verifyVolume <volume>`. Exit status was zero and fresh structured reads showed the same mount point. The backing file was removed after `diskutil eject <image-device>` exited zero and attachment and inventory reads confirmed removal. The initial image length was 16,777,216 bytes, with 13,828,096 bytes allocated.

Only the test image's graph is included. The generator replaces BSD identifiers and UUIDs, uses stable fixture volume names and a synthetic backing path, and removes host-specific metadata. The disk image itself is regenerated on demand.

Run the local exit test on the reference Mac with a writable private scratch directory.

```sh
swift test -Xswiftc -warnings-as-errors -Xcc -Werror &&
  scripts/asif-fixture.py /path/to/private/scratch --verify
```

Add `--record /path/to/new.plist` to regenerate the golden input. Review the diff for identifying information and verify the changes with the decoder tests.

Pass `--apfs-changes` to exercise rename, repair and deletion in the same disposable two-volume image. The harness rechecks the backing file, APFS container and affected volumes. It confirms that repair restored the mount and that the surviving primary volume retains a known witness file. Pass `--verify` for the original mounted-volume checker test.

Run `scripts/image-format-matrix.py /path/to/private/scratch` to exercise clean blank creation with RAW, ASIF and UDSB, each paired with APFS, ExFAT, MS-DOS and no filesystem. It validates the returned path and observes capacity, format, encryption, partition hints, file length, allocated space and detachment. For ExFAT and MS-DOS the detached metadata on the reference build reported the same Microsoft Basic Data content hint. A release workflow needs independent filesystem identification after creation.

The extended backend probe is `scripts/extended-images.py /path/to/private/scratch`. It checks a generated folder's witness after ASIF-to-RAW conversion and after detached ASIF image-only growth, then verifies both disposable attachments are gone before cleaning up.
