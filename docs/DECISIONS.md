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

## 2026-12-12

- Supersede the Debug environment switch. Check running code against the team, bundle ID, Apple anchor and Apple Development certificate extension, the current build, architecture and non-root account path. The Release configuration built with this identity is a local test build. Developer ID needs separate evidence.
- Accept single-file ASIF and RAW for the current signed path, with one APFS volume or no filesystem. The requested format, observed partition structure, encryption state, volume name, byte count and final object identity must agree. Keep sparse bundles, ExFAT and MS-DOS unavailable until the bundle and filesystem postconditions have independent validation.
- Limit conversion to a detached ASIF and a new RAW destination. Hold both host resources. Resolve attached sources by file identity including hard links, and refuse unresolvable descriptor aliases. Preserve the original and refuse existing output.
- Use the public SDK block-device eject request only for app-owned, checked, read-only and unmounted image attachments. Recheck the boot session, attachment alias, registry generation, entire device set, mount state and capacity. Bind the request to the checked open block handle. The [Apple IOMedia BSD client](https://github.com/apple-oss-distributions/IOStorageFamily/blob/main/IOMediaBSDClient.cpp) and disposable busy tests support the choice of a block handle. An open holder must cause refusal. Never escalate to force. Require fresh attachment, registry and disk inventory evidence for removal.
- Keep job identifiers, checked identities and unresolved publication paths in the private owner-only journal. No claim of application-level encryption. The child inherits a per-job file lock. Observe surviving tools before reconciliation, preserve ambiguous outcomes, and never launch a replacement write. Completed attachment records stay until the original is observed gone.
- The USB port and bridge suffix are browsing aids only. Require a separate drive serial and an operator-maintained hardware designation for any future destructive physical test.
- No signed workflow currently qualified requires an elevated helper. A shell-only APFS success cannot justify shipping one.
- Use an AppKit `NSOutlineView` inside each SwiftUI disk window. A row keeps the attachment generation. Menu commands use the active selection and context commands use the clicked row. Updating visible details in place avoids reentering a table delegate on live updates.
- Leave new attachments unmounted by default. Allow explicit read-only, no-browse mounting for unchanged APFS images created here, with the matching publication record. At unmount preview hold the exact mounted filesystem with an event-only descriptor. Check the APFS scope and the mount owner, flags and source again before the non-force request. An open file blocks it. A new request after closing the file needs its own preview.
- Preserve a known image tool failure when observation proves that nothing was published. Reopening an unresolved journal must account for the child and check the private stage and destination without starting another write.
- Keep the submitted creation plan in the editor while waiting for the next Activity entry. Clear Finished Jobs can remove an older record at any time. Build the picker choices from qualified combinations and check each change again. In testing, a keyboard selection could reach a disabled SwiftUI picker tag even though the Save action correctly refused that combination.
- Add the macOS 27.2.1 (26B131) Apple Development administrator image path after the signed disposable-image run on the MacBook Pro. Keep account and build checks on both image work and recovery of managed attachments. The 26A434 shell and standard-account results stay scoped to that build.
