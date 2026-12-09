# Implementation decisions

## 2026-12-08

- Use SwiftUI window scenes, per-window selection and inspector state, and a shared inventory actor. Use AppKit for native panels and platform event bridges. The disk window uses system surfaces, system type and tabular figures, with whole media in a sidebar and storage relationships in the inspector. The partition table and strip select the same partitions.
- Build with the macOS 26 deployment target to allow evaluation there. Test macOS 27.0.1 arm64 first. Release support on macOS 26, other builds and Intel is open.
- Default new drafts to ASIF. Enabled combinations and the fallback backend depend on per-build image qualification.
- Device names and UUIDs are display and corroboration evidence. Use attachment generation and I/O Registry identity for browsing. Authorization, system topology and a dispatch binding for each mutating verb require separate qualification. Route startup repair to macOS Recovery.
- Use signed manual downloads with Developer ID, hardened runtime and a stapled notarization ticket. Release publishing requires explicit authorization. Withdraw a vulnerable build from the download index and give a replacement version and its verification instructions in the release advisory. A clean-Mac quarantine and upgrade test is outstanding.
- Use the existing Apple Development identity for local app testing if it verifies. Distribution credentials and a clean test Mac are separate dependencies.

## 2026-12-09

- Keep development image actions opt-in on the observed reference build and disable them in distribution builds until those access paths qualify.
- Bind read-only ASIF attachment to an inherited file descriptor. Corroborate the new attachment using both typed tool output and fresh image and disk inventory. A disposable test replaced its source path after opening it and the attachment still reached the original file.
- Use the documented APFS checker in a narrow development workflow for a positively identified read-only ASIF. Re-resolve its whole-device, container, sole store and volume set, then check via the open raw-store descriptor with `fsck_apfs -n -W`. Observe the unchanged unmounted state separately from the checker's exit.
- Withhold Eject from the app. Its Disk Arbitration feasibility probe passed on an owned image, and the published implementation shows that constructing the disk from IOMedia ultimately uses the BSD name. The probe leaves the dispatch race open. [Apple’s DADisk implementation](https://github.com/apple-oss-distributions/DiskArbitration/blob/main/DiskArbitration/DADisk.c)
- Prefer the Activity window for completion feedback while qualifying the workflows. Reserve a system notification evaluation for the accessibility and clean-Mac release pass.
