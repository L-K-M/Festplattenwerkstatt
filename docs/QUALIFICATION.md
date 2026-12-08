# Qualification evidence

## 2026-12-08, reference Mac

- macOS 27.0.1 (26A434), arm64, Xcode 27.2 (27B52).
- Package passed four tests with Swift and C warnings as errors. These covered the two-volume fixture, malformed and oversized data, missing versus zero capacity and a structured tool launch.
- Apple Development Debug build, team `293A48LC7B`, hardened runtime, certificate SHA-1 `A0F9C2C1E8BF9481D59091B67ECD3425242C4A1A`. Certificate expiry 2027-12-05 09:10:32 UTC. Strict deep bundle verification and required OCSP verification passed. `security verify-cert` reported `...certificate verification successful.`
- Native app launched under an administrator session without elevation. Verified live outline and inspector using available devices. The live view included the system cryptex, which can look like an external disk image. No lifecycle operation was issued from the browser.
- In fixture mode using the same signed app and account, selected Fixture Primary then Fixture Quota with pointer input. Each inspector had one Shared Free Space row displaying 49,887,096,832 bytes. The partition map and table were visible on the whole-image selection.
- Disposable-image shell harness reproduced exact size, quota, Verify and cleanup. See [fixture evidence](../fixtures/VERBS.md).

No physical-media mutation or release-distribution qualification was performed. Verification coverage here does not include a standard-account signed Verify, a USB or Thunderbolt target, Gatekeeper first launch, notarization, or a clean Mac.
