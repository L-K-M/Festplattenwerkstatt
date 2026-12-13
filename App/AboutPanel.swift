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
        let access = CapabilityContext.localApp().access
        var lines = [
            ProcessInfo.processInfo.operatingSystemVersionString,
            String(localized: "Signing path: \(signingName(access))"),
            String(localized: "Account: \(accountName(access))")
        ]
        if CapabilityContext.hasDevelopmentSignature {
            lines.append(String(localized: "Team 293A48LC7B"))
        }
        lines.append("")
        lines.append(String(
            localized: "Storage operations are limited to the combinations listed in the qualification report."))
        return lines.joined(separator: "\n")
    }

    private static func signingName(_ access: AccessPath) -> String {
        switch access {
        case .developmentQualification, .developmentStandard: String(localized: "Apple Development")
        case .distributionStandard, .distributionAdministrator: String(localized: "Distribution or unsigned")
        case .shellStandard, .shellAdministrator: String(localized: "Shell")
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