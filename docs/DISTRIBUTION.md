# Direct distribution

The preview is gated on the exit tests in [PLAN.md](../PLAN.md). The local packaging script uses Developer ID Application signing and hardened runtime, verifies the new app, submits the zip to Apple, staples the ticket to the app, checks Gatekeeper assessment, and produces a final zip and SHA-256 file. The script leaves its output in the chosen directory. Publishing remains a separate, explicitly authorized action.

\`\`\`sh
scripts/package-preview.sh /absolute/new/output-folder DEVELOPER_ID_SHA1 TEAM_ID NOTARY_KEYCHAIN_PROFILE
\`\`\`

Record the exact artifact hash, team, signing certificate, supported OS builds, account types, hardware, and operation matrix before publication. Exercise the zip from a quarantined download on a clean Mac. Check first launch, both flagship flows, update and rollback, and removal. Include registration, approval, version matching, revocation and deregistration tests when a feature qualifies a helper.

Manual updates use a signed zip, an authenticated download index and an independently verified checksum. Withdraw vulnerable builds from the index and publish a signed advisory with the replacement build and verification steps.

## Startup disk repair

For a running startup disk, save work and shut down. On Apple silicon, hold the power button until startup options load, select **Options**, then select **Continue**. Open Disk Utility in macOS Recovery and use **View → Show All Devices**. Follow Apple’s order for First Aid across the volumes, their container and the device. [Apple’s First Aid procedure](https://support.apple.com/en-euro/102611)
