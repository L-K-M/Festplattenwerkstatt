# Implementation decisions

## 2026-12-08

- Use SwiftUI window scenes, per-window selection and inspector state, and a shared inventory actor. Use AppKit for native panels and platform event bridges. The disk window uses system surfaces, system type and tabular figures, with whole media in a sidebar and storage relationships in the inspector. The partition table and strip select the same partitions.
- Build with the macOS 26 deployment target to allow evaluation there. Test macOS 27.0.1 arm64 first. Release support on macOS 26, other builds and Intel is open.
- Default new drafts to ASIF. Enabled combinations and the fallback backend depend on per-build image qualification.
- Device names and UUIDs are display and corroboration evidence. Use attachment generation and I/O Registry identity for browsing. Authorization, system topology and a dispatch binding for each mutating verb require separate qualification. Route startup repair to macOS Recovery.
- Use signed manual downloads with Developer ID, hardened runtime and a stapled notarization ticket. Release publishing requires explicit authorization. Withdraw a vulnerable build from the download index and give a replacement version and its verification instructions in the release advisory. A clean-Mac quarantine and upgrade test is outstanding.
- Use the existing Apple Development identity for local app testing if it verifies. Distribution credentials and a clean test Mac are separate dependencies.
