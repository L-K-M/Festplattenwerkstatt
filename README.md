# Festplattenwerkstatt

Native macOS storage browser. [PLAN.md](PLAN.md) defines the release gates, and [qualification evidence](docs/QUALIFICATION.md) records completed checks.

Generate the Xcode project with XcodeGen, then build the shared scheme.

```sh
xcodegen generate
xcodebuild -scheme Festplattenwerkstatt -configuration Debug -derivedDataPath DerivedData build
swift test -Xswiftc -warnings-as-errors -Xcc -Werror
```

For Apple Development signing, pass your team's `DEVELOPMENT_TEAM` and `CODE_SIGN_IDENTITY="Apple Development"`. Use the [fixture harness](fixtures/VERBS.md) for the disposable-image integration test. A Debug app launched with `FPW_FIXTURE` set to the absolute fixture path uses that inventory for visual comparison.
