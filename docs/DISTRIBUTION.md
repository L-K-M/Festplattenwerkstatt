# Direct distribution

**Release status on 2026-12-12** — blocked. The Studio has Apple Development signing only. Its Festplattenwerkstatt notary profile is unavailable. The laptop listed a Developer ID Application identity for team `RY935S6RFA`. The test builds use `293A48LC7B`. The laptop’s default Keychain was locked in the remote session, so the notarization profile there remains unknown. No team change or credential modification was made. The Developer ID capability records deliberately withhold storage jobs until the corresponding installed access paths pass qualification. A successful archive or signature check alone cannot open those gates.

The preview is gated on the exit tests in [PLAN.md](../PLAN.md). The local packaging script uses Developer ID Application signing and hardened runtime, verifies the new app, submits the zip to Apple, staples the ticket to the app, checks Gatekeeper assessment, and produces a final zip and SHA-256 file. The script leaves its output in the chosen directory. Publishing remains a separate, explicitly authorized action.

```sh
scripts/package-preview.sh /absolute/new/output-folder DEVELOPER_ID_SHA1 TEAM_ID NOTARY_KEYCHAIN_PROFILE
```

Record the exact artifact hash, team, signing certificate, supported OS builds, account types, hardware, and operation matrix before publication. Exercise the zip from a quarantined download on a clean Mac. Check first launch, both flagship flows, update and rollback, and removal. Include registration, approval, version matching, revocation and deregistration tests when a feature qualifies a helper.

Manual updates will use a signed and stapled app in a zip, an authenticated download index and an independently verified checksum. The adjacent checksum file only detects corruption when the archive and checksum come from the same unauthenticated source. Withdraw vulnerable builds from the index and publish a signed advisory with the replacement build and verification steps.

## Startup disk repair

For a running startup disk, save work and shut down. On Apple silicon, hold the power button until startup options load, select **Options**, then select **Continue**. Open Disk Utility in macOS Recovery and use **View → Show All Devices**. Follow Apple’s order for First Aid across the volumes, their container and the device. [Apple’s First Aid procedure](https://support.apple.com/en-euro/102611)
