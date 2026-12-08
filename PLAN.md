# Festplattenwerkstatt implementation plan

Festplattenwerkstatt is a native macOS utility for inspecting drives, managing volumes and working with disk images. Someone with two identical USB drives should be able to identify the right one, see exactly what an operation will change and keep using the other drive while it runs.

**First public preview.** Ship a live disk browser, independent windows, blank-image creation and attachment, and filesystem verification with an Activity window. This is already useful to someone trying to compare two disks or make a correctly sized image.

**Version 1.0.** Add repair, APFS volume management, and erase and partition workflows for qualified external media. Qualify restore, RAID and additional filesystem operations separately. Each feature below has a test that decides when it can ship.

## The two workflows to get right first

1. **Compare two disks while one is busy.** Open one window on a backup drive and another on a USB stick. Start Verify on the backup drive. The second window must still accept input, show newly attached media and allow ejection of the unrelated stick. A second operation on the backup drive should show what it is waiting for. This addresses the single-window and window-modal behavior Michael Tsai describes. [Tsai’s report](https://mjtsai.com/blog/2026/12/07/disk-utility-needs-loving-care-and-attention/)
2. **Create a 50 GB sparse image.** Enter `50 GB`, change the image format to Apple Sparse Image (ASIF), change the volume name, and save with the pointer. The size must survive each edit. Inspect the file, attach it, and see 50,000,000,000 logical bytes. Repeat using only the keyboard. Howard Oakley reported a size reset and trackpad focus failure in Disk Utility on macOS 27.2 and 27.2.1. [Oakley’s reproduction](https://eclecticlight.co/2026/11/28/disk-utility-needs-loving-care-and-attention/)

### What has been demonstrated

On December 8, 2026, a feasibility test on Apple silicon running macOS 27.0.1 (26A434) completed the second workflow’s **storage operations** from an ordinary user’s shell. It created and attached an ASIF of exactly 50,000,000,000 logical bytes. It added a second APFS volume with a requested 1,000,000,000-byte quota. APFS reported 1,000,001,536 bytes on a 4,096-byte allocation unit. Verifying the original volume invoked `fsck_apfs` and returned success. The image was ejected and removed.

Use those values as regression fixtures. The GUI interaction, privileges of a packaged app, behavior on other OS builds, and physical-drive repair and erase each need their own tests. A successful check on an image says little about a failing physical disk. The original discussion includes a reader’s report of losing the ability to mount a volume after attempting repair. [Hacker News discussion](https://news.ycombinator.com/item?id=50678153)

## The Mac interface

| Surface | What the user sees and does |
| --- | --- |
| Disk browser | Open directly on an outline of internal devices, external devices and disk images. Show the whole device by default. Expand partitions, APFS containers, volume groups and volumes. Keep raw and unmounted media visible. Show name, capacity, connection and mount state so two drives called “Backup” can be distinguished. |
| Disk window | Open a selection in a new window. Give each window its own selection, expansion state and inspector. Show the path from physical device to selected object. Draw physical partitions by offset and length. The map and outline select the same object. Provide a keyboard-accessible table with the same information. |
| APFS inspector | Show capacity and shared free bytes once per container. List each volume’s consumption, role, quota and reserve when available. Link a System/Data pair and show each backing store of a multi-store container. Snapshots load on demand. Unknown values stay visibly unknown. [Apple’s APFS volume guide](https://support.apple.com/en-ie/guide/disk-utility/dskua9e6a110/mac) |
| Image editor | Keep one editable draft for the filename, volume name, size, unit and supported format options. Add the encryption control with its backend. Distinguish decimal GB from GiB, and virtual capacity from space used by the image file. Preserve compatible choices across edits. Explain an incompatible choice next to the field and let the user correct it. [Apple’s disk image guide](https://support.apple.com/en-ca/guide/disk-utility/dskutl11888/mac) |
| Operation preview | Highlight what will change in the existing map. An erase of one volume names that volume and its surviving siblings. A whole-device erase lists the volumes it removes. Restore shows the source and destination side by side. The final button names the operation and its scope. |
| Activity | Give each job a target, phase, start time, result and expandable tool output. Display a percentage only when the tool supplies meaningful progress. A busy unmount should identify the blocking process if macOS reports one. Closing a disk window leaves the job accessible here. |

Use native split views, tables, menus, sheets and save panels. Use system typography, tabular digits for sizes and the system accent for selection. Pair a destructive highlight with an outline and a written list of affected volumes so it works without color. Put commands in the menu bar as well as the toolbar or context menu. Preserve selection and keyboard focus during hot-plug updates. If the selected drive disappears, show its disconnected state until the user chooses another target.

## Storage operations and their backends

Use public frameworks for discovery and ordinary lifecycle events. Run the installed Apple tools for operations they already implement. The macOS 27 feasibility inventory found private storage frameworks and entitlements on Apple’s binaries. Keep those dependencies out of the app. Record the capability of each **verb, target type and OS build**. A command appearing in help is grounds to test it.

| Capability | Implementation path | Qualification |
| --- | --- | --- |
| Discover and inspect | Use Disk Arbitration appearance, disappearance and description-change events. Reconcile with `diskutil list -plist`, `diskutil info -plist` and `diskutil apfs list -plist`. Resolve volume groups with `apfs listVolumeGroups`. Read public IOKit properties when needed for device identity or transport. [Disk Arbitration Programming Guide](https://developer.apple.com/library/archive/documentation/DriversKernelHardware/Conceptual/DiskArbitrationProgGuide/) | Publish inventory progressively. A locked volume, unreadable disk or slow bridge can leave individual fields unavailable. |
| Mount, unmount and eject | Use Disk Arbitration requests and their completion or dissent callbacks. Distinguish unmounting one volume from ejecting a device and all its volumes. | Preserve and report the resulting mount state. Make a busy-device failure actionable without automatically escalating to a force operation. |
| Create and attach images | Start with `diskutil image create blank`, `image info`, `image attach` (including read-only attachment) and `diskutil eject`. Test ASIF, RAW and sparse bundles on the reference build. Add creation from a folder or device, conversion, encryption and resize per backend. | Blank and converted images have different format lists. Stage output beside its destination. Publish the verified file or bundle with an exclusive create or an explicitly confirmed replacement. Preserve existing output on failure. Test the specific `hdiutil` fallback needed on an older OS. |
| Verify and repair | Use `verifyVolume` and `repairVolume` for filesystems, and `verifyDisk` and `repairDisk` for the whole disk’s partition map. For a guided First Aid pass, work from volumes to their container and then the device. Record underlying checks the tool already performs. [Apple’s First Aid procedure](https://support.apple.com/en-euro/102611) | Verification can temporarily unmount media. Repair can change it and remounting can fail. Record the checker’s actual scope. A “skip snapshots” option would need a separately qualified checker path. Direct startup-disk repair to Apple’s tools in macOS Recovery. |
| APFS volumes and snapshots | Start with volume roles, groups and `apfs listSnapshots -plist`. Add volume creation with quota/reserve, rename, lock/unlock and deletion through supported verbs. Introduce snapshot deletion as a distinct operation with an explicit target. | Show allocation rounding and shared capacity. Load snapshots off the main thread. Distinguish user data from protected System, Recovery and backup-managed objects before offering a change. |
| Erase, partition and resize | Use `listFilesystems -plist` for installed format personalities. Keep volume erase, whole-device erase and partition-map changes as separate operations. Query `apfs resizeContainer … limits -plist` before proposing an APFS resize. | Validate scheme, size, alignment, writable media and affected descendants. Qualify APFS, HFS+, ExFAT and FAT operations individually. Show the resulting layout and any changes to identifiers. |
| Restore, RAID and health | Treat `asr restore` as an erase of the destination. Qualify source and target combinations for APFS replication individually. Use `diskutil appleRAID` for set and member inspection before enabling mutations. Display SMART status when the device and bridge expose it. | Verify restored contents on a disposable target. Bootability needs a separate boot test on the supported configuration. Preserve “unavailable” for drives that expose no health data. Inspect legacy CoreStorage and unfamiliar formats where the OS can describe them. |

## Implementation

Start with one Xcode project, a native Swift app and a small Swift package for the storage model and operation planning. Add the privileged executable with the first feature that demonstrably needs it. SwiftUI can own windows, settings and inspectors. Use AppKit for outline behavior, responder-chain commands or field editing when it gives better native behavior. Keep these four boundaries explicit.

| Component | Responsibility |
| --- | --- |
| Inventory | Maintain a graph of devices, partitions, physical stores, containers, volume groups, volumes, snapshots and backing image files. Separate the identity of an object from its current BSD identifier and from its display name. Tag observations with an attachment generation. Refresh on events and reconcile after each job. |
| System adapters | Request each verb’s documented plist output where available. Decode into typed observations and tolerate missing and unfamiliar keys. Start fixed system executables with an argument array. Drain stdout and stderr concurrently, retaining diagnostics separately from plist data. Model unsupported verbs, dissent, permission denial, malformed output and disconnects explicitly. |
| Operation planner and executor | Convert a user intent and current inventory into the affected resources, expected changes, required access, cancellable phases and completion conditions. Use the same plan for the preview and execution. The executor records a job ID before the first write. Resubmitting that ID after a lost reply returns the existing job’s state. |
| Mac app and Activity | Own drafts, selection and presentation. Subscribe to inventory and job events across windows. Keep I/O off the main thread. Read the executor’s job journal on relaunch to display outcomes and redacted diagnostics, including interrupted work with an unresolved result. |

### How an operation runs

1. **Resolve the target.** Record available media, partition, container and volume identities together with their relationships, backing files and I/O Registry identity for this attachment. Names and `diskN` can be reused. Cloned devices can also share UUIDs. If identical media cannot be distinguished reliably, stop the operation and explain what would let the user identify the target.
2. **Prepare the preview.** Calculate affected resources and mount-state changes, including sibling volumes, other physical stores, RAID members and the filesystem hosting an image. For restore, resolve both ends and reject a destination whose destruction would remove its own source. Resolve the active startup volume group through to its backing stores and route unsupported startup operations to Recovery.
3. **Coordinate work.** Schedule jobs by the resources each phase reads, writes or needs to unmount. Verification may require exclusive access. Acquire related resources together in a stable order and have the helper enforce conflicts across its clients. Jobs on independent media may proceed. A queued job names its blocker. Browsing cached inventory remains available in either case.
4. **Revalidate at execution.** After waiting for a lock, confirmation or authorization, resolve the live target again in the process performing the change. Compare attachment generation, relationships and exact preview scope. Invalidate the preview on removal, reassignment or a material layout change. A tool that accepts a BSD path leaves a race between this check and opening the device. Prototype whether a Disk Arbitration claim can coexist with the chosen verb and test unplugging at dispatch. An operation with an unresolved target-identity race stays out of the release.
5. **Execute with the required access.** Run ordinary work as the signed-in user. For a qualified privileged verb, use an on-demand signed launch daemon registered through `SMAppService` and a narrow XPC interface. Authenticate the connecting app by its signing requirement. Independently validate the requested operation, target and authorization inside the helper. Registration approval and authorization for a disk change serve different purposes. Expose typed operations with fixed executables and validated arguments. Pass secrets through supported private input channels and exclude them from arguments, journals and exports. [Service Management](https://developer.apple.com/documentation/servicemanagement/smappservice) · [Authorization Services](https://developer.apple.com/documentation/security/authorization-services)
6. **Reconcile the outcome.** Check tool status and read the resulting layout or image metadata. Compare the expected postcondition and report remaining mount changes. A repair failure can leave a changed filesystem. Cancel queued work immediately and offer in-flight cancellation only at safe phases. On quit, offer to keep the app running until active work finishes. After interruption, reconnect to surviving jobs where possible, rescan and report observed state. Any further write needs a fresh decision.

## Milestones and exit tests

| Milestone | Deliverable | Ready when |
| --- | --- | --- |
| 0. Prove the backend | Capture anonymized plist fixtures and capability results on the reference build. Implement typed reads and a disposable-image harness. Record which operations work from a packaged app under a standard account. | A fresh checkout can reproduce the 50 GB ASIF test, including quota rounding, and clean up its own image after success or failure. |
| 1. Browse and compare | Ship the read-only graph, disk windows, physical map, APFS inspector and live device events. Add ordinary mount, unmount and eject. | Two windows retain independent selections during a rename, unplug and reattach. APFS shared space appears once. An unformatted disk is selectable and an unreadable device does not freeze launch. |
| 2. Ship the public preview | Deliver the persistent image draft, attach/eject, nonmodal Verify and Activity. Package the preview for direct download. | The two workflows above pass end to end. Also cover disk-full image creation, denied access and a busy unmount. Run the signed, notarized build on a clean Mac. |
| 3. Qualify changes | Implement the signed helper as needed, authorization, target previews and postcondition checks. Deliver APFS add/rename/delete and scoped First Aid repair, starting on disposable images and then designated external drives. | Test declined and revoked access, helper loss, a busy sibling, interrupted repair and a drive swap during authorization. The replacement drive remains untouched and a partial failure reports the observed state. |
| 4. Release 1.0 | Add external volume/device erase, partition creation and supported resizing. Publish the tested OS, hardware and filesystem matrix and the steps for startup-disk Recovery. | Disposable USB and Thunderbolt media pass the supported operations. Test two same-name drives, a protected startup group, invalid shrink limits and disconnect between steps. A fresh inventory matches each successful preview. |
| 5. Extend coverage | Qualify image conversion and resize, encrypted workflows, snapshot deletion, restore, and AppleRAID tasks per OS. Prioritize from real unsupported-operation reports. | Each new verb has a supported-target matrix, a failure fixture and a postcondition test. A restore also requires a content comparison. Any bootable-restore claim has its own hardware evidence. |

## Test and release strategy

- **Fast tests on every change.** Decode recorded plists with missing or new keys. Exercise ordinary disks, APFS System/Data groups, multi-store containers, identical UUIDs, missing health data and detached images. Test byte parsing, localized decimal input, allocation rounding, operation scope, lock conflicts, cancellation, and journal recovery. Include names with quotes, leading dashes, long Unicode strings and duplicate display names.
- **Integration tests on disposable images.** Create each backing file or bundle in a unique test directory. Derive device handles from that attachment and validate the backing path before every mutation or cleanup. Exercise attach, add-volume, verify, detach and remount, and compare a known file manifest. Inject tool failures and exhausted destination space. A cleanup retry must recognize disconnected or reassigned identifiers.
- **Hardware and permissions.** Maintain a separate opt-in suite for explicitly designated expendable external drives. Cover USB flash, an external SSD and a bridge that omits SMART data. Test a fresh standard account, an administrator, and denied or revoked helper approval from the distributed app. Test the startup-drive refusal using the planner and injected topology. Perform the destructive hardware cases only on the designated media.
- **Interaction and accessibility.** Exercise the image editor with a physical trackpad as well as keyboard-only input. Use VoiceOver to distinguish whole-device erase from volume erase, follow activity and navigate the map’s table equivalent. Check light and dark appearances, Increase Contrast, Reduce Motion, narrow windows and long German names. Review a real screenshot of each workflow at its normal window size.
- **Release qualification.** Use Apple silicon on macOS 27 as the reference configuration. Evaluate macOS 26 as the next compatibility target and test Intel hardware before making an Intel support claim. Publish the actual minimum version from that evidence. Distribute the full utility directly with Developer ID signing, hardened runtime, notarization and stapling. Test install, first launch, helper approval, upgrade and removal on a clean system. Export diagnostics on request with volume names, paths and identifiers redacted by default. [Apple’s notarization guide](https://developer.apple.com/documentation/security/notarizing-macos-software-before-distribution)

### Diagnostics and privacy

- Log through `os.Logger` with per-category subsystems and explicit privacy annotations. Volume names, paths, serials and identifiers are private by default.
- Ship with no telemetry and no automatic crash upload. If either is ever added, it is opt-in, documented and free of disk identifiers.

### Distribution and updates

- State the sandbox position plainly: a full-disk utility cannot be sandboxed for its writes. Only the launch daemon is privileged, it speaks a narrow validated XPC interface, and the app stays as unprivileged as the work allows.
- Pick one update mechanism and record it (a signed appcast with Sparkle, or a manual download). An update replaces the app and its registered helper together, and uninstalling the app deregisters the helper.
- Anchor the update signature and the helper’s signing requirement to the same team so an update cannot silently broaden who may call the helper.

**First implementation PR.** Add the Swift model, a decoder for the two-volume ASIF fixture, the live read-only inventory adapter and one native disk window. Review the fixture and live views side by side. Its acceptance test selects each volume and shows the same container’s free space exactly once. The image-creation and Activity work can then run against a storage model already exercised through the app.

## Decisions and open questions

Record each of these as a short, dated decision with its evidence, so the plan does not drift silently:

- SwiftUI and AppKit boundaries, and which views are AppKit.
- The default image format for the 50 GB workflow (ASIF) and the RAW and sparse-bundle alternatives.
- Helper transport and per-verb authorization.
- Update mechanism and channel.
- Minimum supported macOS and the evidence for it.
- Whether a Disk Arbitration claim can coexist with each chosen verb, and the decision where it cannot.
- The startup-disk refusal and Recovery routing text.
