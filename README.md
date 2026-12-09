# Festplattenwerkstatt

Native macOS storage browser. [PLAN.md](PLAN.md) defines the release gates, and [qualification evidence](docs/QUALIFICATION.md) records completed checks.

## What works today

- A read-only browser for internal and external media and disk images, with independent windows, a proportional partition map and an APFS inspector that shows shared free space once per container.
- The narrow image workflow on the reference build: create a blank APFS ASIF through the native Save flow, inspect it, attach it read-only with no volumes mounted, and run a scoped APFS container Verify, all visible in the Activity window.
- A bounded Activity journal with redacted diagnostics export and finished-job pruning.

Mount, unmount, eject, repair, erase, partition, resize, APFS mutations and encryption stay disabled until each one qualifies for its target and access path. `docs/QUALIFICATION.md` records the evidence and `docs/DECISIONS.md` the reasons.

Generate the Xcode project with XcodeGen, then build the shared scheme. XcodeGen also generates `Festplattenwerkstatt-Info.plist`; both the project and the plist are git-ignored.

```sh
xcodegen generate
xcodebuild -scheme Festplattenwerkstatt -configuration Debug -derivedDataPath DerivedData build
swift test -Xswiftc -warnings-as-errors -Xcc -Werror
```

For Apple Development signing, pass your team's `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY="Apple Development"`. Use the [fixture harness](fixtures/VERBS.md) for the disposable-image integration test. A Debug app launched with `FPW_FIXTURE` set to the absolute fixture path uses that inventory for visual comparison.

The development qualification build on macOS 27.0.1 (26A434) can exercise the narrow image workflow. Launch the signed Debug executable with `FPW_LOCAL_QUALIFICATION=1`. Create a new APFS ASIF, use **Inspect Image**, then **Attach Read-Only…** and **Verify APFS Container…**. Attachment explicitly leaves all volumes unmounted. The release configuration opens the read-only browser and image inspector. The development flag has no effect there.

See the [qualification matrix](docs/QUALIFICATION.md) for tested and pending paths and the [distribution procedure](docs/DISTRIBUTION.md) for local packaging with release credentials.
