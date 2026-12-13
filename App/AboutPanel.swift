import AppKit
import StorageCore

/// The stock About panel stops at the version string. A bug report also needs
/// the macOS build, the signing path and the account class, which the
/// capability context already knows, so they ride along as the panel's credits
/// instead of living only in the qualification report.
@MainActor
enum AboutPanel {
    static func show() {
        NSApp.orderFrontStandardAboutPanel(options: [.credits: credits])
    }

    private static var credits: NSAttributedString {
        NSAttributedString(string: text, attributes: [
            .font: NSFont.systemFont(ofSize: NSFont.smallSystemFontSize),
            .paragraphStyle: spacing
        ])
    }

    private static var spacing: NSMutableParagraphStyle {
        let style = NSMutableParagraphStyle()
        style.paragraphSpacing = 4
        return style
    }

    private static var text: String {
        let context = CapabilityContext.localApp()
        let version = ProcessInfo.processInfo.operatingSystemVersion
        let build = context.build.isEmpty ? "" : " (\(context.build))"
        return [
            "macOS \(version.majorVersion).\(version.minorVersion).\(version.patchVersion)\(build)",
            String(localized: "Qualification path: \(pathName(context.access))"),
            String(localized: "Account: \(accountName(context.access))"),
            "",
            String(localized: "Storage operations are limited to the combinations listed in the qualification report.")
        ].joined(separator: "\n")
    }

    private static func pathName(_ access: AccessPath) -> String {
        switch access {
        case .developmentQualification, .developmentStandard: "Apple Development (293A48LC7B)"
        case .distributionStandard, .distributionAdministrator: String(localized: "Other or unverified")
        case .shellStandard, .shellAdministrator: "Shell"
        }
    }

    private static func accountName(_ access: AccessPath) -> String {
        switch access {
        case .developmentQualification, .distributionAdministrator, .shellAdministrator:
            String(localized: "administrator")
        case .developmentStandard, .distributionStandard, .shellStandard:
            String(localized: "standard account")
        }
    }
}
