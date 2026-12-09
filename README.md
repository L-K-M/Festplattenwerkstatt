# Festplattenwerkstatt

Native macOS storage browser. [PLAN.md](PLAN.md) defines the release gates, and [qualification evidence](docs/QUALIFICATION.md) records completed checks.

Generate the Xcode project with XcodeGen, then build the shared scheme.

```sh
xcodegen generate
xcodebuild -scheme Festplattenwerkstatt -configuration Debug -derivedDataPath DerivedData build
swift test -Xswiftc -warnings-as-errors -Xcc -Werror
```

For Apple Development signing, pass your team's `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY="Apple Development"`. Use the [fixture harness](fixtures/VERBS.md) for the disposable-image integration test. A Debug app launched with `FPW_FIXTURE` set to the absolute fixture path uses that inventory for visual comparison.

The development qualification build on macOS 27.0.1 (26A434) can exercise the narrow image workflow. Launch the signed Debug executable with `FPW_LOCAL_QUALIFICATION=1`. Create a new APFS ASIF, use **Inspect Image**, then **Attach Read-Only…** and **Verify APFS Container…**. Attachment explicitly leaves all volumes unmounted. The release configuration opens the read-only browser and image inspector. The development flag has no effect there.

See the [qualification matrix](docs/QUALIFICATION.md) for tested and pending paths and the [distribution procedure](docs/DISTRIBUTION.md) for local packaging with release credentials.
