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
